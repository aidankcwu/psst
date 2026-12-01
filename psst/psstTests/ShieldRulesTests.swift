//
//  ShieldRulesTests.swift
//  psstTests
//

import Foundation
import Testing
@testable import psst

// When the strict-mode shield is due (DESIGN §7.3), and the quiet after an answer it shares with the
// off-task pop-ups (OffTaskQuiet).
struct ShieldRulesTests {
    let grace: TimeInterval = 20

    func due(_ quiet: OffTaskQuiet, strict: Bool = true, streak: TimeInterval, at time: Date = now) -> Bool {
        ShieldRules.isDue(strict: strict, streak: streak, quiet: quiet, grace: grace, now: time)
    }

    @Test func dueOnceOffAStrictTaskForTheGrace() {
        let quiet = OffTaskQuiet()
        #expect(!due(quiet, streak: 0))
        #expect(!due(quiet, streak: 19))
        #expect(due(quiet, streak: 20))
        #expect(due(quiet, streak: 300))
    }

    @Test func neverOnARelaxedTask() {
        #expect(!due(OffTaskQuiet(), strict: false, streak: 3600))
    }

    @Test func backToItComesBackAfterAFreshGrace() {
        var quiet = OffTaskQuiet()
        quiet.backToIt(streak: 25)
        #expect(quiet.offTask(sinceAnswer: 30) == 5)
        #expect(!due(quiet, streak: 25))
        #expect(!due(quiet, streak: 44))
        #expect(due(quiet, streak: 45))

        quiet.backToIt(streak: 45)
        #expect(!due(quiet, streak: 64))
        #expect(due(quiet, streak: 65))
    }

    @Test func backOnTaskStartsOver() {
        var quiet = OffTaskQuiet()
        quiet.backToIt(streak: 100)
        quiet.streakEnded()
        #expect(!due(quiet, streak: 19))
        #expect(due(quiet, streak: 20))
    }

    @Test func aBreakHoldsItForItsLength() {
        var quiet = OffTaskQuiet()
        quiet.takeBreak(minutes: 10, now: now)
        #expect(quiet.isOnBreak(now: now + minutes(9)))
        #expect(!due(quiet, streak: 500, at: now + minutes(9)))
        #expect(!quiet.isOnBreak(now: now + minutes(10)))
    }

    // Still off task when the break ends: the count starts from there, so another full grace first.
    @Test func whenABreakEndsTheCountStartsAgain() {
        var quiet = OffTaskQuiet()
        quiet.takeBreak(minutes: 5, now: now)
        let early = quiet.endBreak(ifOverAt: now + minutes(4), streak: 240)
        let onTime = quiet.endBreak(ifOverAt: now + minutes(5), streak: 300)
        let again = quiet.endBreak(ifOverAt: now + minutes(5), streak: 300)
        #expect(!early)
        #expect(onTime)
        #expect(!again, "only once")
        #expect(!due(quiet, streak: 319, at: now + minutes(5)))
        #expect(due(quiet, streak: 320, at: now + minutes(5)))
    }

    @Test func aBreakOutlastsGettingBackOnTask() {
        var quiet = OffTaskQuiet()
        quiet.takeBreak(minutes: 5, now: now)
        quiet.streakEnded()
        #expect(!due(quiet, streak: 30, at: now + minutes(2)))
        #expect(due(quiet, streak: 30, at: now + minutes(5)))
    }

    // The pop-ups' shape: Back to it first, then what's likeliest.
    @Test func theShieldAsksLikeThePopUps() {
        let other = NudgeAnswer(choice: .switchTo(UUID()), label: "Reading")
        let withScreen = ShieldRules.prompt(allowEntry: "youtube.com", otherTasks: [other])
        #expect(withScreen.yes == .backToIt)
        #expect(withScreen.no == .forThisTask)
        #expect(withScreen.more.map(\.label) == ["Take a break", "I'm on another task",
                                                 "Block youtube.com for tasks like this"])
        #expect(withScreen.close == .backToIt)

        let nothingToAllow = ShieldRules.prompt(allowEntry: nil, otherTasks: [])
        #expect(nothingToAllow.no == .takeABreak)
        #expect(nothingToAllow.more.isEmpty, "the break is already the plain button")
    }
}

// The relaxed nudges stay out of the shield's way: a strict task off task gets the shield only.
struct StrictNudgeTests {
    func kinds(_ task: Commitment, offTask: TimeInterval, settings: UserSettings = .defaults) -> Set<Nudge.Kind> {
        Set(NudgeRules.due(in: makeState(session: [task], settings: settings), now: now, offTaskFor: offTask,
                           distraction: "youtube.com").map(\.kind))
    }

    @Test func aStrictTaskGetsNoDriftPanel() {
        var strict = makeTask("Research personal AI", status: .active)
        strict.focus = FocusPolicy(mode: .strict, scope: "personal AI")
        #expect(kinds(strict, offTask: minutes(30)).isEmpty)

        var relaxed = strict
        relaxed.focus = FocusPolicy(mode: .relaxed)
        #expect(kinds(relaxed, offTask: minutes(30)) == [.drift])
    }

    @Test func aStrictTaskGetsNoDerailButStillItsTimeNudges() {
        var strict = makeTask("Research personal AI", status: .active, estimate: minutes(20), activeTime: minutes(30))
        strict.focus = FocusPolicy(mode: .strict)
        #expect(kinds(strict, offTask: minutes(30)) == [.checkIn, .overdue])
    }

    @Test func theDefaultModeCountsForTasksWithoutTheirOwnFocus() {
        var settings = UserSettings.defaults
        settings.defaultFocusMode = .strict
        let task = makeTask("Essay", status: .active)
        #expect(kinds(task, offTask: minutes(30), settings: settings).isEmpty)
        #expect(kinds(task, offTask: minutes(30)) == [.drift])
    }
}
