//
//  FocusMonitorTests.swift
//  psstTests
//

import Foundation
import Testing
@testable import psst

// MARK: - Fakes

@MainActor
final class FakeReader: ActivityReading {
    var snapshot: ActivitySnapshot?
    private(set) var reads = 0

    func start(onSwitch: @escaping () -> Void) {}

    func read() -> ActivitySnapshot? {
        reads += 1
        return snapshot
    }
}

@MainActor
final class FakePresence: PresenceSensing {
    var present = true
    func isPresent(idleLimit: TimeInterval) -> Bool { present }
}

@MainActor
final class RecordingShield: ShieldPresenting {
    private(set) var shown: [ShieldContent] = []
    private(set) var hides = 0
    private(set) var isUp = false

    func show(_ content: ShieldContent, onChoice: @escaping (NudgeChoice) -> Void) {
        shown.append(content)
        isUp = true
    }

    func hide() {
        hides += 1
        isUp = false
    }
}

@MainActor
final class RecordingBlocker: BlockPresenting {
    private(set) var shown: [BlockContent] = []
    private(set) var isUp = false

    func show(_ content: BlockContent) {
        shown.append(content)
        isUp = true
    }

    func hide() {
        isUp = false
    }
}

// Answers every question the same way (or with nothing, like a failed request), and keeps them.
actor FakeJudge: RelevanceJudge {
    private(set) var questions: [FocusQuestion] = []
    private let answer: FocusJudgement?

    init(_ answer: FocusJudgement?) {
        self.answer = answer
    }

    func judge(_ question: FocusQuestion) async -> FocusJudgement? {
        questions.append(question)
        return answer
    }
}

// A FocusMonitor over a store with one active task, a fake screen and a clock the test moves.
@MainActor
final class FocusHarness {
    let store: AppStore
    let reader = FakeReader()
    let presence = FakePresence()
    let shield = RecordingShield()
    let blocker = RecordingBlocker()
    var judge: FakeJudge?
    var time = now
    private(set) var backOnTask: [UUID] = []
    private(set) var monitor: FocusMonitor!

    init(_ tasks: [Commitment], settings: UserSettings = .defaults, judge: FakeJudge? = nil,
         similarity: (any TaskSimilarityJudging)? = nil) {
        store = AppStore(persistence: InMemoryPersistence(makeState(session: tasks, settings: settings)))
        self.judge = judge
        monitor = FocusMonitor(store: store, reader: reader, presence: presence, judge: { [unowned self] in self.judge },
                               shield: shield, blocker: blocker, similarity: similarity, ownBundleID: psstBundleID,
                               clock: { [unowned self] in self.time })
        monitor.onBackOnTask = { [unowned self] in self.backOnTask.append($0) }
    }

    var taskID: UUID { store.state.currentTask!.id }

    func show(_ app: String, _ title: String?, url: String? = nil, bundleID: String? = nil) {
        reader.snapshot = ActivitySnapshot(appName: app, bundleID: bundleID, title: title, url: url)
    }

    // One look at the screen, `seconds` after the last.
    func look(after seconds: TimeInterval = 0) {
        time += seconds
        monitor.sample(now: time)
    }

    // A new screen, looked at right as it appears (an app switch) and again once it has settled, 3 s later.
    func settle(_ app: String, _ title: String?, url: String? = nil) {
        show(app, title, url: url)
        look()
        look(after: 3)
    }

    // Looks every 5 s for `seconds`.
    func stay(for seconds: TimeInterval) {
        for _ in 0..<Int(seconds / 5) { look(after: 5) }
    }
}

// The defaults block YouTube outright (DESIGN §7.6); tests of judging a YouTube page leave it to the judge.
let youTubeJudged: UserSettings = {
    var settings = UserSettings.defaults
    settings.offTaskKeywords.removeAll { $0 == "youtube.com" }
    return settings
}()

let lecture = (app: "Google Chrome", title: "Floating Point Representation - CS Lecture - YouTube",
               url: "https://www.youtube.com/watch?v=abc")
