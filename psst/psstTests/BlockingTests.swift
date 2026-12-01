//
//  BlockingTests.swift
//  psstTests
//

import Foundation
import Testing
@testable import psst

// Blocking (DESIGN §7.6): what's blocked, time given on a blocked site, and asking for it.
struct BlockRulesTests {
    let homework = makeTask("COMP 215 HW5", status: .active)
    let instagram = Foreground(app: "Arc", title: "Instagram", host: "instagram.com")
    let lecture = Foreground(app: "Arc", title: "Floating Point - CS Lecture", host: "youtube.com")
    let short = Foreground(app: "Arc", title: "lol", host: "youtube.com", isShortVideo: true)
    let docs = Foreground(app: "Arc", title: "Recursion", host: "docs.python.org")

    func reason(_ screen: Foreground, _ state: AppState, onBreak: Bool = false, at time: Date = now,
                purpose verdict: FocusVerdict? = nil) -> BlockReason? {
        BlockRules.reason(for: screen, task: homework, state: state, onBreak: onBreak, now: time, purposeVerdict: verdict)
    }

    func granted(_ site: String, minutes: Int = 3, purpose: String? = nil, at time: Date = now) -> AppState {
        var state = makeState(session: [homework])
        state.logFocus(FocusLogEntry(kind: .access, at: time, taskID: homework.id, site: site, minutes: minutes, purpose: purpose))
        return state
    }

    @Test func theOffTaskListIsBlockedYouTubeIncluded() {
        let state = makeState(session: [homework])
        #expect(reason(instagram, state) == .listed("instagram"))
        #expect(reason(lecture, state) == .listed("youtube.com"))
        #expect(reason(docs, state) == nil)
    }

    @Test func notOnABreakOrWhenTheTaskAllowsIt() {
        #expect(reason(instagram, makeState(session: [homework]), onBreak: true) == nil)
        var allowing = homework
        allowing.focus = FocusPolicy(mode: .relaxed, allow: ["instagram.com"])
        #expect(BlockRules.reason(for: instagram, task: allowing, state: makeState(session: [allowing]),
                                  onBreak: false, now: now) == nil)
    }

    @Test func timeGivenOpensTheSiteUntilItRunsOut() {
        let state = granted("instagram.com", minutes: 3)
        #expect(reason(instagram, state, at: now + minutes(2)) == nil)
        #expect(reason(instagram, state, at: now + minutes(3)) == .listed("instagram"))
        // Only for this task.
        let other = makeTask("Reading", status: .active)
        #expect(BlockRules.reason(for: instagram, task: other, state: state, onBreak: false, now: now + 60) == .listed("instagram"))
    }

    @Test func anOpenedSiteIsWatchedAgainstItsPurpose() {
        let state = granted("youtube.com", minutes: 30, purpose: "the floating point lecture")
        #expect(reason(lecture, state) == nil)
        #expect(reason(lecture, state, purpose: .on) == nil)
        #expect(reason(lecture, state, purpose: .off) == .offPurpose("the floating point lecture"))
        #expect(reason(short, state, purpose: .on) == .shorts, "Shorts never count")
    }

    // The feed, a profile, Saved: titled only "Instagram". Nothing to judge, and the way to the reel.
    @Test func pagesWithOnlyTheSitesNamePassWhileItsOpen() {
        let feed = Foreground(ActivitySnapshot(appName: "Arc", title: "Instagram", url: "https://www.instagram.com/"))
        #expect(BlockRules.isGenericPage(feed))
        #expect(BlockRules.isGenericPage(Foreground(app: "Arc", title: nil, host: "instagram.com")))
        #expect(!BlockRules.isGenericPage(lecture))
        let state = granted("instagram.com", minutes: 5, purpose: "finding the saved reel about hoodies")
        #expect(BlockRules.reason(for: feed, task: homework, state: state, onBreak: false, now: now, purposeVerdict: .off) == nil)
    }

    @Test func shortsAreSpottedFromTheAddress() {
        #expect(Foreground.isShortVideo("https://www.youtube.com/shorts/abc123"))
        #expect(!Foreground.isShortVideo("https://www.youtube.com/watch?v=abc"))
        #expect(!Foreground.isShortVideo("https://example.com/shorts/abc"))
        #expect(Foreground(ActivitySnapshot(appName: "Arc", title: "x", url: "https://m.youtube.com/shorts/x")).isShortVideo)
    }
}

