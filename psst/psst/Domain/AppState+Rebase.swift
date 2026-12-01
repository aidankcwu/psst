//
//  AppState+Rebase.swift
//  psst
//

import Foundation

// A three-way merge for plans that sat still while the app kept running (DESIGN §6.2).
//
// `self` was derived from `base`: a previewed proposal, or (for undo) the state before an edit.
// Meanwhile `base` lived on as `live`: the tick added worked time, a nudge marked something done,
// you edited a task in the popover. Rebasing replays what happened live onto `self`:
//
// - Runtime fields (worked time, started, completed): live wins whenever it changed.
// - Finished live: the task stays finished, applied with `finish` so the order and auto-start stay right.
// - Plan fields (title, details, steps, estimate, deadline, follow-up, focus, placement):
//   `self` wins where it changed them; where it didn't, they take live's value.
// - Tasks created live are kept. Tasks `self` doesn't have (removed, or added by an undone edit) stay out.
// - Fired nudges: `self`'s, plus those fired live, minus those re-armed live.
// - Settings, and the session's end: per field, the same rule as plan fields.
nonisolated extension AppState {
    func rebased(onto live: AppState, from base: AppState, now: Date) -> AppState {
        var merged = self

        var demotedActive = false
        for var task in live.commitments.values.sorted(by: Commitment.creationOrder)
        where base.commitments[task.id] == nil && commitments[task.id] == nil {
            if task.status == .active {   // the merged plan decides what's active
                task.status = .open
                demotedActive = true
            }
            merged.add(task, now: now)
        }

        for (id, liveTask) in live.commitments {
            guard let baseTask = base.commitments[id], let mine = commitments[id] else { continue }
            merged.merge(id, mine: mine, base: baseTask, live: liveTask, now: now)
        }

        merged.firedNudges = firedNudges
            .subtracting(base.firedNudges.subtracting(live.firedNudges))
            .union(live.firedNudges.subtracting(base.firedNudges))
        merged.settings = settings.merged(base: base.settings, live: live.settings)
        merged.focusLog = live.focusLog   // never planned: what happened meanwhile is what happened
        merged.similarBlocks = live.similarBlocks
        merged.similarity = live.similarity

        if let session = merged.session, session.id == base.session?.id, session.id == live.session?.id,
           session.endsAt == base.session?.endsAt {
            merged.session?.endsAt = live.session?.endsAt
        }
        if demotedActive { merged.autoStart(now: now) }
        return merged
    }

    private mutating func merge(_ id: UUID, mine: Commitment, base: Commitment, live: Commitment, now: Date) {
        if live.isFinished, !base.isFinished, commitments[id]?.status != live.status {
            finish(id, as: live.status, now: now)
        }

        func adoptUnlessChanged<Value: Equatable>(_ field: WritableKeyPath<Commitment, Value>) {
            if mine[keyPath: field] == base[keyPath: field], live[keyPath: field] != base[keyPath: field] {
                commitments[id]?[keyPath: field] = live[keyPath: field]
            }
        }
        adoptUnlessChanged(\.title)
        adoptUnlessChanged(\.details)
        adoptUnlessChanged(\.steps)
        adoptUnlessChanged(\.estimate)
        adoptUnlessChanged(\.deadline)
        adoptUnlessChanged(\.followUp)
        adoptUnlessChanged(\.focus)
        if mine.placement == base.placement, live.placement != base.placement {
            place(id, live.placement, now: now)
        }

        func keepLive<Value: Equatable>(_ field: WritableKeyPath<Commitment, Value>) {
            if live[keyPath: field] != base[keyPath: field] {
                commitments[id]?[keyPath: field] = live[keyPath: field]
            }
        }
        keepLive(\.activeTime)
        keepLive(\.startedAt)
        keepLive(\.completedAt)

        if let merged = commitments[id] { commitments[id]?.updatedAt = max(merged.updatedAt, live.updatedAt) }
    }
}

nonisolated extension UserSettings {
    // Per field: ours where we changed it, live's otherwise. List every setting here.
    func merged(base: UserSettings, live: UserSettings) -> UserSettings {
        var merged = self
        func adoptUnlessChanged<Value: Equatable>(_ field: WritableKeyPath<UserSettings, Value>) {
            if self[keyPath: field] == base[keyPath: field] { merged[keyPath: field] = live[keyPath: field] }
        }
        adoptUnlessChanged(\.speakReminders)
        adoptUnlessChanged(\.graceMinutes)
        adoptUnlessChanged(\.gapMinutes)
        adoptUnlessChanged(\.idleMinutes)
        adoptUnlessChanged(\.driftMinutes)
        adoptUnlessChanged(\.strictGraceSeconds)
        adoptUnlessChanged(\.offTaskKeywords)
        adoptUnlessChanged(\.fineKeywords)
        adoptUnlessChanged(\.defaultFocusMode)
        adoptUnlessChanged(\.useJev)
        adoptUnlessChanged(\.dayStartHour)
        return merged
    }
}
