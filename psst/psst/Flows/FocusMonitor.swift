//
//  FocusMonitor.swift
//  psst
//

import Foundation
import Observation
import os

// What the screen says about your focus (DESIGN §7.1). It reads what's in front of you on every app
// switch and every few seconds, waits for it to settle, judges it (FocusEvaluator's rules, then Jev,
// remembered in a cache), and keeps the off-task streak that NudgeEngine nudges from. On a strict
// task it raises the shield (ShieldRules). Anything on your Off task list is blocked outright, at the
// first look, until you leave it or are given time on it (BlockRules, DESIGN §7.6).
@Observable
final class FocusMonitor {
    // The current screen's verdict. nil while there's nothing to judge (no current task), the screen
    // is settling, or the judge hasn't answered yet. All of those, like unclear, pause the streak.
    private(set) var verdict: FocusVerdict?
    // How long you've been off the current task in a row, counting only time you were present:
    // off grows it, on resets it, unclear and pending pause it.
    private(set) var offTaskStreak: TimeInterval = 0
    // The last screen judged off in this streak, which nudges name and "It's for this task" allows.
    private(set) var distractingScreen: Foreground?
    // What the shield shows, while it's up.
    private(set) var shield: ShieldContent?
    // What the block screen shows, while it's up.
    private(set) var block: BlockContent?
    // Time you were given on a blocked site for the current task, while it lasts (the floating button
    // counts it down).
    private(set) var activeAccess: FocusLogEntry?

    // What you're off task on ("youtube.com", "Instagram"), for nudge messages.
    var distraction: String? { distractingScreen?.label }
    var isShieldUp: Bool { shield != nil }

    // Off task since your last answer ("Back to it", a break ending), which is what the off-task
    // pop-ups count, so they ask again only after another full period (OffTaskQuiet).
    var offTaskSinceAnswer: TimeInterval { quiet.offTask(sinceAnswer: offTaskStreak) }

    // On a break you took from a pop-up or the shield: nothing off-task or over-time asks, and the
    // task's clock stops (NudgeEngine).
    func isOnBreak(now: Date? = nil) -> Bool { quiet.isOnBreak(now: now ?? clock()) }

    // You came back on task after time off it, on this task (NudgeEngine re-arms drift and derail).
    @ObservationIgnored var onBackOnTask: ((UUID) -> Void)?
    // A break just ran out (NudgeEngine says so).
    @ObservationIgnored var onBreakOver: (() -> Void)?

    struct Timing {
        var sample: TimeInterval = 1.5    // how often the screen is read, besides app switches
        var settle: TimeInterval = 3      // a screen must stay the same this long before it's judged
        var maxStep: TimeInterval = 10    // the most one step counts, so sleep or a stall never does
    }

    static let cacheSize = 500

    @ObservationIgnored private let store: AppStore
    @ObservationIgnored private let reader: any ActivityReading
    @ObservationIgnored private let presence: any PresenceSensing
    @ObservationIgnored private let makeJudge: () -> (any RelevanceJudge)?
    @ObservationIgnored private let presenter: (any ShieldPresenting)?
    @ObservationIgnored private let blocker: (any BlockPresenting)?
    @ObservationIgnored private let similarityJudge: (any TaskSimilarityJudging)?
    @ObservationIgnored private var similarityAsked: Set<String> = []   // in flight, so asked once
    @ObservationIgnored private let ownBundleID: String?
    @ObservationIgnored private let timing: Timing
    @ObservationIgnored private let clock: () -> Date

    @ObservationIgnored private var cache = LRUCache<FocusCacheKey, FocusVerdict>(capacity: FocusMonitor.cacheSize)
    @ObservationIgnored private var inFlight: [FocusCacheKey: Task<Void, Never>] = [:]
    @ObservationIgnored private var hadJudge = false
    @ObservationIgnored private var candidate: Foreground?         // the screen as last read
    @ObservationIgnored private var candidateSince: Date?          // unchanged since then
    @ObservationIgnored private var judged: Judged?                // what `verdict` is the verdict on
    @ObservationIgnored private var taskID: UUID?                  // the task the streak is for
    @ObservationIgnored private var lastStep: Date?
    @ObservationIgnored private var counting = false               // present, with something besides psst in front
    @ObservationIgnored private var quiet = OffTaskQuiet()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var settleCheck: Task<Void, Never>?
    @ObservationIgnored private var isRunning = false