struct FocusLogTests {
    @Test func theLogKeepsAWeek() {
        var state = AppState()
        state.logFocus(FocusLogEntry(kind: .rest, at: now - 8 * 86_400, minutes: 10))
        state.logFocus(FocusLogEntry(kind: .rest, at: now - 86_400, minutes: 10))
        state.logFocus(FocusLogEntry(kind: .denied, at: now, site: "instagram.com"))
        #expect(state.focusLog.map(\.at) == [now - 86_400, now])
        #expect(state.focusLog(since: now - 3600).map(\.kind) == [.denied])
    }

    @Test func itsSavedAndOlderFilesHaveNone() throws {
        var state = AppState()
        state.logFocus(FocusLogEntry(kind: .access, at: now, taskID: UUID(), site: "youtube.com", minutes: 30,
                                     purpose: "the lecture", said: "I need the lecture"))
        let data = try AppState.jsonEncoder().encode(state)
        #expect(try AppState.jsonDecoder().decode(AppState.self, from: data) == state)
        let old = Data(#"{"schemaVersion": 2, "commitments": []}"#.utf8)
        #expect(try AppState.jsonDecoder().decode(AppState.self, from: old).focusLog.isEmpty)
    }

    // A plan edit committed while the log grew keeps what happened meanwhile.
    @Test func aCommittedPlanKeepsTheLiveLog() {
        let base = makeState(session: [makeTask("Essay")])
        var live = base
        live.logFocus(FocusLogEntry(kind: .rest, at: now, minutes: 10))
        var proposed = base
        proposed.add(makeTask("Reading"), now: now)
        #expect(proposed.rebased(onto: live, from: base, now: now).focusLog == live.focusLog)
    }
}

struct AccessJudgeTests {
    let task = makeTask("COMP 215 HW5", status: .active, estimate: minutes(30), activeTime: minutes(20))

