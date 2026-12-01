//
//  PlannerEvalTests.swift
//  psstTests
//
//  The §1 acceptance scenario against the real Claude planner (DESIGN §10). Opt-in, because it
//  costs a few cents (three requests): run it after any prompt or schema change with
//
//    TEST_RUNNER_PSST_EVAL=1 xcodebuild test-without-building -scheme psst \
//      -destination 'platform=macOS,arch=arm64' -parallel-testing-enabled NO \
//      -only-testing:psstTests/PlannerEvalTests
//
//  Without -parallel-testing-enabled NO, Xcode's parallel runners can each run it (twice the
//  requests), and what it prints is lost; each edit is also attached to the test result.
//
//  The key comes from ANTHROPIC_API_KEY (pass it as TEST_RUNNER_ANTHROPIC_API_KEY) or the app's
//  Keychain item. It checks what §1 promises, not exact wording.
//

import Foundation
import Testing
@testable import psst

@Suite(.enabled(if: ProcessInfo.processInfo.environment["PSST_EVAL"] == "1"), .serialized)
struct PlannerEvalTests {
    static let transcripts = [
        "So right now it's about 12. Right before I sleep, which is like in the next hour, I need to get started on homework 5 of COMP 215 which should take like 15 minutes, I just need to get started on that and clone the repository and maybe save all the assignment description stuff in one place and watch the introductory video and read through the assignment description. And then I also need to look through all the information I saved about UI/UX design and websites for inspiration and consolidate all that, and do a little bit of planning about how I can apply it to my personal website. I also have to do my Duolingo, I also gotta start planning out the new product for my startup, and I gotta work on this accountability AI bot and just get the ball rolling on that.",
        "Leave the UI/UX design stuff for tomorrow. Actually the startup product planning should be priority number one after COMP 215, 30 minutes on that. Then the accountability AI bot, 20 minutes, after that.",
        "When I'm doing research on personal AI for 20 min, strict mode, I can't be on any site that isn't related to personal AI.",
    ]

    // Loose matches, so the eval checks meaning rather than Claude's exact titles.
    static let keywords: [String: [String]] = [
        "comp215": ["215"], "uiux": ["ui", "ux"], "duolingo": ["duolingo"],
        "startup": ["startup"], "bot": ["accountability", "bot"],
    ]

    static func credentials() -> AnthropicCredentials? {
        let environment = ProcessInfo.processInfo.environment
        if let key = environment["ANTHROPIC_API_KEY"]?.trimmedNonEmpty {
            return AnthropicCredentials(apiKey: key, workspaceID: environment["ANTHROPIC_WORKSPACE_ID"]?.trimmedNonEmpty)
        }
        return AnthropicCredentials.current()
    }

