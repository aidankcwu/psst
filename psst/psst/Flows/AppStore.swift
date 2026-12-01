//
//  AppStore.swift
//  psst
//

import Foundation
import Observation
import os

// Owns AppState and is the only place it changes. Each change is a pure transform
// (AppState+Changes); this class adds observation and debounced saving.
@Observable
final class AppStore {
    private(set) var state: AppState

    @ObservationIgnored private let persistence: Persistence
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var hasUnsavedChanges = false
    @ObservationIgnored private var planUndo: PlanUndo?

    // The last planner edit that applied without a preview, so it can be undone.
    private struct PlanUndo {
        var before: AppState   // the live state just before it applied
        var after: AppState    // and just after
    }

    // Ticks, keystrokes and nudges all change state; one write per burst is enough.
    static let saveDelay = Duration.milliseconds(500)

    init(persistence: Persistence) {
        self.persistence = persistence
        state = persistence.load()
    }

    // MARK: - Direct edits (the popover, no AI; DESIGN §6.1)

    @discardableResult
    func addTask(titled title: String, now: Date = .now) -> UUID? {
        var id: UUID?
        update { id = $0.addTask(titled: title, now: now) }
        return id
    }

    func addToSession(_ id: UUID, now: Date = .now) {
        update { $0.addToSession(id, now: now) }
    }

    func start(_ id: UUID, now: Date = .now) {
        update { $0.start(id, now: now) }
    }

    func complete(_ id: UUID, now: Date = .now) {
        update { $0.complete(id, now: now) }
    }

    func delete(_ id: UUID, now: Date = .now) {
        update { $0.delete(id, now: now) }
    }

    func moveToTop(_ id: UUID) {
        update { $0.moveToTop(id) }
    }

    func moveUpNext(_ id: UUID, to position: Int) {
        update { $0.moveUpNext(id, to: position) }
    }

    func deferToTomorrow(_ id: UUID, now: Date = .now, calendar: Calendar = .current) {
        update { $0.deferToTomorrow(id, now: now, calendar: calendar) }
    }

    func moveToLater(_ id: UUID, now: Date = .now) {
        update { $0.moveToLater(id, now: now) }
    }

    func rename(_ id: UUID, to title: String, now: Date = .now) {
        update { $0.rename(id, to: title, now: now) }
    }

    func setDetails(_ id: UUID, _ details: String?, now: Date = .now) {
        update { $0.setDetails(id, details, now: now) }
    }

    func setEstimate(_ id: UUID, _ estimate: TimeInterval?, now: Date = .now) {
        update { $0.setEstimate(id, estimate, now: now) }
    }

    func setDeadline(_ id: UUID, _ deadline: Date?, now: Date = .now) {
        update { $0.setDeadline(id, deadline, now: now) }
    }

    func setFocus(_ id: UUID, _ focus: FocusPolicy?, now: Date = .now) {
        update { $0.setFocus(id, focus, now: now) }
    }

    // "It's for this task" on the shield, or an entry added in the task's details.
    func allowForFocus(_ id: UUID, _ entry: String, now: Date = .now) {
        update { $0.allowForFocus(id, entry, now: now) }
    }

    func removeFromFocus(_ id: UUID, _ entry: String, list: FocusPolicy.List, now: Date = .now) {
        update { $0.removeFromFocus(id, entry, list: list, now: now) }
    }

    @discardableResult
    func addStep(to id: UUID, titled title: String, now: Date = .now) -> UUID? {
        var step: UUID?
        update { step = $0.addStep(to: id, titled: title, now: now) }
        return step
    }

    func renameStep(_ step: UUID, of id: UUID, to title: String, now: Date = .now) {
        update { $0.renameStep(step, of: id, to: title, now: now) }
    }

    func toggleStep(_ step: UUID, of id: UUID, now: Date = .now) {
        update { $0.toggleStep(step, of: id, now: now) }
    }

    func removeStep(_ step: UUID, of id: UUID, now: Date = .now) {
        update { $0.removeStep(step, of: id, now: now) }
    }

    func updateSettings(_ change: (inout UserSettings) -> Void) {
        update { change(&$0.settings) }
    }

    // MARK: - Planner edits

    // Applies a plan built from `snapshot` (a preview, or a small edit). The app kept running since
    // the snapshot, so it's rebased onto the live state first: nothing worked or finished meanwhile
    // is lost (DESIGN §6.2). `undoable` keeps the state from before it for `undoLastPlanEdit`;
    // otherwise any older undo is gone, since undo only ever means the last edit.
    func commit(proposed: AppState, basedOn snapshot: AppState, undoable: Bool = false, now: Date = .now) {
        let before = state
        update { $0 = proposed.rebased(onto: $0, from: snapshot, now: now) }
        planUndo = undoable ? PlanUndo(before: before, after: state) : nil
    }

    var canUndoPlanEdit: Bool { planUndo != nil }

    // Back to the plan before the last undoable edit, keeping what happened since (the same rebase).
    func undoLastPlanEdit(now: Date = .now) {
        guard let undo = planUndo else { return }
        planUndo = nil
        update { $0 = undo.before.rebased(onto: $0, from: undo.after, now: now) }
    }

    // The undo toast went away.
    func discardPlanUndo() {
        planUndo = nil
    }

    // MARK: - Nudge responses

    // Called every tick while you're present.
    func addActiveTime(_ seconds: TimeInterval) {
        update { $0.addActiveTime(seconds) }
    }

    // Time given on a blocked site, a break, an ask turned down (FocusLog.swift).
    func logFocus(_ entry: FocusLogEntry) {
        update { $0.logFocus(entry) }
    }

    // "Block this site for tasks like this" (FocusLog.swift).
    func blockForSimilarTasks(_ site: String, during task: Commitment, now: Date = .now) {
        update { $0.blockForSimilarTasks(site, during: task, now: now) }
    }

    func recordSimilarity(_ similar: Bool, of taskID: UUID, to block: SimilarTaskBlock) {
        update { $0.recordSimilarity(similar, of: taskID, to: block) }
    }

    func removeSimilarBlock(_ id: UUID) {
        update { $0.removeSimilarBlock(id) }
    }

    func recordFired(_ nudge: Nudge, now: Date = .now) {
        update { $0.recordFired(nudge, now: now) }
    }

    // "+15 min": more time, and the task's time-based nudges can fire again.
    func extend(_ id: UUID, by seconds: TimeInterval) {
        update { $0.extend(id, by: seconds) }
    }

    func snooze(_ id: UUID, by seconds: TimeInterval, now: Date = .now) {
        update { $0.snooze(id, by: seconds, now: now) }
    }

    func rearm(_ id: UUID, _ kinds: [Nudge.Kind]) {
        update { $0.rearm(id, kinds) }
    }

    // MARK: - Saving

    // Writes now if anything changed since the last save. Called on quit.
    func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        guard hasUnsavedChanges else { return }
        do {
            try persistence.save(state)
            hasUnsavedChanges = false
        } catch {
            Log.store.error("Save failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func update(_ change: (inout AppState) -> Void) {
        var next = state
        change(&next)
        guard next != state else { return }
        #if DEBUG
        let problems = next.invariantViolations
        if !problems.isEmpty {
            Log.store.fault("Invariant broken: \(problems.joined(separator: "; "), privacy: .public)")
        }
        #endif
        state = next
        hasUnsavedChanges = true
        scheduleSave()
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }
}