    // Everything a verdict depends on. While none of it changes, the verdict stands.
    private struct Judged: Equatable {
        var question: FocusQuestion
        var settings: UserSettings
        var canAskJudge: Bool
    }

    // `judge` is asked for a judge at each judgement, so Jev comes and goes with its key and the
    // "Use Jev" setting without a relaunch.
    init(store: AppStore, reader: any ActivityReading, presence: any PresenceSensing,
         judge: @escaping () -> (any RelevanceJudge)?, shield: (any ShieldPresenting)? = nil,
         blocker: (any BlockPresenting)? = nil, similarity: (any TaskSimilarityJudging)? = nil,
         ownBundleID: String? = Bundle.main.bundleIdentifier, timing: Timing = Timing(),
         clock: @escaping () -> Date = { .now }) {
        self.store = store
        self.reader = reader
        self.presence = presence
        self.makeJudge = judge
        self.presenter = shield
        self.blocker = blocker
        self.similarityJudge = similarity
        self.ownBundleID = ownBundleID
        self.timing = timing
        self.clock = clock
    }

    // Looks at the screen on every app switch and every few seconds from now on.
    func start() {
        guard !isRunning else { return }
        isRunning = true
        reader.start { [weak self] in self?.sampleSoon() }
        timer = Timer.scheduledTimer(withTimeInterval: timing.sample, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        timer?.tolerance = timing.sample / 6
        sample()
    }

    // MARK: - Looking

    // One look at the screen: count the time since the last one, read what's in front, and judge it
    // once it has settled.
    func sample(now: Date? = nil) {
        let now = now ?? clock()
        step(to: now)
        defer { updateShield(now: now) }
        if quiet.endBreak(ifOverAt: now, streak: offTaskStreak) { onBreakOver?() }

        let state = store.state
        guard let task = state.currentTask else { return stopWatching() }
        if task.id != taskID { begin(task.id) }

        guard presence.isPresent(idleLimit: state.settings.idle), let snapshot = reader.read() else {
            counting = false   // away: nothing is read, judged or counted
            return
        }
        let foreground = Foreground(snapshot)
        guard !FocusEvaluator.isOwn(foreground, ownBundleID: ownBundleID) else {
            counting = false   // psst itself: the verdict stands and the streak waits
            return
        }
        counting = true
        updateAccess(for: task, now: now)
        updateBlock(on: foreground, task: task, now: now)   // at once: blocking never waits to settle

        if foreground != candidate {   // a new screen: nothing counts until it settles
            candidate = foreground
            candidateSince = now
            judged = nil
            set(nil, now: now)
            scheduleSettleCheck()
            return
        }
        guard let since = candidateSince, now.timeIntervalSince(since) >= timing.settle else { return }
        evaluate(foreground, for: task, settings: state.settings, now: now)
    }

    // The rules first; what they can't decide goes to the judge, unless it's in the cache.
    private func evaluate(_ foreground: Foreground, for task: Commitment, settings: UserSettings, now: Date) {
        let judge = makeJudge()
        if hadJudge, judge == nil { cache.removeAll() }   // Jev went away: its verdicts go with it
        hadJudge = judge != nil

        let question = FocusQuestion(task: FocusTask(task), policy: .effective(for: task, settings: settings),
                                     foreground: foreground)
        let context = Judged(question: question, settings: settings, canAskJudge: judge != nil)
        guard context != judged else { return }
        judged = context

        // Time given on this site: it's part of the task while it lasts. A page that isn't what it was
        // given for is the block's to catch (BlockRules), not the streak's.
        if store.state.liveAccess(on: foreground, for: task.id, now: now) != nil {
            judged = nil   // looked at again next time, in case the time ran out
            return set(.on, now: now)
        }

        let evaluation = FocusEvaluator.evaluate(question, settings: settings, ownBundleID: ownBundleID,
                                                 cached: { cache.value(for: $0) }, canAskJudge: judge != nil)
        switch evaluation {
        case .ignore:
            break
        case .decided(let verdict, let rule):
            Log.focus.debug("\(verdict.rawValue, privacy: .public) by \(String(describing: rule), privacy: .private)")
            set(verdict, now: now)
        case .pending:
            set(nil, now: now)
            if let judge { ask(judge, question) }
        }
    }

    // At most one request per screen and task at a time: asking again while it's out only waits for it.
    private func ask(_ judge: any RelevanceJudge, _ question: FocusQuestion) {
        let key = FocusCacheKey(question)
        guard inFlight[key] == nil else { return }
        inFlight[key] = Task { [weak self] in
            let judgement = await judge.judge(question)
            self?.receive(judgement, for: question)
        }
    }

    private func receive(_ judgement: FocusJudgement?, for question: FocusQuestion) {
        let key = FocusCacheKey(question)
        inFlight[key] = nil
        guard hadJudge else { return }   // Jev was turned off meanwhile
        let verdict = FocusEvaluator.verdict(for: judgement, mode: question.policy.mode)
        // A failure isn't remembered, so the screen is asked about again the next time it comes up.
        if judgement != nil { cache.insert(verdict, for: key) }
        if isRunning, block == nil, activeAccess != nil { sampleSoon() }   // it may be about an opened site's page
        guard let judged, FocusCacheKey(judged.question) == key, self.verdict == nil else { return }   // you moved on
        set(verdict, now: clock())
    }

    // MARK: - The streak

    private func set(_ new: FocusVerdict?, now: Date) {
        step(to: now)
        if verdict != new { verdict = new }
        switch new {
        case .on:
            endStreak(backOnTask: true)
        case .off:
            if let screen = judged?.question.foreground, distractingScreen != screen { distractingScreen = screen }
        case .unclear, nil:
            break
        }
        updateShield(now: now)
    }

    // The time since the last step counts as off task if that's what it was: you were present, not in
    // psst, and the screen was judged off.
    private func step(to now: Date) {
        defer { lastStep = now }
        guard let last = lastStep, counting, verdict == .off else { return }
        offTaskStreak += min(max(now.timeIntervalSince(last), 0), timing.maxStep)
    }

    private func endStreak(backOnTask: Bool) {
        let wasOff = offTaskStreak > 0
        if wasOff { offTaskStreak = 0 }
        if distractingScreen != nil { distractingScreen = nil }
        quiet.streakEnded()
        if backOnTask, wasOff, let taskID { onBackOnTask?(taskID) }
    }

    // A new current task: a fresh streak, and the screen judged again for it.
    private func begin(_ id: UUID) {
        taskID = id
        judged = nil
        if verdict != nil { verdict = nil }
        endStreak(backOnTask: false)
    }

    // No current task: nothing to watch.
    private func stopWatching() {
        guard taskID != nil || candidate != nil else { return }
        taskID = nil
        candidate = nil
        candidateSince = nil
        judged = nil
        counting = false
        if verdict != nil { verdict = nil }
        if activeAccess != nil { activeAccess = nil }
        setBlock(nil)
        endStreak(backOnTask: false)
    }

    // MARK: - Answers

    // Your answer about being off task, on the shield or a pop-up. The answers about the task itself
    // (done, more time, move it) are NudgeEngine's.
    func respond(_ choice: NudgeChoice, now: Date? = nil) {
        let now = now ?? clock()
        step(to: now)
        switch choice {
        case .backToIt: quiet.backToIt(streak: offTaskStreak)
        case .takeBreak(let minutes): takeBreak(minutes: minutes, now: now)
        case .allowScreen: markRelated(now: now)
        case .switchTo(let id): store.start(id, now: now)
        case .blockForSimilar: blockForSimilarTasks(now: now)
        case .done, .moreTime, .later, .tomorrow, .snooze, .dismiss: break
        }
        updateShield(now: now)
    }

    // "It's for this task": the screen you're off task on is part of the task from now on. It joins
    // the task's allow list, and is remembered as on task under the task's new policy.
    private func markRelated(now: Date) {
        guard let screen = distractingScreen, let entry = screen.siteEntry, let taskID else { return }
        store.allowForFocus(taskID, entry, now: now)
        guard let task = store.state.commitments[taskID] else { return }
        let question = FocusQuestion(task: FocusTask(task), policy: .effective(for: task, settings: store.state.settings),
                                     foreground: screen)
        cache.insert(.on, for: FocusCacheKey(question))
        Log.focus.info("Allowed \(entry, privacy: .private) for the current task")
        if candidate == screen {
            judged = nil   // judged again at the next look, by the allow list now
            set(.on, now: now)
        } else {
            endStreak(backOnTask: true)
        }
    }

    private func updateShield(now: Date) {
        let content = shieldContent(now: now)
        guard content != shield else { return }
        shield = content
        if let content {
            presenter?.show(content) { [weak self] choice in self?.respond(choice) }
        } else {
            presenter?.hide()
        }
    }

    // What the shield should show now, or nil if it isn't due.
    private func shieldContent(now: Date) -> ShieldContent? {
        let state = store.state
        guard block == nil, let task = state.currentTask, task.id == taskID else { return nil }   // the block says it
        let policy = FocusPolicy.effective(for: task, settings: state.settings)
        guard ShieldRules.isDue(strict: policy.mode == .strict, streak: offTaskStreak, quiet: quiet,
                                grace: state.settings.strictGrace, now: now) else { return nil }
        let others = state.sessionTasks.filter { $0.id != task.id && !$0.isFinished }.prefix(NudgeRow.maxTasks)
        return ShieldContent(taskTitle: task.title, scope: policy.scope, distraction: distraction,
                             allowEntry: distractingScreen?.siteEntry,
                             otherTasks: others.map { NudgeAnswer(choice: .switchTo($0.id), label: $0.title) })
    }

    // MARK: - Blocking

    // A break, from a pop-up, the shield or the block screen: logged, so asking for another one is
    // judged by how many you've had. Nothing is blocked or shielded while it lasts.
    func takeBreak(minutes: Int, said: String? = nil, now: Date? = nil) {
        let now = now ?? clock()
        quiet.takeBreak(minutes: minutes, now: now)
        store.logFocus(FocusLogEntry(kind: .rest, at: now, taskID: taskID, minutes: minutes, said: said))
        setBlock(nil)
        updateShield(now: now)
    }

    // Look again now, after something changed what's allowed (time given, a tab closed).
    func refresh() {
        sample()
    }

    private func updateAccess(for task: Commitment, now: Date) {
        let access = store.state.liveAccess(for: task.id, now: now)
        if access != activeAccess { activeAccess = access }
    }

    // "Block this site for tasks like this": blocked now, and during tasks like this one.
    private func blockForSimilarTasks(now: Date) {
        guard let screen = distractingScreen ?? candidate, let site = screen.siteEntry,
              let task = store.state.currentTask, task.id == taskID else { return }
        store.blockForSimilarTasks(site, during: task, now: now)
        Log.focus.info("Blocked \(site, privacy: .private) for tasks like this one")
        if let candidate { updateBlock(on: candidate, task: task, now: now) }
    }

    // A site you blocked for tasks like another: is this one of them? Asked once, then kept.
    private func askSimilarity(of task: Commitment, to block: SimilarTaskBlock) {
        let key = AppState.similarityKey(block, task.id)
        guard let similarityJudge, !similarityAsked.contains(key) else { return }
        similarityAsked.insert(key)
        Task { [weak self] in
            let similar = try? await similarityJudge.isSimilar(task, to: block)
            guard let self else { return }
            similarityAsked.remove(key)
            guard let similar else { return }   // asked again the next time the site comes up
            store.recordSimilarity(similar, of: task.id, to: block)
            refresh()
        }
    }

    private func updateBlock(on screen: Foreground, task: Commitment, now: Date) {
        let state = store.state
        let onBreak = quiet.isOnBreak(now: now)
        if !onBreak, let block = state.similarBlock(for: screen), state.isSimilar(task.id, to: block) == nil {
            askSimilarity(of: task, to: block)
        }
        var purposeVerdict: FocusVerdict?
        if !onBreak, !screen.isShortVideo, !BlockRules.isGenericPage(screen),
           let purpose = state.liveAccess(on: screen, for: task.id, now: now)?.purpose {
            purposeVerdict = verdict(for: BlockRules.purposeQuestion(for: screen, task: task, purpose: purpose))
        }
        let reason = BlockRules.reason(for: screen, task: task, state: state, onBreak: onBreak, now: now,
                                       purposeVerdict: purposeVerdict)
        setBlock(reason.map { BlockContent(task: task, screen: screen, reason: $0) })
    }

    // Is this page what the site was opened for? From the cache, or asked (and looked at again when
    // the answer comes). Unknown until then, and with no judge: let through.
    private func verdict(for question: FocusQuestion) -> FocusVerdict? {
        if let known = cache.value(for: FocusCacheKey(question)) { return known }
        if let judge = makeJudge() { ask(judge, question) }
        return nil
    }

    private func setBlock(_ content: BlockContent?) {
        guard content != block else { return }
        if let content {
            Log.focus.info("Blocked \(content.site, privacy: .private)")
        }
        block = content
        if let content { blocker?.show(content) } else { blocker?.hide() }
        updateShield(now: clock())
    }

    // MARK: - Timing

    // Right after an app switch its window may not be ready to read, so look a moment later.
    private func sampleSoon() {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            self?.sample()
        }
    }

