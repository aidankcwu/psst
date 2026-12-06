//
//  Timeline.swift
//  psst
//

import Foundation

// When each session task should start and finish, from the order and the estimates.
// Computed, never stored. psst never shows a time it can't know.
nonisolated struct Timeline: Equatable, Sendable {
    struct Slot: Equatable, Sendable {
        var start: Date?   // nil = a task before it has no estimate
        var due: Date?     // nil = no start, or no estimate of its own
    }

    var slots: [UUID: Slot] = [:]
    var end: Date?          // when the whole plan finishes; nil if any task in it has no estimate
    var earliestEnd: Date   // the soonest it can finish, counting unknown estimates as zero
}

nonisolated extension AppState {
    func timeline(now: Date) -> Timeline {
        var timeline = Timeline(earliestEnd: now)
        var cursor: Date? = now   // when the next task starts, while that's still knowable
        var earliest = now

        if let current = currentTask {
            // Remaining work counted from now, so time away pushes the finish later.
            let due = current.estimate.map { now.addingTimeInterval($0 - current.activeTime) }
            timeline.slots[current.id] = Timeline.Slot(start: current.startedAt, due: due)
            cursor = due.map { max(now, $0) }   // overdue: the next one starts now
            earliest = max(now, due ?? now)
        }
        for task in upNext {
            let due = cursor.flatMap { start in task.estimate.map { start.addingTimeInterval($0) } }
            timeline.slots[task.id] = Timeline.Slot(start: cursor, due: due)
            cursor = due
            earliest = earliest.addingTimeInterval(task.estimate ?? 0)
        }
        timeline.end = cursor
        timeline.earliestEnd = earliest
        return timeline
    }
}

nonisolated extension AppState {
    // The tasks after the current one that finish past `end` (by at least a minute) even at their
    // soonest, unknown estimates counting as zero. Plan order: the last ones are the ones that spill.
    func tasksPast(_ end: Date, now: Date) -> [Commitment] {
        var finish = now
        if let current = currentTask, let estimate = current.estimate {
            finish = max(now, now.addingTimeInterval(estimate - current.activeTime))
        }
        return upNext.filter { task in
            finish = finish.addingTimeInterval(task.estimate ?? 0)
            return finish.timeIntervalSince(end) >= 60
        }
    }
}
