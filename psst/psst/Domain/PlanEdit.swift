//
//  PlanEdit.swift
//  psst
//

import Foundation

// What the planner returns: changes to the plan, never the plan itself (DESIGN §5.1).
// `PlanReducer` turns it into a new AppState; all time math and every rule live there, in code.
//
// On the wire it's snake_case and every key is present (structured outputs require it), with
// null meaning "unchanged". Decoding is tolerant of missing keys anyway, so hand-written
// fixtures and a fallback model's answer read the same way.
nonisolated struct PlanEdit: Equatable, Sendable {
    var operations: [Operation] = []
    var sessionOrder: [String]?       // the full session order after this edit; nil = keep it, append new
    var sessionEnd: TimeSpec?         // the block's boundary ("before I sleep, in the next hour")
    var settings: [SettingChange] = []
    var note: String?                 // e.g. "This is roughly 1h45 of work for a 1h block."
}

nonisolated extension PlanEdit {
    struct Operation: Equatable, Sendable {
        enum Kind: String, Codable, Sendable { case add, update, complete, drop, start }
        enum Placement: String, Codable, Sendable { case session, scheduled, later }

        // Fields `clear` can remove. Everything else is replaced, never removed.
        enum Field: String, Codable, Sendable { case estimate, deadline, details, focus }

        var op: Kind
        var ref: String                   // an existing task's id, or a new label ("new-1") for an add
        var title: String?
        var details: String?
        var steps: [String]?              // the full list of sub-items when set
        var placement: Placement?
        var when: When?
        var estimateMinutes: Int?
        var deadline: TimeSpec?
        var followUp: FollowUp?
        var focus: Focus?
        var clear: [Field] = []

        init(op: Kind, ref: String, title: String? = nil, details: String? = nil, steps: [String]? = nil,
             placement: Placement? = nil, when: When? = nil, estimateMinutes: Int? = nil,
             deadline: TimeSpec? = nil, followUp: FollowUp? = nil, focus: Focus? = nil, clear: [Field] = []) {
            self.op = op
            self.ref = ref
            self.title = title
            self.details = details
            self.steps = steps
            self.placement = placement
            self.when = when
            self.estimateMinutes = estimateMinutes
            self.deadline = deadline
            self.followUp = followUp
            self.focus = focus
            self.clear = clear
        }
    }

    // When a scheduled task surfaces.
    struct When: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable {
            case at              // "remind me at 9"
            case whenBack = "when_back"   // "tonight when I'm on my laptop": from `time` until `until`
            case day             // "tomorrow": a day, no time
        }

        var kind: Kind
        var time: TimeSpec
        var until: TimeSpec?
    }

    struct Focus: Equatable, Sendable {
        var mode: FocusPolicy.Mode
        var scope: String?
        var allow: [String] = []
        var block: [String] = []
    }

    // A global preference ("turn off voice reminders", "give me 10 min grace").
    // Only the value field that fits the key is read: bool, number, text, or add/remove for lists.
    struct SettingChange: Equatable, Sendable {
        enum Key: String, Codable, Sendable, CaseIterable {
            case speakReminders = "speak_reminders"
            case graceMinutes = "grace_minutes"
            case gapMinutes = "gap_minutes"
            case idleMinutes = "idle_minutes"
            case driftMinutes = "drift_minutes"
            case defaultFocusMode = "default_focus_mode"
            case offTaskKeywords = "off_task_keywords"
            case fineKeywords = "fine_keywords"
            case useJev = "use_jev"
        }

        var key: Key
        var bool: Bool?
        var number: Double?
        var text: String?
        var add: [String] = []
        var remove: [String] = []
    }
}

// MARK: - Coding

