//
//  OffTaskQuiet.swift
//  psst
//

import Foundation

// The quiet after you answer being off task (DESIGN §6.3, §7.3), shared by the off-task pop-ups on a
// relaxed task and the shield on a strict one. Pure: FocusMonitor keeps one and tells it what happened.
//
// - "Back to it" (or ✕) waits for another full period off task, counted from your answer.
// - A break waits for the clock. When it ends, off-task time counts from then, so you get the same
//   full period before anything asks again.
// - Getting back on task starts the count over. A break carries on.
nonisolated struct OffTaskQuiet: Equatable, Sendable {
    private(set) var answeredAt: TimeInterval = 0   // the off-task streak when you last answered
    private(set) var breakEnds: Date?

    // Time off task since your last answer, out of the whole streak.
    func offTask(sinceAnswer streak: TimeInterval) -> TimeInterval {
        max(0, streak - answeredAt)
    }

    func isOnBreak(now: Date) -> Bool {
        breakEnds.map { now < $0 } ?? false
    }

    mutating func backToIt(streak: TimeInterval) {
        answeredAt = streak
    }

    mutating func takeBreak(minutes: Int, now: Date) {
        breakEnds = now.addingTimeInterval(TimeInterval(minutes) * 60)
    }

    // True once, when a break has just run out.
    mutating func endBreak(ifOverAt now: Date, streak: TimeInterval) -> Bool {
        guard let breakEnds, now >= breakEnds else { return false }
        self.breakEnds = nil
        answeredAt = streak
        return true
    }

    // Back on task, or a new task: the next time off task starts from scratch.
    mutating func streakEnded() {
        answeredAt = 0
    }
}
