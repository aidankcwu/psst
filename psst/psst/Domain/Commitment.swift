//
//  Commitment.swift
//  psst
//

import Foundation

// One thing you said you'd do.
nonisolated struct Commitment: Identifiable, Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        case open       // planned, not started
        case active     // the ONE thing you're doing right now (always a session task)
        case done
        case dropped    // you skipped it
        case archived   // decayed out of Later (restorable)
    }

    let id: UUID
    var title: String
    var details: String?           // short description, only shown on click
    var steps: [Step] = []         // sub-items, one level deep
    var status: Status = .open
    var placement: Placement       // where it lives; for finished tasks this is history only
    var estimate: TimeInterval?    // seconds; nil = no time-based check-ins (never guessed)
    var deadline: Date?            // REAL external deadline only, never a plan
    var followUp: FollowUp = .untilDone
    var focus: FocusPolicy?        // nil = global defaults

    // Time tracking
    var activeTime: TimeInterval = 0   // time worked, away time excluded
    var startedAt: Date?
    var completedAt: Date?

    let createdAt: Date
    var updatedAt: Date                // drives Later decay
}

nonisolated struct Step: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var title: String
    var isDone = false
}

// How hard the app follows up.
nonisolated enum FollowUp: String, Codable, Sendable {
    case none       // plain reminder: show once, then leave it
    case once       // one check-in
    case untilDone  // keep checking in until done or dropped
}

// Where a task lives.
nonisolated enum Placement: Equatable, Sendable {
    case session                // in the current session; the order lives in Session.taskIDs
    case scheduled(Schedule)
    case later                  // undated, never "overdue"
}

// When a scheduled task surfaces.
nonisolated enum Schedule: Equatable, Sendable {
    case at(Date)                           // "remind me at 9"
    case whenBack(from: Date, until: Date)  // "when I'm on my laptop tonight"
    case day(Date)                          // "tomorrow": start of that day, local; no time, never fires
}

nonisolated extension Commitment.Status {
    var isFinished: Bool {
        switch self {
        case .open, .active: false
        case .done, .dropped, .archived: true
        }
    }
}

nonisolated extension Commitment {
    var isFinished: Bool { status.isFinished }

    // A stable order for lists that have no other one: oldest first.
    static func creationOrder(_ a: Commitment, _ b: Commitment) -> Bool {
        (a.createdAt, a.id.uuidString) < (b.createdAt, b.id.uuidString)
    }
}

nonisolated extension Commitment {
    // One step of the estimate stepper: 5 min at a time up to an hour, then 15, to at most 12 hours.
    // Stepping down from the smallest clears it, since no estimate is ever assumed.
    static func steppedEstimate(_ estimate: TimeInterval?, up: Bool) -> TimeInterval? {
        let minutes = (estimate ?? 0) / 60
        let step: Double = (up ? minutes >= 60 : minutes > 60) ? 15 : 5
        let next = up ? ((minutes / step).rounded(.down) + 1) * step : ((minutes / step).rounded(.up) - 1) * step
        return next > 0 ? min(next, 12 * 60) * 60 : nil
    }
}

nonisolated extension Step {
    // Two titles for the same sub-item: equal ignoring case and surrounding whitespace.
    static func matches(_ a: String, _ b: String) -> Bool {
        let trim = CharacterSet.whitespacesAndNewlines
        return a.trimmingCharacters(in: trim).caseInsensitiveCompare(b.trimmingCharacters(in: trim)) == .orderedSame
    }
}

nonisolated extension Placement {
    var schedule: Schedule? {
        if case .scheduled(let schedule) = self { schedule } else { nil }
    }
}

nonisolated extension Schedule {
    // What to sort and group by.
    var date: Date {
        switch self {
        case .at(let date), .whenBack(let date, _), .day(let date): date
        }
    }

    // When a reminder fires. Day items never fire; they wait in Today.
    var reminderDate: Date? {
        switch self {
        case .at(let date), .whenBack(let date, _): date
        case .day: nil
        }
    }

    var windowEnd: Date? {
        if case .whenBack(_, let until) = self { until } else { nil }
    }
}

// MARK: - Coding

// Written as {"kind": "scheduled", "schedule": {"kind": "at", "date": …}} so data.json stays readable.
nonisolated extension Placement: Codable {
    private enum CodingKeys: String, CodingKey { case kind, schedule }
    private enum Kind: String, Codable { case session, scheduled, later }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .session: self = .session
        case .scheduled: self = .scheduled(try container.decode(Schedule.self, forKey: .schedule))
        case .later: self = .later
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .session:
            try container.encode(Kind.session, forKey: .kind)
        case .scheduled(let schedule):
            try container.encode(Kind.scheduled, forKey: .kind)
            try container.encode(schedule, forKey: .schedule)
        case .later:
            try container.encode(Kind.later, forKey: .kind)
        }
    }
}

nonisolated extension Schedule: Codable {
    private enum CodingKeys: String, CodingKey { case kind, date, from, until }
    private enum Kind: String, Codable { case at, whenBack, day }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .at: self = .at(try container.decode(Date.self, forKey: .date))
        case .whenBack: self = .whenBack(from: try container.decode(Date.self, forKey: .from),
                                         until: try container.decode(Date.self, forKey: .until))
        case .day: self = .day(try container.decode(Date.self, forKey: .date))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .at(let date):
            try container.encode(Kind.at, forKey: .kind)
            try container.encode(date, forKey: .date)
        case .whenBack(let from, let until):
            try container.encode(Kind.whenBack, forKey: .kind)
            try container.encode(from, forKey: .from)
            try container.encode(until, forKey: .until)
        case .day(let date):
            try container.encode(Kind.day, forKey: .kind)
            try container.encode(date, forKey: .date)
        }
    }
}
