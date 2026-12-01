//
//  Nudge.swift
//  psst
//

import Foundation

// Something psst tells you about the plan (DESIGN §6.3): a fact and a question, worded so that "yes"
// is the answer psst expects. "6 min on YouTube" / "Still on COMP 215 HW5?" What you can answer is
// its prompt (NudgeRules.prompt).
nonisolated struct Nudge: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        case reminder, checkIn, overdue, drift, derail, deadlineSoon, deadlinePassed, budget
    }

    let kind: Kind
    let subjectID: UUID      // the task, or the session for budget nudges
    let fact: String?        // what's happening, in gray
    let question: String     // what psst asks, in bold

    init(kind: Kind, subjectID: UUID, fact: String? = nil, question: String) {
        self.kind = kind
        self.subjectID = subjectID
        self.fact = fact
        self.question = question
    }

    // Both lines as one, for a notification or for speaking.
    var message: String {
        [fact, question].compactMap { $0 }.joined(separator: ". ")
    }

    // One nudge per kind per task. Once fired, this id is remembered so it never repeats.
    var id: String { Self.id(kind, subjectID) }

    static func id(_ kind: Kind, _ subjectID: UUID) -> String {
        "\(kind.rawValue):\(subjectID.uuidString)"
    }

    // What firing this marks as fired: itself, and the weaker nudges it makes pointless.
    var firedIDs: [String] {
        [id] + kind.supersedes.map { Self.id($0, subjectID) }
    }
}

nonisolated extension Nudge.Kind {
    // When several are due on the same tick, the highest wins.
    var priority: Int {
        switch self {
        case .derail: 7
        case .overdue: 6
        case .deadlinePassed: 5
        case .budget: 4
        case .drift: 3
        case .reminder: 2
        case .deadlineSoon: 1
        case .checkIn: 0
        }
    }

    // Soft nudges are notifications; strong ones are the floating panel that stays until answered.
    var usesPanel: Bool {
        switch self {
        case .reminder, .checkIn, .deadlineSoon: false
        default: true
        }
    }

    // Firing this makes these weaker nudges for the same task pointless.
    var supersedes: [Nudge.Kind] {
        switch self {
        case .derail: [.overdue, .checkIn, .drift]
        case .overdue: [.checkIn]
        case .deadlinePassed: [.deadlineSoon]
        default: []
        }
    }

    // About what you're doing right now: they go when the task stops being the current one, and a
    // break holds them.
    var isAboutTheCurrentTask: Bool {
        switch self {
        case .checkIn, .overdue, .drift, .derail: true
        default: false
        }
    }
}
