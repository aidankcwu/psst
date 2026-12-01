//
//  Session.swift
//  psst
//

import Foundation

// One work block: the ordered plan you're working through right now.
nonisolated struct Session: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var startedAt: Date
    var endsAt: Date?          // the boundary ("before 1am"); nil = open-ended
    var taskIDs: [UUID] = []   // ORDER = priority. Only open and active tasks.
    var endedAt: Date?         // set when its last task is finished
}

nonisolated extension Session {
    // An over session takes no new tasks; the next one added starts a fresh session.
    func isOver(now: Date) -> Bool {
        endedAt != nil || endsAt.map { $0 <= now } ?? false
    }
}