    // A new screen is judged as soon as it has settled, not at the next regular look.
    private func scheduleSettleCheck() {
        guard isRunning else { return }
        settleCheck?.cancel()
        let delay = timing.settle + 0.05
        settleCheck = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(delay))) != nil else { return }
            self?.sample()
        }
    }

    // MARK: - For tests

    // Waits for the judgements already asked for.
    func waitForJudgements() async {
        for request in Array(inFlight.values) { await request.value }
    }

    // What the cache holds for this question, without counting as a use.
    func cachedVerdict(for question: FocusQuestion) -> FocusVerdict? {
        cache.peek(FocusCacheKey(question))
    }
}

// What the shield says (DESIGN §7.3).
struct ShieldContent: Equatable {
    var taskTitle: String
    var scope: String?
    var distraction: String?    // "youtube.com"
    var allowEntry: String?     // what "It's for this task" allows; nil when no screen was judged off
    var otherTasks: [NudgeAnswer] = []   // "I'm on another task", under More…

    var prompt: NudgePrompt { ShieldRules.prompt(allowEntry: allowEntry, otherTasks: otherTasks) }
}

// What the block screen says (DESIGN §7.6).
struct BlockContent: Equatable {
    var taskID: UUID
    var taskTitle: String
    var site: String            // the blocked site or app, as an allow entry: what time is given on
    var app: String
    var bundleID: String?
    var pageTitle: String?
    var isWebPage: Bool         // in a browser: its tab is closed; otherwise the app is hidden
    var reason: BlockReason

    init(task: Commitment, screen: Foreground, reason: BlockReason) {
        taskID = task.id
        taskTitle = task.title
        // The site; in a browser whose address couldn't be read, what matched ("instagram"), never the browser.
        site = screen.siteEntry ?? {
            switch reason {
            case .listed(let entry), .similar(let entry): entry
            case .shorts: "youtube.com"
            case .offPurpose: screen.title ?? screen.app.lowercased()
            }
        }()
        app = screen.app
        bundleID = screen.bundleID
        pageTitle = screen.title
        isWebPage = screen.isBrowser || screen.host != nil
        self.reason = reason
    }
}

// The block screen. The app uses BlockScreen; tests record what would show.
protocol BlockPresenting: AnyObject {
    // Shows it, or updates the one that's up.
    func show(_ content: BlockContent)
    func hide()
}

// The full-screen shield. The app uses FocusShield; tests record what would show.
protocol ShieldPresenting: AnyObject {
    // Shows the shield, or updates the one that's up.
    func show(_ content: ShieldContent, onChoice: @escaping (NudgeChoice) -> Void)
    func hide()
}