    @Test func answersStayWithinTheLimits() {
        #expect(AccessDecision(decision: .access, minutes: 500, purpose: " the lecture ", message: "").clamped
                == AccessDecision(decision: .access, minutes: 60, purpose: "the lecture", message: ""))
        #expect(AccessDecision(decision: .rest, minutes: nil, purpose: "x", message: "").clamped
                == AccessDecision(decision: .rest, minutes: 10, purpose: nil, message: ""))
        #expect(AccessDecision(decision: .no, minutes: 5, purpose: nil, message: "No.").clamped.minutes == nil)
    }

    @Test func claudeReadsTheTaskTheBlockAndWhatYouveHad() {
        let request = AccessRequest(task: task, site: "instagram.com", pageTitle: "Instagram", reason: .listed("instagram"),
                                    said: "I need a saved reel about recursion", now: now,
                                    log: [FocusLogEntry(kind: .rest, at: now - minutes(40), taskID: task.id, minutes: 10,
                                                        said: "tired")],
                                    taskTitles: [task.id: task.title], calendar: utc)
        let text = AccessPrompt.userMessage(request)
        #expect(text.contains("Title: COMP 215 HW5"))
        #expect(text.contains("Estimate: 30 min, worked so far: 20 min"))
        #expect(text.contains("instagram.com, which is on their always-blocked list"))
        #expect(text.contains("- 11:20 break of 10 min during COMP 215 HW5: \"tired\""))
        #expect(text.contains("Minutes since the last break ended: 30."))
        #expect(text.contains("<they_said>I need a saved reel about recursion</they_said>"))
    }

    @Test func itsAnswerIsRead() throws {
        let body = #"""
        {"content": [{"type": "text", "text": "{\"decision\": \"access\", \"minutes\": 3, \"purpose\": \"finding the saved reel\", \"message\": \"3 minutes to find the reel.\"}"}],
         "stop_reason": "end_turn", "model": "claude-opus-5-5"}
        """#
        let decision = try ClaudeAccessJudge.decision(from: Data(body.utf8), status: 200)
        #expect(decision == AccessDecision(decision: .access, minutes: 3, purpose: "finding the saved reel",
                                           message: "3 minutes to find the reel."))
        #expect(throws: PlannerError.self) { try ClaudeAccessJudge.decision(from: Data("{}".utf8), status: 500) }
    }
}

// Blocking as the app does it: at the first look, gone when you leave, lifted by time or a break.
@MainActor
struct BlockingMonitorTests {
    let homework = makeTask("COMP 215 HW5", status: .active)

    @Test func blockedAtTheFirstLookWithoutSettling() throws {
        let harness = FocusHarness([homework])
        harness.show(feed.app, feed.title, url: feed.url)
        harness.look()
        #expect(harness.blocker.isUp)
        let content = try #require(harness.monitor.block)
        #expect(content.site == "instagram.com")
        #expect(content.reason == .listed("instagram"))
        #expect(content.isWebPage)

        harness.settle(pythonDocs.app, pythonDocs.title, url: pythonDocs.url)
        #expect(!harness.blocker.isUp)
        #expect(harness.monitor.block == nil)
    }

    @Test func aBreakLiftsItAndIsLogged() {
        let harness = FocusHarness([homework])
        harness.show(feed.app, feed.title, url: feed.url)
        harness.look()
        harness.monitor.takeBreak(minutes: 10, said: "I feel lazy", now: harness.time)
        #expect(!harness.blocker.isUp)
        #expect(harness.store.state.focusLog.map(\.kind) == [.rest])
        #expect(harness.store.state.focusLog.first?.said == "I feel lazy")
        harness.look(after: 60)
        #expect(!harness.blocker.isUp, "still on the break")
        harness.look(after: 600)
        #expect(harness.blocker.isUp, "back once it's over")
    }

    @Test func timeGivenLiftsItCountsAsOnTaskAndCountsDown() {
        let harness = FocusHarness([homework])
        harness.show(feed.app, feed.title, url: feed.url)
        harness.look()
        harness.store.logFocus(FocusLogEntry(kind: .access, at: harness.time, taskID: homework.id,
                                             site: "instagram.com", minutes: 3, purpose: nil))
        harness.monitor.refresh()
        #expect(!harness.blocker.isUp)
        #expect(harness.monitor.activeAccess?.site == "instagram.com")
        harness.look(after: 3)
        #expect(harness.monitor.verdict == .on)
        harness.stay(for: 180)
        #expect(harness.blocker.isUp, "the time ran out")
        #expect(harness.monitor.activeAccess == nil)
    }

    // A strict task's shield doesn't pile on top of the block.
    @Test func theBlockStandsInForTheShield() {
        var strict = homework
        strict.focus = FocusPolicy(mode: .strict, scope: "COMP 215")
        let harness = FocusHarness([strict])
        harness.settle(feed.app, feed.title, url: feed.url)
        harness.stay(for: 60)
        #expect(harness.blocker.isUp)
        #expect(!harness.shield.isUp)
    }

    @Test func nothingIsBlockedWithoutATask() {
        let harness = FocusHarness([makeTask("Later thing")])
        harness.show(feed.app, feed.title, url: feed.url)
        harness.look()
        #expect(!harness.blocker.isUp)
    }
}

// Asking: Claude's answer applied.
@MainActor
struct BlockFlowTests {
    struct FakeAccessJudge: AccessJudging {
        var answer: AccessDecision
        func decide(_ request: AccessRequest) async throws -> AccessDecision { answer }
    }

    let homework = makeTask("COMP 215 HW5", status: .active)

    func blocked(answer: AccessDecision) -> (FocusHarness, BlockFlow) {
        let harness = FocusHarness([homework])
        harness.show(feed.app, feed.title, url: feed.url)
        harness.look()
        let flow = BlockFlow(store: harness.store, focus: harness.monitor, judge: FakeAccessJudge(answer: answer),
                             speech: nil, clock: { harness.time })
        return (harness, flow)
    }

    @Test func timeGivenOpensTheSite() async {
        let (harness, flow) = blocked(answer: AccessDecision(decision: .access, minutes: 3, purpose: "finding the saved reel",
                                                            message: "3 minutes to find the reel."))
        await flow.ask("I need a saved reel that explains part of this homework")
        #expect(flow.phase == .answered("3 minutes to find the reel.", granted: true))
        let entry = harness.store.state.focusLog.last
        #expect(entry?.kind == .access && entry?.site == "instagram.com" && entry?.minutes == 3)
        #expect(entry?.purpose == "finding the saved reel")
        #expect(!harness.blocker.isUp)
    }

    @Test func aBreakStartsOne() async {
        let (harness, flow) = blocked(answer: AccessDecision(decision: .rest, minutes: 10, purpose: nil, message: "Take 10."))
        await flow.ask("I feel lazy and want to scroll")
        #expect(harness.monitor.isOnBreak(now: harness.time + 60))
        #expect(!harness.blocker.isUp)
    }

    @Test func aNoStaysOnTheScreenAndIsRemembered() async {
        let (harness, flow) = blocked(answer: AccessDecision(decision: .no, minutes: nil, purpose: nil,
                                                            message: "You had a break 15 minutes ago."))
        await flow.ask("just five minutes")
        #expect(flow.phase == .answered("You had a break 15 minutes ago.", granted: false))
        #expect(harness.blocker.isUp)
        #expect(harness.store.state.focusLog.last?.kind == .denied)
    }

    @Test func nothingSaidAsksAgain() async {
        let (_, flow) = blocked(answer: AccessDecision(decision: .no, minutes: nil, purpose: nil, message: ""))
        await flow.ask("   ")
        if case .failed = flow.phase {} else { Issue.record("expected a prompt to say something") }
    }
}
