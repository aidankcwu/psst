//
//  PlanPreviewModel.swift
//  psst
//

import Foundation
import Observation

// The plan an edit would produce, while you look it over (DESIGN §6.2). Your edits change only
// `proposed`, through the same transitions as everything else, and the diff that drives the
// badges is recomputed from the snapshot so it always describes what "Yes" would commit.
@Observable
final class PlanPreviewModel {
    let transcript: String
    let note: String?
    let warnings: [PlanWarning]
    let snapshot: AppState            // the plan the edit was applied to
    let calendar: Calendar
    private(set) var proposed: AppState
    private(set) var diff: PlanDiff

    init(transcript: String, note: String?, warnings: [PlanWarning] = [], snapshot: AppState,
         proposed: AppState, calendar: Calendar = .current) {
        self.transcript = transcript
        self.note = note
        self.warnings = warnings
        self.snapshot = snapshot
        self.calendar = calendar
        self.proposed = proposed
        diff = PlanDiff(before: snapshot, after: proposed)
    }

    // MARK: - What it shows

    // Existing tasks leaving the session or the plan: moved out, done or dropped.
    var movedOut: [Commitment] {
        let ids = diff.relocated.filter { $0.to != .session }.map(\.id) + diff.completed + diff.dropped
        return ids.compactMap { proposed.commitments[$0] }
    }

    // New tasks that don't go in the session: reminders, day items, Later.
    var addedElsewhere: [Commitment] {
        diff.added.compactMap { proposed.commitments[$0] }.filter { $0.placement != .session }
    }

    func badge(for id: UUID) -> Badge? {
        if diff.isAdded(id) { return .new }
        if diff.isMoved(id) || diff.relocation(of: id)?.to == .session { return .moved }
        if diff.changed[id] != nil { return .changed }
        return nil
    }

    enum Badge: String {
        case new = "NEW"
        case moved = "MOVED"
        case changed = "CHANGED"
    }

    func isChanged(_ field: PlanDiff.Field, of id: UUID) -> Bool {
        diff.changed[id]?.contains(field) == true
    }

    // MARK: - Edits (to the proposal only)

    func setTitle(_ id: UUID, _ title: String) {
        change { $0.edit(id, now: .now) { $0.title = title } }
    }

    func setDetails(_ id: UUID, _ details: String) {
        change { $0.edit(id, now: .now) { $0.details = details.isEmpty ? nil : details } }
    }

    func setEstimate(_ id: UUID, minutes: Int?) {
        let estimate = minutes.flatMap { $0 > 0 ? TimeInterval($0) * 60 : nil }
        change { $0.setEstimate(id, estimate, now: .now) }
    }

    func setStepTitle(_ id: UUID, step: UUID, _ title: String) {
        change { $0.edit(id, now: .now) { task in
            if let index = task.steps.firstIndex(where: { $0.id == step }) { task.steps[index].title = title }
        } }
    }

    func toggleStep(_ id: UUID, step: UUID) {
        change { $0.edit(id, now: .now) { task in
            if let index = task.steps.firstIndex(where: { $0.id == step }) { task.steps[index].isDone.toggle() }
        } }
    }

    @discardableResult
    func addStep(to id: UUID) -> UUID {
        let step = Step(id: UUID(), title: "")
        change { $0.edit(id, now: .now) { $0.steps.append(step) } }
        return step.id
    }

    func removeStep(_ id: UUID, step: UUID) {
        change { $0.edit(id, now: .now) { $0.steps.removeAll { $0.id == step } } }
    }

    // Only a task this edit proposed can be removed; existing tasks are yours.
    func remove(_ id: UUID) {
        guard diff.isAdded(id) else { return }
        change { $0.delete(id, now: .now) }
    }

    // What "Yes" commits: the proposal as you left it, tidied. Blank sub-items go; a task whose
    // name you cleared keeps the name it had, or, if it was new, isn't added.
    func committable(now: Date = .now) -> AppState {
        var state = proposed
        for (id, task) in proposed.commitments {
            if task.title.trimmedNonEmpty == nil {
                if let original = snapshot.commitments[id] {
                    state.edit(id, now: now) { $0.title = original.title }
                } else {
                    state.delete(id, now: now)
                    continue
                }
            }
            if task.steps.contains(where: { $0.title.trimmedNonEmpty == nil }) {
                state.edit(id, now: now) { $0.steps.removeAll { $0.title.trimmedNonEmpty == nil } }
            }
        }
        return state
    }

    private func change(_ body: (inout AppState) -> Void) {
        body(&proposed)
        diff = PlanDiff(before: snapshot, after: proposed)
    }
}
