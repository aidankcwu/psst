//
//  AppState.swift
//  psst
//

import Foundation

// Everything psst knows, as one value. AppStore owns it; every change is a transform on it.
nonisolated struct AppState: Equatable, Sendable {
    static let currentSchemaVersion = 2

    var schemaVersion = AppState.currentSchemaVersion
    var commitments: [UUID: Commitment] = [:]
    var session: Session?            // the current or most recent session
    var firedNudges: Set<String> = []   // ids of nudges that already fired (see Nudge.id), so none repeat
    var settings = UserSettings.defaults
    var focusLog: [FocusLogEntry] = []   // sites opened, breaks, asks turned down (FocusLog.swift)
    var similarBlocks: [SimilarTaskBlock] = []   // sites you blocked for tasks like one (FocusLog.swift)
    var similarity: [String: Bool] = [:]         // whether a task is like a block's (similarityKey)
}

// MARK: - Queries

// A group of scheduled tasks on one day.
nonisolated struct DayGroup: Identifiable, Equatable, Sendable {
    var day: Date               // start of the (logical) day's date
    var tasks: [Commitment]
    var id: Date { day }
}

nonisolated extension AppState {
    // The session's open and active tasks, in plan order.
    var sessionTasks: [Commitment] {
        session?.taskIDs.compactMap { commitments[$0] } ?? []
    }

    // The one task you should be doing right now.
    var currentTask: Commitment? {
        sessionTasks.first { $0.status == .active }
    }

    // The rest of this session that still needs doing, in plan order.
    var upNext: [Commitment] {
        sessionTasks.filter { $0.status == .open }
    }

    // Open and active tasks anywhere, oldest first.
    var unfinished: [Commitment] {
        commitments.values.filter { !$0.isFinished }.sorted(by: Commitment.creationOrder)
    }

    // Reminders, "when back" windows and day items, soonest first.
    var scheduled: [Commitment] {
        unfinished
            .filter { $0.placement.schedule != nil }
            .sorted { a, b in
                let (first, second) = (a.placement.schedule?.date ?? .distantFuture,
                                       b.placement.schedule?.date ?? .distantFuture)
                return first != second ? first < second : Commitment.creationOrder(a, b)
            }
    }

    // Scheduled tasks by the day they fall on (a 1:00 AM reminder belongs with the evening before),
    // days in order, each soonest first.
    func scheduledByDay(calendar: Calendar = .current) -> [DayGroup] {
        group(scheduled, calendar: calendar)
    }

    // Day items for today, plus earlier days you haven't acted on yet. They never go overdue.
    // Today is the logical day: at 00:30 Wednesday, Wednesday's items wait until the day starts.
    func today(now: Date, calendar: Calendar = .current) -> [Commitment] {
        let today = calendar.logicalToday(now: now, dayStartHour: settings.dayStartHour)
        return scheduled.filter {
            guard case .scheduled(.day(let day)) = $0.placement else { return false }
            return calendar.startOfDay(for: day) <= today
        }
    }

    // The popover's Scheduled group: everything scheduled except what's already in Today, by day.
    func upcoming(now: Date, calendar: Calendar = .current) -> [DayGroup] {
        let inToday = Set(today(now: now, calendar: calendar).map(\.id))
        return group(scheduled.filter { !inToday.contains($0.id) }, calendar: calendar)
    }

    private func group(_ tasks: [Commitment], calendar: Calendar) -> [DayGroup] {
        var groups: [Date: [Commitment]] = [:]
        for task in tasks {
            guard let schedule = task.placement.schedule else { continue }
            groups[schedule.logicalDay(calendar: calendar, dayStartHour: settings.dayStartHour), default: []].append(task)
        }
        return groups.keys.sorted().map { DayGroup(day: $0, tasks: groups[$0] ?? []) }
    }

    // Undated leftovers, oldest first.
    var later: [Commitment] {
        unfinished.filter { $0.placement == .later }
    }

    // No active task and nothing that can remind? Then a tick has nothing to check.
    var hasAnythingToWatch: Bool {
        currentTask != nil || unfinished.contains {
            $0.deadline != nil || $0.placement.schedule?.reminderDate != nil
        }
    }
}

// MARK: - Invariants

nonisolated extension AppState {
    // The rules every change must keep (DESIGN §4). Empty when the state is consistent.
    var invariantViolations: [String] {
        var problems: [String] = []
        let order = session?.taskIDs ?? []
        let inOrder = Set(order)
        if inOrder.count != order.count {
            problems.append("the session order lists a task twice")
        }
        for id in order {
            guard let task = commitments[id] else {
                problems.append("the session order lists a missing task \(id)")
                continue
            }
            if task.isFinished {
                problems.append("finished task \"\(task.title)\" is still in the session order")
            } else if task.placement != .session {
                problems.append("\"\(task.title)\" is in the session order but placed \(task.placement)")
            }
        }
        for task in commitments.values where !task.isFinished && task.placement == .session && !inOrder.contains(task.id) {
            problems.append("\"\(task.title)\" is placed in the session but missing from its order")
        }
        let active = commitments.values.filter { $0.status == .active }
        if active.count > 1 {
            problems.append("\(active.count) tasks are active")
        }
        for task in active where !inOrder.contains(task.id) {
            problems.append("active task \"\(task.title)\" isn't a session task")
        }
        return problems
    }
}

// MARK: - Coding

// Tasks are written as a list, oldest first, so data.json diffs cleanly and reads top to bottom.
nonisolated extension AppState: Codable {
    private enum CodingKeys: String, CodingKey {
        case schemaVersion, commitments, session, firedNudges, settings, focusLog, similarBlocks, similarity
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let tasks = try container.decode([Commitment].self, forKey: .commitments)
        self.init(schemaVersion: try container.decode(Int.self, forKey: .schemaVersion),
                  commitments: Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
                  session: try container.decodeIfPresent(Session.self, forKey: .session),
                  firedNudges: try container.decodeIfPresent(Set<String>.self, forKey: .firedNudges) ?? [],
                  settings: try container.decodeIfPresent(UserSettings.self, forKey: .settings) ?? .defaults,
                  focusLog: try container.decodeIfPresent([FocusLogEntry].self, forKey: .focusLog) ?? [],
                  similarBlocks: try container.decodeIfPresent([SimilarTaskBlock].self, forKey: .similarBlocks) ?? [],
                  similarity: try container.decodeIfPresent([String: Bool].self, forKey: .similarity) ?? [:])
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(commitments.values.sorted(by: Commitment.creationOrder), forKey: .commitments)
        try container.encodeIfPresent(session, forKey: .session)
        try container.encode(firedNudges.sorted(), forKey: .firedNudges)
        try container.encode(settings, forKey: .settings)
        try container.encode(focusLog, forKey: .focusLog)
        try container.encode(similarBlocks, forKey: .similarBlocks)
        try container.encode(similarity, forKey: .similarity)
    }

    // data.json's format: pretty, sorted keys, ISO 8601 dates.
    static func jsonEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func jsonDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
