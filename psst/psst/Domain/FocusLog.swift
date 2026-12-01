//
//  FocusLog.swift
//  psst
//

import Foundation

// What you've been let off with (DESIGN §7.6): time on a blocked site, breaks, and the asks that were
// turned down. It's what makes a grant real (the site stays open until it runs out) and what Claude
// reads when you ask again, so a third break in an hour isn't judged like the first. Kept for a week.
nonisolated struct FocusLogEntry: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case access    // a blocked site, opened for a while
        case rest      // a break: from a pop-up, the shield, or asked for
        case denied    // you asked, and the answer was no
    }

    var kind: Kind
    var at: Date
    var taskID: UUID?
    var site: String?       // the blocked site or app, as an allow entry ("youtube.com")
    var minutes: Int?
    var purpose: String?    // what an opened site is for; what's on it is judged against this
    var said: String?       // what you said when you asked

    init(kind: Kind, at: Date, taskID: UUID? = nil, site: String? = nil, minutes: Int? = nil,
         purpose: String? = nil, said: String? = nil) {
        self.kind = kind
        self.at = at
        self.taskID = taskID
        self.site = site
        self.minutes = minutes
        self.purpose = purpose
        self.said = said
    }

    var ends: Date? { minutes.map { at.addingTimeInterval(TimeInterval($0) * 60) } }
}

nonisolated extension AppState {
    static let focusLogDays = 7

    // Time on `site` for this task that hasn't run out: the latest grant, if it's still going.
    func liveAccess(to site: String, for taskID: UUID, now: Date) -> FocusLogEntry? {
        focusLog.last { $0.kind == .access && $0.site == site && $0.taskID == taskID }
            .flatMap { entry in entry.ends.map { now < $0 } == true ? entry : nil }
    }

    // Any live grant for this task: what the floating button counts down.
    func liveAccess(for taskID: UUID, now: Date) -> FocusLogEntry? {
        focusLog.last { $0.kind == .access && $0.taskID == taskID && ($0.ends.map { now < $0 } ?? false) }
    }

    // The log since `start`, oldest first: what Claude reads.
    func focusLog(since start: Date) -> [FocusLogEntry] {
        focusLog.filter { $0.at >= start }
    }

    mutating func logFocus(_ entry: FocusLogEntry) {
        let cutoff = entry.at.addingTimeInterval(-TimeInterval(Self.focusLogDays) * 86_400)
        focusLog.removeAll { $0.at < cutoff }
        focusLog.append(entry)
    }
}
