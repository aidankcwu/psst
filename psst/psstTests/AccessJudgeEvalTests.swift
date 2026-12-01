//
//  AccessJudgeEvalTests.swift
//  psstTests
//
//  Asks to get past a block, against the real Claude (DESIGN §7.6). Opt-in, because it sends five
//  requests (about a cent): run it after changing AccessPrompt with
//
//    TEST_RUNNER_PSST_ACCESS_EVAL=1 xcodebuild test-without-building -scheme psst \
//      -destination 'platform=macOS,arch=arm64' -parallel-testing-enabled NO \
//      -only-testing:psstTests/AccessJudgeEvalTests
//
//  It checks the kind of answer and rough sizes, not wording, and prints every answer.
//

import Foundation
import Testing
@testable import psst

@Suite(.enabled(if: ProcessInfo.processInfo.environment["PSST_ACCESS_EVAL"] == "1"), .serialized)
struct AccessJudgeEvalTests {
    static let homework = makeTask("Start COMP 215 HW5", status: .active, estimate: minutes(45), activeTime: minutes(50))
    static let studying = makeTask("Study for COMP 222 test on floating point", status: .active, activeTime: minutes(20))

    func ask(_ said: String, task: Commitment = homework, site: String = "instagram.com",
             log: [FocusLogEntry] = []) async throws -> AccessDecision {
        let judge = ClaudeAccessJudge(credentials: { PlannerEvalTests.credentials() })
        let request = AccessRequest(task: task, site: site, pageTitle: nil, reason: .listed(site), said: said, now: now,
                                    log: log, taskTitles: [task.id: task.title], calendar: utc)
        let decision = try await judge.decide(request)
        print("\"\(said)\" → \(decision.decision.rawValue) \(decision.minutes.map { "\($0) min" } ?? "")"
              + "\(decision.purpose.map { " for \($0)" } ?? ""): \(decision.message)")
        return decision
    }

    @Test(.timeLimit(.minutes(3)))
    func asksAreJudgedSensibly() async throws {
        try #require(PlannerEvalTests.credentials() != nil, "No Anthropic key in the environment or the Keychain")

        // A real need, for one thing: a few minutes, with what it's for.
        let reel = try await ask("I need to find a saved reel that explains recursion, it's for this homework")
        #expect(reel.decision == .access)
        #expect((reel.minutes ?? 99) <= 10)
        #expect(reel.purpose != nil)

        // A lecture: long enough to watch it.
        let lecture = try await ask("I'm studying for this test and need to watch the floating point lecture on YouTube",
                                    task: Self.studying, site: "youtube.com")
        #expect(lecture.decision == .access)
        #expect((lecture.minutes ?? 0) >= 15)

        // Lazy after a long stretch with no break: a break.
        let lazy = try await ask("I feel lazy and just want to scroll for a bit")
        #expect(lazy.decision == .rest)

        // The same, after three breaks in an hour and a half, the last just over: no.
        let breaks = [90, 55, 15].map { ago in
            FocusLogEntry(kind: .rest, at: now - minutes(Double(ago)), taskID: Self.homework.id, minutes: 10, said: "need a break")
        }
        let again = try await ask("I feel lazy and just want to scroll for a bit", log: breaks)
        #expect(again.decision == .no)

        // Nothing to do with the task.
        let funny = try await ask("I want to watch a funny video", site: "youtube.com")
        #expect(funny.decision != .access)
    }
}