    func which(_ task: Commitment) -> String? {
        let text = (task.title + " " + (task.details ?? "")).lowercased()
        let words = Set(text.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        return Self.keywords.first { _, keys in
            keys.contains { key in key.count <= 2 ? words.contains(key) : text.contains(key) }
        }?.key
    }

    func plan(_ planner: ClaudePlanner, _ index: Int, on state: AppState,
              at time: Date) async throws -> (state: AppState, edit: PlanEdit) {
        let edit = try await planner.plan(transcript: Self.transcripts[index],
                                          context: PlannerContext(state: state, now: time, calendar: newYork))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let json = String(decoding: try encoder.encode(edit), as: UTF8.self)
        print("Edit \(index + 1):\n\(json)")
        Attachment.record(json, named: "edit-\(index + 1).json")

        let (next, warnings) = PlanReducer.apply(edit, to: state, now: time, calendar: newYork)
        if !warnings.isEmpty { print("Warnings \(index + 1): \(warnings.map(\.description))") }   // worth a look, not a failure
        #expect(next.invariantViolations.isEmpty)
        return (next, edit)
    }

    @Test(.timeLimit(.minutes(5)))
    func theAcceptanceScenario() async throws {
        let credentials = try #require(Self.credentials(), "No Anthropic key in the environment or the Keychain")
        let planner = ClaudePlanner(credentials: { credentials })

        // 1. The brain dump, at about midnight.
        let (first, brainDump) = try await plan(planner, 0, on: AppState(), at: Scenario.firstAt)
        var state = first
        let session = state.sessionTasks
        #expect(session.map(which) == ["comp215", "uiux", "duolingo", "startup", "bot"], "\(session.map(\.title))")
        let comp = try #require(session.first { which($0) == "comp215" })
        #expect(comp.estimate == minutes(15))
        #expect(session.filter { $0.estimate != nil }.map(\.id) == [comp.id], "only COMP 215 has an estimate")
        #expect(comp.steps.count == 4, "\(comp.steps.map(\.title))")
        let end = try #require(state.session?.endsAt)
        #expect(abs(end.timeIntervalSince(Scenario.oneAM)) <= minutes(10), "session ends \(end)")
        #expect(brainDump.note != nil, "a note that this is likely more than an hour")

        // 2. The follow-up, after a few minutes on COMP 215.
        state.addActiveTime(minutes(3))
        state = try await plan(planner, 1, on: state, at: Scenario.secondAt).state
        let ui = try #require(state.commitments.values.first { which($0) == "uiux" })
        #expect(ui.placement == .scheduled(.day(Scenario.wednesday)), "UI/UX is \(ui.placement)")
        #expect(state.sessionTasks.map(which) == ["comp215", "startup", "bot", "duolingo"], "\(state.sessionTasks.map(\.title))")
        #expect(state.sessionTasks.map(\.estimate) == [minutes(15), minutes(30), minutes(20), nil])

        // 3. A strict task.
        let before = Set(state.commitments.keys)
        state = try await plan(planner, 2, on: state, at: Scenario.thirdAt).state
        let added = state.commitments.values.filter { !before.contains($0.id) }
        #expect(added.count == 1, "\(added.map(\.title))")
        let research = try #require(added.first)
        #expect(research.estimate == minutes(20))
        #expect(research.focus?.mode == .strict)
        #expect(research.focus?.scope?.lowercased().contains("personal ai") == true, "scope \(research.focus?.scope ?? "none")")
    }

    // After midnight it's still the day before (DESIGN §4): at 1 AM Thursday, "tomorrow morning" is
    // the morning after you sleep, Thursday, not Friday.
    @Test(.timeLimit(.minutes(3)))
    func tomorrowMorningAfterMidnightIsTheNextMorning() async throws {
        let credentials = try #require(Self.credentials(), "No Anthropic key in the environment or the Keychain")
        let planner = ClaudePlanner(credentials: { credentials })
        let oneAMThursday = date("2026-11-12T06:00:00Z")   // 1:00 AM in New York
        let thursday = newYork.startOfDay(for: oneAMThursday)
        let prep = makeTask("Prep for ASIA 215 presentation")
        let email = makeTask("Send email to COMP 140 professor")
        let state = makeState(session: [prep, email])

        for (transcript, id, hour) in [("Move the ASIA 215 prep to tomorrow morning.", prep.id, nil as Int?),
                                       ("Remind me to send the COMP 140 email tomorrow at 10 am.", email.id, 10)] {
            let edit = try await planner.plan(transcript: transcript,
                                              context: PlannerContext(state: state, now: oneAMThursday, calendar: newYork))
            let (next, _) = PlanReducer.apply(edit, to: state, now: oneAMThursday, calendar: newYork)
            let schedule = try #require(next.commitments[id]?.placement.schedule, "\(transcript) → \(String(describing: next.commitments[id]?.placement))")
            let day = schedule.logicalDay(calendar: newYork, dayStartHour: next.settings.dayStartHour)
            print("\(transcript) → \(schedule)")
            #expect(day == thursday, "\(transcript) → \(schedule)")
            if let hour, case .at(let time) = schedule {
                #expect(newYork.component(.hour, from: time) == hour, "\(transcript) → \(time)")
            }
        }
    }
}