nonisolated extension PlanEdit: Codable {
    private enum CodingKeys: String, CodingKey {
        case operations, sessionOrder = "session_order", sessionEnd = "session_end", settings, note
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        operations = try container.decodeIfPresent([Operation].self, forKey: .operations) ?? []
        sessionOrder = try container.decodeIfPresent([String].self, forKey: .sessionOrder)
        sessionEnd = try container.decodeIfPresent(TimeSpec.self, forKey: .sessionEnd)
        settings = try container.decodeIfPresent([SettingChange].self, forKey: .settings) ?? []
        note = try container.decodeIfPresent(String.self, forKey: .note)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(operations, forKey: .operations)
        try container.encode(sessionOrder, forKey: .sessionOrder)
        try container.encode(sessionEnd, forKey: .sessionEnd)
        try container.encode(settings, forKey: .settings)
        try container.encode(note, forKey: .note)
    }
}

nonisolated extension PlanEdit.Operation: Codable {
    private enum CodingKeys: String, CodingKey {
        case op, ref, title, details, steps, placement, when
        case estimateMinutes = "estimate_minutes", deadline, followUp = "follow_up", focus, clear
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(op: try container.decode(Kind.self, forKey: .op),
                  ref: try container.decode(String.self, forKey: .ref),
                  title: try container.decodeIfPresent(String.self, forKey: .title),
                  details: try container.decodeIfPresent(String.self, forKey: .details),
                  steps: try container.decodeIfPresent([String].self, forKey: .steps),
                  placement: try container.decodeIfPresent(Placement.self, forKey: .placement),
                  when: try container.decodeIfPresent(PlanEdit.When.self, forKey: .when),
                  estimateMinutes: try container.decodeIfPresent(Int.self, forKey: .estimateMinutes),
                  deadline: try container.decodeIfPresent(TimeSpec.self, forKey: .deadline),
                  followUp: try container.decodeIfPresent(FollowUp.self, forKey: .followUp),
                  focus: try container.decodeIfPresent(PlanEdit.Focus.self, forKey: .focus),
                  clear: try container.decodeIfPresent([Field].self, forKey: .clear) ?? [])
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(op, forKey: .op)
        try container.encode(ref, forKey: .ref)
        try container.encode(title, forKey: .title)
        try container.encode(details, forKey: .details)
        try container.encode(steps, forKey: .steps)
        try container.encode(placement, forKey: .placement)
        try container.encode(when, forKey: .when)
        try container.encode(estimateMinutes, forKey: .estimateMinutes)
        try container.encode(deadline, forKey: .deadline)
        try container.encode(followUp, forKey: .followUp)
        try container.encode(focus, forKey: .focus)
        try container.encode(clear, forKey: .clear)
    }
}

nonisolated extension PlanEdit.Focus: Codable {
    private enum CodingKeys: String, CodingKey { case mode, scope, allow, block }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mode = try container.decode(FocusPolicy.Mode.self, forKey: .mode)
        scope = try container.decodeIfPresent(String.self, forKey: .scope)
        allow = try container.decodeIfPresent([String].self, forKey: .allow) ?? []
        block = try container.decodeIfPresent([String].self, forKey: .block) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(mode, forKey: .mode)
        try container.encode(scope, forKey: .scope)
        try container.encode(allow, forKey: .allow)
        try container.encode(block, forKey: .block)
    }
}

nonisolated extension PlanEdit.SettingChange: Codable {
    private enum CodingKeys: String, CodingKey { case key, bool, number, text, add, remove }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = try container.decode(Key.self, forKey: .key)
        bool = try container.decodeIfPresent(Bool.self, forKey: .bool)
        number = try container.decodeIfPresent(Double.self, forKey: .number)
        text = try container.decodeIfPresent(String.self, forKey: .text)
        add = try container.decodeIfPresent([String].self, forKey: .add) ?? []
        remove = try container.decodeIfPresent([String].self, forKey: .remove) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(key, forKey: .key)
        try container.encode(bool, forKey: .bool)
        try container.encode(number, forKey: .number)
        try container.encode(text, forKey: .text)
        try container.encode(add, forKey: .add)
        try container.encode(remove, forKey: .remove)
    }
}