let feed = (app: "Google Chrome", title: "(2) Instagram", url: "https://www.instagram.com/")
let pythonDocs = (app: "Google Chrome", title: "15. Floating-Point Arithmetic", url: "https://docs.python.org/3/tutorial/floatingpoint.html")

// MARK: - Tests

@MainActor
struct FocusMonitorTests {
    let homework = makeTask("Start COMP 215 HW5", status: .active)
    let duolingo = makeTask("Do Duolingo")

    var strictResearch: Commitment {
        var task = makeTask("Research personal AI", status: .active)
        task.focus = FocusPolicy(mode: .strict, scope: "personal AI")
        return task
    }

    // MARK: Settling and asking

    @Test func aScreenIsJudgedOnlyOnceItHasSettled() async {
        let judge = FakeJudge(FocusJudgement(onTask: 0.9, offTask: 0.1))
        let harness = FocusHarness([homework], settings: youTubeJudged, judge: judge)

        harness.show(lecture.app, lecture.title, url: lecture.url)
        harness.look()
        harness.look(after: 2)
        await harness.monitor.waitForJudgements()
        #expect(await judge.questions.isEmpty)
        #expect(harness.monitor.verdict == nil)

        harness.look(after: 1)   // the same screen for 3 s
        await harness.monitor.waitForJudgements()
        let asked = await judge.questions
        #expect(asked.count == 1)
        #expect(asked.first?.foreground == Foreground(app: "Google Chrome", title: "Floating Point Representation - CS Lecture",
                                                      host: "youtube.com"))
        #expect(asked.first?.task.title == "Start COMP 215 HW5")
        #expect(harness.monitor.verdict == .on)

        // Unchanged after that: the verdict stands, and nobody is asked again.
        harness.look(after: 5)
        harness.look(after: 5)
        await harness.monitor.waitForJudgements()
        #expect(await judge.questions.count == 1)
    }

    @Test func aScreenThatKeepsChangingWaitsToSettle() async {
        let judge = FakeJudge(FocusJudgement(onTask: 0.9, offTask: 0.1))
        let harness = FocusHarness([homework], judge: judge)
        harness.show(lecture.app, lecture.title, url: lecture.url)
        harness.look()
        harness.show(pythonDocs.app, pythonDocs.title, url: pythonDocs.url)
        harness.look(after: 2)
        harness.look(after: 2)   // 4 s since the first, but only 2 since this one appeared
        await harness.monitor.waitForJudgements()
        #expect(await judge.questions.isEmpty)
        harness.look(after: 1)
        await harness.monitor.waitForJudgements()
        #expect(await judge.questions.map(\.foreground.host) == ["docs.python.org"])
    }

    @Test func oneRequestPerScreenAtATime() async {
        let judge = FakeJudge(FocusJudgement(onTask: 0.9, offTask: 0.1))
        let harness = FocusHarness([homework], settings: youTubeJudged, judge: judge)

        // A, then B, then A again, all before any answer comes back.
        harness.settle(lecture.app, lecture.title, url: lecture.url)
        harness.settle(pythonDocs.app, pythonDocs.title, url: pythonDocs.url)
        harness.settle(lecture.app, lecture.title, url: lecture.url)
        #expect(harness.monitor.verdict == nil)

        await harness.monitor.waitForJudgements()
        #expect(await judge.questions.compactMap(\.foreground.host).sorted() == ["docs.python.org", "youtube.com"])
        #expect(harness.monitor.verdict == .on)   // A's answer, since A is in front

        // B's answer was kept, so going back to B asks nobody.
        harness.settle(pythonDocs.app, pythonDocs.title, url: pythonDocs.url)
        await harness.monitor.waitForJudgements()
        #expect(await judge.questions.count == 2)
        #expect(harness.monitor.verdict == .on)
    }

    @Test func anAnswerForAScreenYouLeftIsKeptButNotApplied() async throws {
        let judge = FakeJudge(FocusJudgement(onTask: 0.05, offTask: 0.95))
        let harness = FocusHarness([homework], judge: judge)
        harness.settle(pythonDocs.app, pythonDocs.title, url: pythonDocs.url)
        harness.show("Xcode", "psst — FocusMonitor.swift")
        harness.look(after: 1)   // Xcode is settling when the docs' answer arrives
        await harness.monitor.waitForJudgements()
        #expect(harness.monitor.verdict == nil)
        #expect(harness.monitor.offTaskStreak == 0)
        let docs = try #require(await judge.questions.first)
        #expect(harness.monitor.cachedVerdict(for: docs) == .off)
    }

    // MARK: The streak

    @Test func theStreakGrowsOnlyWhileYouArePresent() {
        let harness = FocusHarness([homework])   // Instagram is on the default off-task list
        harness.settle(feed.app, feed.title, url: feed.url)
        #expect(harness.monitor.verdict == .off)
        #expect(harness.monitor.offTaskStreak == 0)
        #expect(harness.monitor.distraction == "instagram.com")

        harness.look(after: 5)
        #expect(harness.monitor.offTaskStreak == 5)

        harness.presence.present = false
        harness.look(after: 5)   // you were here at the start of those 5 s
        #expect(harness.monitor.offTaskStreak == 10)
        harness.look(after: 5)
        harness.look(after: 5)
        #expect(harness.monitor.offTaskStreak == 10)

        harness.presence.present = true
        harness.look(after: 5)   // back now; the time away doesn't count
        #expect(harness.monitor.offTaskStreak == 10)
        harness.look(after: 5)
        #expect(harness.monitor.offTaskStreak == 15)
    }

    @Test func aLongGapCountsOnlyAStep() {
        let harness = FocusHarness([homework])
        harness.settle(feed.app, feed.title, url: feed.url)
        harness.look(after: 3600)   // the Mac slept with the feed open
        #expect(harness.monitor.offTaskStreak == 10)
    }

    @Test func pendingAndUnclearPauseTheStreak() async {
        let judge = FakeJudge(FocusJudgement(onTask: 0.5, offTask: 0.5))   // relaxed: unclear
        let harness = FocusHarness([homework], judge: judge)
        harness.settle(feed.app, feed.title, url: feed.url)
        harness.stay(for: 10)
        #expect(harness.monitor.offTaskStreak == 10)

        harness.settle(pythonDocs.app, pythonDocs.title, url: pythonDocs.url)   // settling, then asking
        harness.stay(for: 10)
        #expect(harness.monitor.verdict == nil)
        #expect(harness.monitor.offTaskStreak == 10)

        await harness.monitor.waitForJudgements()
        #expect(harness.monitor.verdict == .unclear)
        harness.stay(for: 10)
        #expect(harness.monitor.offTaskStreak == 10)
        #expect(harness.monitor.distraction == "instagram.com")   // still what the streak was spent on

        harness.settle(feed.app, feed.title, url: feed.url)
        harness.stay(for: 5)
        #expect(harness.monitor.offTaskStreak == 15)
        #expect(harness.backOnTask.isEmpty)
    }

    @Test func backOnTaskEndsTheStreak() {
        var settings = UserSettings.defaults
        settings.fineKeywords = ["xcode"]
        let harness = FocusHarness([homework], settings: settings)
        harness.settle(feed.app, feed.title, url: feed.url)
        harness.stay(for: 10)

        harness.settle("Xcode", "psst — FocusMonitor.swift")
        #expect(harness.monitor.verdict == .on)
        #expect(harness.monitor.offTaskStreak == 0)
        #expect(harness.monitor.distraction == nil)
        #expect(harness.backOnTask == [harness.taskID])
    }

    @Test func aNewTaskStartsAFreshStreak() {
        let harness = FocusHarness([homework, duolingo])
        harness.settle(feed.app, feed.title, url: feed.url)
        harness.stay(for: 10)

        harness.store.complete(homework.id, now: harness.time)
        harness.look(after: 5)   // judged again at once, for Duolingo
        #expect(harness.monitor.verdict == .off)
        #expect(harness.monitor.offTaskStreak == 0)
        harness.look(after: 5)
        #expect(harness.monitor.offTaskStreak == 5)
        #expect(harness.backOnTask.isEmpty)
    }

    @Test func psstItselfIsIgnored() {
        let harness = FocusHarness([homework])
        harness.settle(feed.app, feed.title, url: feed.url)
        harness.stay(for: 5)

        harness.show("psst", "Settings", bundleID: psstBundleID)
        harness.look(after: 5)
        harness.look(after: 5)
        #expect(harness.monitor.verdict == .off)       // it stands
        #expect(harness.monitor.offTaskStreak == 10)   // and waits

        harness.show(feed.app, feed.title, url: feed.url)
        harness.look(after: 5)   // the same screen as before psst: no settling again
        harness.look(after: 5)
        #expect(harness.monitor.verdict == .off)
        #expect(harness.monitor.offTaskStreak == 15)
    }

    @Test func noCurrentTaskMeansNothingIsRead() {
        let harness = FocusHarness([homework])
        harness.settle(feed.app, feed.title, url: feed.url)
        harness.store.complete(homework.id, now: harness.time)
        let reads = harness.reader.reads
        harness.look(after: 5)
        #expect(harness.reader.reads == reads)
        #expect(harness.monitor.verdict == nil)
        #expect(harness.monitor.offTaskStreak == 0)
    }

    // MARK: The judge

    @Test func aFailedJudgementFallsBackAndIsntKept() async throws {
        let judge = FakeJudge(nil)
        let harness = FocusHarness([strictResearch], judge: judge)
        harness.settle(pythonDocs.app, pythonDocs.title, url: pythonDocs.url)
        await harness.monitor.waitForJudgements()
        #expect(harness.monitor.verdict == .off)   // strict, with no answer
        let asked = try #require(await judge.questions.first)
        #expect(harness.monitor.cachedVerdict(for: asked) == nil)

        let relaxed = FocusHarness([homework], judge: FakeJudge(nil))
        relaxed.settle(pythonDocs.app, pythonDocs.title, url: pythonDocs.url)
        await relaxed.monitor.waitForJudgements()
        #expect(relaxed.monitor.verdict == .unclear)
    }

    @Test func turningJevOffDropsItsVerdicts() async throws {
        let judge = FakeJudge(FocusJudgement(onTask: 0.9, offTask: 0.1))
        let harness = FocusHarness([homework], judge: judge)
        harness.settle(pythonDocs.app, pythonDocs.title, url: pythonDocs.url)
        await harness.monitor.waitForJudgements()
        let asked = try #require(await judge.questions.first)
        #expect(harness.monitor.cachedVerdict(for: asked) == .on)

        harness.judge = nil   // "Use Jev" off, or the key removed
        harness.look(after: 5)
        #expect(harness.monitor.verdict == .unclear)
        #expect(harness.monitor.cachedVerdict(for: asked) == nil)
    }

    // MARK: The shield

    @Test func theShieldComesUpAfterTheGraceOnAStrictTask() throws {
        let harness = FocusHarness([strictResearch])   // no judge: whatever isn't allowed is off
        harness.settle(pythonDocs.app, pythonDocs.title, url: pythonDocs.url)
        #expect(harness.monitor.verdict == .off)
        harness.stay(for: 15)
        #expect(!harness.monitor.isShieldUp)
        harness.stay(for: 5)
        #expect(harness.monitor.isShieldUp)
        let content = try #require(harness.shield.shown.last)
        #expect(content == ShieldContent(taskTitle: "Research personal AI", scope: "personal AI",
                                         distraction: "docs.python.org", allowEntry: "docs.python.org"))
    }

    @Test func backToItHidesItUntilAnotherGracePasses() {
        let harness = FocusHarness([strictResearch])
        harness.settle(pythonDocs.app, pythonDocs.title, url: pythonDocs.url)
        harness.stay(for: 20)
        harness.monitor.respond(.backToIt, now: harness.time)
        #expect(!harness.monitor.isShieldUp)
        #expect(!harness.shield.isUp)

        harness.stay(for: 15)
        #expect(!harness.monitor.isShieldUp)
        harness.stay(for: 5)
        #expect(harness.monitor.isShieldUp)
        #expect(harness.shield.shown.count == 2)
    }

    // A break holds it for its length; still off task after it, it's back after a fresh grace, and
    // psst says the break is over (once).
    @Test func aBreakHoldsItThenAFreshGrace() {
        let harness = FocusHarness([strictResearch])
        var breaksOver = 0
        harness.monitor.onBreakOver = { breaksOver += 1 }
        harness.settle(pythonDocs.app, pythonDocs.title, url: pythonDocs.url)
        harness.stay(for: 20)
        harness.monitor.respond(.takeBreak(minutes: 5), now: harness.time)
        #expect(harness.monitor.isOnBreak(now: harness.time))
        harness.stay(for: 295)
        #expect(!harness.monitor.isShieldUp)
        harness.stay(for: 5)
        #expect(breaksOver == 1)
        #expect(!harness.monitor.isShieldUp)
        harness.stay(for: 20)
        #expect(harness.monitor.isShieldUp)
        #expect(breaksOver == 1)
    }

    // "I'm on another task" from the shield starts that task.
    @Test func switchingTaskStartsIt() {
        let reading = makeTask("Reading")
        let harness = FocusHarness([strictResearch, reading])
        harness.settle(pythonDocs.app, pythonDocs.title, url: pythonDocs.url)
        harness.stay(for: 20)
        #expect(harness.shield.shown.last?.otherTasks == [NudgeAnswer(choice: .switchTo(reading.id), label: "Reading")])
        harness.monitor.respond(.switchTo(reading.id), now: harness.time)
        #expect(harness.store.state.currentTask?.id == reading.id)
    }

    @Test func gettingBackOnTaskTakesTheShieldDown() {
        var task = strictResearch
        task.focus?.allow = ["arxiv.org"]
        let harness = FocusHarness([task])
        harness.settle(pythonDocs.app, pythonDocs.title, url: pythonDocs.url)
        harness.stay(for: 20)
        #expect(harness.monitor.isShieldUp)
        harness.settle("Arc", "Personal LLM Agents", url: "https://arxiv.org/abs/2401.05459")
        #expect(!harness.monitor.isShieldUp)
        #expect(harness.shield.hides == 1)
    }

    @Test func itsRelatedAllowsTheSiteAndFlipsTheCachedVerdict() async throws {
        let judge = FakeJudge(FocusJudgement(onTask: 0.1, offTask: 0.9))
        let harness = FocusHarness([strictResearch], settings: youTubeJudged, judge: judge)
        harness.settle(lecture.app, "Andrej Karpathy: Intro to Large Language Models - YouTube", url: lecture.url)
        await harness.monitor.waitForJudgements()
        #expect(harness.monitor.verdict == .off)
        let before = try #require(await judge.questions.first)
        #expect(harness.monitor.cachedVerdict(for: before) == .off)
        harness.stay(for: 20)
        #expect(harness.monitor.isShieldUp)

        harness.monitor.respond(.allowScreen, now: harness.time)
        let task = try #require(harness.store.state.commitments[harness.taskID])
        #expect(task.focus == FocusPolicy(mode: .strict, scope: "personal AI", allow: ["youtube.com"]))
        #expect(harness.monitor.verdict == .on)
        #expect(harness.monitor.offTaskStreak == 0)
        #expect(!harness.monitor.isShieldUp)
        #expect(!harness.shield.isUp)

        var after = before
        after.policy = FocusPolicy.effective(for: task, settings: harness.store.state.settings)
        #expect(harness.monitor.cachedVerdict(for: after) == .on)

        // It sticks: the screen stays on task, and Jev isn't asked again.
        harness.stay(for: 30)
        await harness.monitor.waitForJudgements()
        #expect(harness.monitor.verdict == .on)
        #expect(await judge.questions.count == 1)
    }

    @Test func switchingTheTaskToRelaxedTakesTheShieldDown() {
        let harness = FocusHarness([strictResearch])
        harness.settle(pythonDocs.app, pythonDocs.title, url: pythonDocs.url)
        harness.stay(for: 20)
        #expect(harness.monitor.isShieldUp)
        harness.store.setFocus(harness.taskID, FocusPolicy(mode: .relaxed, scope: "personal AI"))
        harness.look(after: 5)
        #expect(!harness.monitor.isShieldUp)
    }
}
