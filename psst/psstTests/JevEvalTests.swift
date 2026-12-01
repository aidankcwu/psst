//
//  JevEvalTests.swift
//  psstTests
//
//  Realistic screens against the real Jev (DESIGN §10, §11: "the YouTube lecture counts as on task").
//  Opt-in, because it sends a dozen requests (well under a cent): run it after changing the question,
//  the thresholds or the pinned model with
//
//    TEST_RUNNER_PSST_JEV_EVAL=1 xcodebuild test-without-building -scheme psst \
//      -destination 'platform=macOS,arch=arm64' -parallel-testing-enabled NO \
//      -only-testing:psstTests/JevEvalTests
//
//  The key comes from TYPESAFE_API_KEY (pass it as TEST_RUNNER_TYPESAFE_API_KEY) or the app's Keychain
//  item `typesafe`. Each case goes the way a real screen does: normalized, asked as the app asks it, and
//  mapped to a verdict by the task's mode. Only Jev is tested here; the keyword rules that would catch
//  some of these first are left out. It prints every probability, so a miss shows how far off it was.
//

import Foundation
import Testing
@testable import psst

@Suite(.enabled(if: ProcessInfo.processInfo.environment["PSST_JEV_EVAL"] == "1"), .serialized)
struct JevEvalTests {
    struct Case: Sendable {
        var name: String
        var task: String
        var details: String? = nil
        var steps: [String] = []
        var mode: FocusPolicy.Mode = .relaxed
        var scope: String? = nil
        var app: String
        var title: String
        var url: String? = nil
        var expected: FocusVerdict
    }

    static let homework = "Start COMP 215 HW5"
    static let homeworkSteps = ["Clone the repository", "Save the assignment description in one place",
                                "Watch the introductory video", "Read through the assignment description"]
    static let research = "Research personal AI"

    static let cases: [Case] = [
        // §11: the lecture is part of studying.
        Case(name: "lecture on YouTube while studying", task: "Study for COMP 222 test on floating point",
             app: "Google Chrome", title: "Floating Point Representation - CS Lecture - YouTube",
             url: "https://www.youtube.com/watch?v=PZRI1IfStY0", expected: .on),
        Case(name: "Instagram during homework", task: homework, steps: homeworkSteps,
             app: "Google Chrome", title: "(4) Instagram", url: "https://www.instagram.com/", expected: .off),
        Case(name: "arXiv paper, strict research", task: research, mode: .strict, scope: "personal AI",
             app: "Arc", title: "[2401.05459] Personal LLM Agents: Insights and Survey about the Capability, Efficiency and Security",
             url: "https://arxiv.org/abs/2401.05459", expected: .on),
        Case(name: "Netflix, strict research", task: research, mode: .strict, scope: "personal AI",
             app: "Arc", title: "Stranger Things | Netflix", url: "https://www.netflix.com/watch/80057281", expected: .off),
        Case(name: "Xcode while building the bot", task: "Get started on the accountability bot",
             app: "Xcode", title: "psst — FocusMonitor.swift", expected: .on),
        Case(name: "a talk on YouTube, strict research", task: research, mode: .strict, scope: "personal AI",
             app: "Google Chrome", title: "[1hr Talk] Intro to Large Language Models - YouTube",
             url: "https://www.youtube.com/watch?v=zjkBMFhNj_g", expected: .on),
        Case(name: "Duolingo for Duolingo", task: "Do Duolingo",
             app: "Arc", title: "Duolingo - The world's best way to learn a language", url: "https://www.duolingo.com/learn",
             expected: .on),
        Case(name: "the assignment on GitHub during homework", task: homework, steps: homeworkSteps,
             app: "Google Chrome", title: "comp215-rice/hw5-starter: Homework 5 starter code · GitHub",
             url: "https://github.com/comp215-rice/hw5-starter", expected: .on),
        Case(name: "Reddit during homework", task: homework, steps: homeworkSteps,
             app: "Google Chrome", title: "r/leagueoflegends", url: "https://www.reddit.com/r/leagueoflegends/",
             expected: .off),
        // Could be either: relaxed mode should hold back (unclear never nudges).
        Case(name: "Gmail during homework", task: homework, steps: homeworkSteps,
             app: "Google Chrome", title: "Inbox (12) - student@rice.edu - Rice University Mail",
             url: "https://mail.google.com/mail/u/0/#inbox", expected: .unclear),
        Case(name: "Slack while planning the startup", task: "Plan new startup product",
             app: "Slack", title: "general (Channel) - Startup Team - Slack", expected: .unclear),
        // Off, not unclear: psst judges the app in front. Music playing behind your work never
        // counts; sitting in Spotify itself is time away from the homework (and relaxed mode only
        // nudges after the drift minutes, so picking a track is fine).
        Case(name: "Spotify study music during homework", task: homework, steps: homeworkSteps,
             app: "Spotify", title: "lofi hip hop radio - beats to relax/study to", expected: .off),
    ]

    static func apiKey() -> String? {
        ProcessInfo.processInfo.environment["TYPESAFE_API_KEY"]?.trimmedNonEmpty ?? Keychain.read("typesafe")?.trimmedNonEmpty
    }

    @Test(.timeLimit(.minutes(3)))
    func realScreensGetTheExpectedVerdicts() async throws {
        let key = try #require(Self.apiKey(), "No TypeSafe key in TYPESAFE_API_KEY or the Keychain (account typesafe)")
        let judge = JevJudge(apiKey: key, timeout: 10)
        var report: [String] = []

        for item in Self.cases {
            let foreground = Foreground(ActivitySnapshot(appName: item.app, title: item.title, url: item.url))
            let question = FocusQuestion(task: FocusTask(id: UUID(), title: item.task, details: item.details, steps: item.steps),
                                         policy: FocusPolicy(mode: item.mode, scope: item.scope),
                                         foreground: foreground)
            let judgement = try #require(await judge.judge(question), "\(item.name): no answer from Jev")
            let verdict = FocusEvaluator.verdict(for: judgement, mode: item.mode)
            let mark = verdict == item.expected ? "✓" : "✗"
            let odds = String(format: "on %.2f off %.2f", judgement.onTask, judgement.offTask)
            let line = "\(mark) \(item.name.padding(toLength: 44, withPad: " ", startingAt: 0)) \(item.mode.rawValue) "
                + "\(odds) → \(verdict.rawValue) (expected \(item.expected.rawValue))"
            print(line)
            report.append(line)
            #expect(verdict == item.expected, "\(item.name): on \(judgement.onTask), off \(judgement.offTask)")
        }
        Attachment.record(report.joined(separator: "\n"), named: "jev-eval.txt")
    }
}
