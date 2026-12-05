//
//  NudgeEngine.swift
//  psst
//

import AppKit
import Observation
import os

// Runs the tick loop: tracks time, asks NudgeRules what's due, and fires at most one nudge.
// How long you've been off task, and on what, comes from FocusMonitor.
@Observable
final class NudgeEngine {
    let store: AppStore
    let focus: FocusMonitor
    var panelNudge: Nudge?

    @ObservationIgnored private let presence: any PresenceSensing
    @ObservationIgnored private let notifier = Notifier()
    @ObservationIgnored private let panel = NudgePanel()
    @ObservationIgnored private let speaker = Speaker()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastTick: Date?
    @ObservationIgnored private var lastNudgeAt: Date?

    init(store: AppStore, focus: FocusMonitor, presence: any PresenceSensing) {
        self.store = store
        self.focus = focus
        self.presence = presence
        focus.onBackOnTask = { [weak self] id in self?.backOnTask(id) }
        focus.onBreakOver = { [weak self] in self?.breakOver() }
    }

    func start() {
        notifier.onChoice = { [weak self] choice, id in self?.respond(choice, to: id) }
        notifier.setUp()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        tick()
    }

    func tick(now: Date = .now) {
        // Time since the last tick, capped so sleep or a stalled timer never counts as work.
        let elapsed = lastTick.map { min(now.timeIntervalSince($0), 60) } ?? 0
        lastTick = now

        guard store.state.hasAnythingToWatch else { return }

        // Away: nothing accrues and nothing fires. Whatever is due simply fires when you're back.
        guard presence.isPresent(idleLimit: store.state.settings.idle) else { return }
        // A break stops the task's clock, so it never counts against the estimate.
        let onBreak = focus.isOnBreak(now: now)
        if elapsed > 0, !onBreak { store.addActiveTime(elapsed) }

        closePanelIfStale()
        // One panel at a time, and the shield and the block screen count as one.
        guard panelNudge == nil, !focus.isShieldUp, focus.block == nil else { return }

        if let next = NudgeRules.next(in: store.state, now: now, offTaskFor: focus.offTaskSinceAnswer,
                                      distraction: focus.distraction, lastNudgeAt: lastNudgeAt, onBreak: onBreak) {
            fire(next, now: now)
        }
    }

    private func fire(_ nudge: Nudge, now: Date) {
        Log.nudge.info("Firing \(nudge.kind.rawValue, privacy: .public)")
        store.recordFired(nudge, now: now)
        lastNudgeAt = now
        if store.state.settings.speakReminders { speaker.say(nudge.message) }

        if nudge.kind.usesPanel {
            panelNudge = nudge
            // "It's for this task" and "Block … for tasks like this" need a site to name.
            let site = focus.distractingScreen?.siteEntry != nil ? focus.distraction : nil
            let prompt = NudgeRules.prompt(for: nudge, in: store.state, distraction: site)
            panel.show(nudge, prompt: prompt) { [weak self] choice in self?.respond(choice, to: nudge.subjectID) }
        } else {
            notifier.post(nudge)
        }
    }

    // Your answer, from the panel or a notification button (DESIGN §6.3).
    func respond(_ choice: NudgeChoice, to id: UUID) {
        switch choice {
        case .backToIt:
            focus.respond(choice)   // asks again only after another full period off task
            store.rearm(id, [.drift, .derail])
        case .allowScreen, .takeBreak, .switchTo, .blockForSimilar:
            focus.respond(choice)
        case .done: store.complete(id)
        case .moreTime(let minutes): store.extend(id, by: TimeInterval(minutes) * 60)
        case .later: store.moveToLater(id)
        case .tomorrow: store.deferToTomorrow(id)
        case .snooze(let minutes): store.snooze(id, by: TimeInterval(minutes) * 60)
        case .dismiss: break
        }
        if panelNudge?.subjectID == id { closePanel() }
    }

    // Back on task: the off-task pop-up has nothing left to ask, and drift and derail can fire again
    // the next time you wander off.
    private func backOnTask(_ id: UUID) {
        store.rearm(id, [.drift, .derail])
        if let shown = panelNudge, shown.subjectID == id, [.drift, .derail].contains(shown.kind) { closePanel() }
    }

    private func breakOver() {
        guard let task = store.state.currentTask else { return }
        let message = "Break's over. Back to \(task.title)?"
        notifier.post(message, id: "breakOver")
        if store.state.settings.speakReminders { speaker.say(message) }
    }

    // You checked the task off in the popover, or moved on to another, while its panel was up.
    private func closePanelIfStale() {
        guard let shown = panelNudge else { return }
        let state = store.state
        let live = if shown.kind.isAboutTheCurrentTask {
            state.currentTask?.id == shown.subjectID
        } else {
            state.commitments[shown.subjectID].map { !$0.isFinished } ?? (state.session?.id == shown.subjectID)
        }
        if !live { closePanel() }
    }

    private func closePanel() {
        panelNudge = nil
        panel.close()
    }
}
