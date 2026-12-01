//
//  PlanDiff.swift
//  psst
//

import Foundation

// What an edit changed, task by task (DESIGN §5.3–5.4). The preview's badges, the undo toast's
// summary and the "small edit" rule all read from this, so they always agree.
nonisolated struct PlanDiff: Equatable, Sendable {
    // Content fields of a task. Placement, status and position are reported separately.
    enum Field: String, CaseIterable, Sendable {
        case title, details, steps, estimate, deadline, followUp, focus
    }

    // A session task that kept its place in the session but not its position in the order.
    struct Move: Equatable, Sendable {
        var id: UUID
        var from: Int   // 0-based, in the old session order
        var to: Int     // 0-based, in the new one
    }

    // An unfinished task that now lives somewhere else: out of the session, into it, or rescheduled.
    struct Relocation: Equatable, Sendable {
        var id: UUID
        var from: Placement
        var to: Placement
    }

    struct SettingChange: Equatable, Sendable {
        var field: SettingField
        var before: String
        var after: String
    }

    struct SessionEndChange: Equatable, Sendable {
        var before: Date?
        var after: Date?
    }

    var added: [UUID] = []                 // new tasks: session ones in plan order, then the rest
    var changed: [UUID: Set<Field>] = [:]  // existing tasks whose content changed, and how
    var moved: [Move] = []                 // in the new order
    var relocated: [Relocation] = []
    var completed: [UUID] = []
    var dropped: [UUID] = []               // dropped or archived
    var started: UUID?                     // the current task, when it's a different one now
    var newSession = false                 // the edit started a fresh session
    var sessionEnd: SessionEndChange?
    var settings: [SettingChange] = []
    var tasks: [UUID: Commitment] = [:]    // every task named above, as it reads after the edit
    var dayStartHour: Int                  // the day boundary after the edit, for "today" and "tomorrow"

    init(before: AppState, after: AppState) {
        dayStartHour = after.settings.dayStartHour
        newSession = after.session != nil && after.session?.id != before.session?.id
        if before.session?.endsAt != after.session?.endsAt, after.session?.endsAt != nil || !newSession {
            sessionEnd = SessionEndChange(before: before.session?.endsAt, after: after.session?.endsAt)
        }

        let order = after.session?.taskIDs ?? []
        added = (order + after.commitments.values.sorted(by: Commitment.creationOrder).map(\.id))
            .filter { before.commitments[$0] == nil && after.commitments[$0] != nil }
            .uniqued()

        for (id, new) in after.commitments {
            guard let old = before.commitments[id] else { continue }
            let fields = Set(Field.allCases.filter { !$0.matches(old, new) })
            if !fields.isEmpty { changed[id] = fields }
            if !old.isFinished && new.isFinished {
                if new.status == .done { completed.append(id) } else { dropped.append(id) }
            } else if !new.isFinished && old.placement != new.placement {
                relocated.append(Relocation(id: id, from: old.placement, to: new.placement))
            }
        }
        // Lists in a stable order: the plan's, then oldest first.
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        func byPlan(_ a: UUID, _ b: UUID) -> Bool {
            switch (rank[a], rank[b]) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return Commitment.creationOrder(after.commitments[a]!, after.commitments[b]!)
            }
        }
        completed.sort(by: byPlan)
        dropped.sort(by: byPlan)
        relocated.sort { byPlan($0.id, $1.id) }

        moved = Self.moves(from: newSession ? [] : before.session?.taskIDs ?? [], to: order)

        if let current = after.currentTask?.id, current != before.currentTask?.id { started = current }

        settings = SettingField.allCases.compactMap { field in
            let (old, new) = (field.value(in: before.settings), field.value(in: after.settings))
            return old == new ? nil : SettingChange(field: field, before: old, after: new)
        }

        let named = added + Array(changed.keys) + moved.map(\.id) + relocated.map(\.id)
            + completed + dropped + (started.map { [$0] } ?? [])
        for id in named { tasks[id] = after.commitments[id] }
    }

    // A task moved when its position among the tasks in both orders changed. Tasks that only
    // shifted because something else left or joined the session didn't move.
    private static func moves(from old: [UUID], to new: [UUID]) -> [Move] {
        let common = Set(old).intersection(new)
        let oldCommon = old.filter(common.contains)
        let newCommon = new.filter(common.contains)
        return newCommon.enumerated().compactMap { index, id in
            guard oldCommon[index] != id, let from = old.firstIndex(of: id), let to = new.firstIndex(of: id) else { return nil }
            return Move(id: id, from: from, to: to)
        }
    }
}

// MARK: - Small or big (DESIGN §5.4)

nonisolated extension PlanDiff {
    // Existing tasks this edit changed. Reordering, however many tasks it shifts, counts as one
    // change. Which task is active doesn't count: that follows from the plan, it isn't the plan.
    var changeCount: Int {
        let tasks = Set(changed.keys).union(relocated.map(\.id)).union(completed).union(dropped)
        return tasks.count + (moved.isEmpty ? 0 : 1)
    }

    // Small edits apply at once with an undo toast; anything else opens the preview.
    var isSmall: Bool {
        added.isEmpty && !newSession && changeCount <= 3
    }

    var isEmpty: Bool {
        added.isEmpty && changed.isEmpty && moved.isEmpty && relocated.isEmpty && completed.isEmpty
            && dropped.isEmpty && started == nil && !newSession && sessionEnd == nil && settings.isEmpty
    }

    func isMoved(_ id: UUID) -> Bool { moved.contains { $0.id == id } }
    func isAdded(_ id: UUID) -> Bool { added.contains(id) }
    func relocation(of id: UUID) -> Relocation? { relocated.first { $0.id == id } }
}

// MARK: - Summary

nonisolated extension PlanDiff {
    // One line for the undo toast, e.g. "Moved *Consolidate UI/UX* to tomorrow · Reordered 3 tasks".
    // Inline Markdown: task names are emphasized, and anything in them that Markdown would read is escaped.
    func summary(now: Date, calendar: Calendar = .current) -> String {
        var phrases: [String] = []
        func name(_ id: UUID) -> String { "*" + Self.escaped(self.tasks[id]?.title ?? "a task") + "*" }
        func tasks(_ count: Int) -> String { count == 1 ? "1 task" : "\(count) tasks" }

        if newSession { phrases.append("New session") }
        if added.count == 1 { phrases.append("Added \(name(added[0]))") }
        if added.count > 1 { phrases.append("Added \(tasks(added.count))") }

        if relocated.count <= 2 {
            phrases += relocated.map {
                "Moved \(name($0.id)) \(Self.destination($0.to, now: now, calendar: calendar, dayStartHour: dayStartHour))"
            }
        } else {
            phrases.append("Moved \(tasks(relocated.count))")
        }
        if !moved.isEmpty { phrases.append("Reordered \(tasks(moved.count))") }

        let edited = changed.keys.sorted { (self.tasks[$0]?.title ?? "") < (self.tasks[$1]?.title ?? "") }
        if edited.count == 1, let id = edited.first {
            let estimate = self.tasks[id]?.estimate.map { "\(Int($0 / 60)) min" } ?? "untimed"
            phrases.append(changed[id] == [.estimate] ? "\(name(id)) is \(estimate)" : "Updated \(name(id))")
        } else if edited.count > 1 {
            phrases.append(edited.allSatisfy { changed[$0] == [.estimate] }
                           ? "New estimates for \(tasks(edited.count))" : "Updated \(tasks(edited.count))")
        }

        if completed.count == 1 { phrases.append("Marked \(name(completed[0])) done") }
        if completed.count > 1 { phrases.append("Marked \(tasks(completed.count)) done") }
        if dropped.count == 1 { phrases.append("Dropped \(name(dropped[0]))") }
        if dropped.count > 1 { phrases.append("Dropped \(tasks(dropped.count))") }
        if let started, completed.isEmpty, dropped.isEmpty, relocated.isEmpty { phrases.append("Started \(name(started))") }

        if let end = sessionEnd {
            phrases.append(end.after.map { "Session ends \(Self.time($0, calendar: calendar))" } ?? "No end time")
        }
        if settings.count == 1, let setting = settings.first {
            phrases.append(setting.field.phrase(setting.after))
        } else if settings.count > 1 {
            phrases.append("Changed \(settings.count) settings")
        }
        return phrases.joined(separator: " · ")
    }

    // Where a task went, in words: "to tomorrow", "to Later", "to 9:00 PM".
    static func destination(_ placement: Placement, now: Date, calendar: Calendar, dayStartHour: Int) -> String {
        func day(_ date: Date) -> String { Self.day(date, now: now, calendar: calendar, dayStartHour: dayStartHour) }
        func moment(_ date: Date) -> String { Self.moment(date, now: now, calendar: calendar, dayStartHour: dayStartHour) }
        switch placement {
        case .session: return "into this session"
        case .later: return "to Later"
        case .scheduled(.day(let date)): return "to " + day(date)
        case .scheduled(.at(let date)): return "to " + moment(date)
        case .scheduled(.whenBack(let from, _)): return "to when you're back, " + moment(from)
        }
    }

    // "today", "tomorrow", "Friday", or "Nov 20", counted in logical days (DESIGN §4): at 00:30
    // Wednesday, Wednesday is "tomorrow". `date` is a day's date (a day item, a group's day).
    static func day(_ date: Date, now: Date, calendar: Calendar, dayStartHour: Int) -> String {
        switch calendar.logicalDayOffset(of: date, now: now, dayStartHour: dayStartHour) {
        case 0: return "today"
        case 1: return "tomorrow"
        case 2...6: return date.formatted(Self.format(calendar).weekday(.wide))
        default: return date.formatted(Self.format(calendar).month(.abbreviated).day())
        }
    }

    // "9:00 PM" on the same logical day, otherwise with its day: "tomorrow 9:00 AM".
    static func moment(_ date: Date, now: Date, calendar: Calendar, dayStartHour: Int) -> String {
        let time = Self.time(date, calendar: calendar)
        let day = calendar.logicalDay(for: date, dayStartHour: dayStartHour)
        guard day != calendar.logicalToday(now: now, dayStartHour: dayStartHour) else { return time }
        return "\(Self.day(day, now: now, calendar: calendar, dayStartHour: dayStartHour)) \(time)"
    }

    static func time(_ date: Date, calendar: Calendar) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: calendar.locale ?? .current,
                                        calendar: calendar, timeZone: calendar.timeZone))
    }

    private static func format(_ calendar: Calendar) -> Date.FormatStyle {
        Date.FormatStyle(locale: calendar.locale ?? .current, calendar: calendar, timeZone: calendar.timeZone)
    }

    // Task names are the user's words; keep Markdown from reading them as formatting.
    static func escaped(_ text: String) -> String {
        var result = ""
        for character in text {
            if "\\*_`[]<>~#".contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }
}

// MARK: - Settings, in words

nonisolated extension PlanDiff {
    enum SettingField: String, CaseIterable, Sendable {
        case speakReminders, grace, gap, idle, drift, strictGrace, offTaskKeywords, fineKeywords
        case defaultFocusMode, useJev

        var label: String {
            switch self {
            case .speakReminders: "Voice reminders"
            case .grace: "Grace after estimate"
            case .gap: "Gap between nudges"
            case .idle: "Away after no input for"
            case .drift: "Off task before nudging"
            case .strictGrace: "Strict grace"
            case .offTaskKeywords: "Off-task list"
            case .fineKeywords: "Always-fine list"
            case .defaultFocusMode: "Default focus"
            case .useJev: "Use Jev"
            }
        }

        func value(in settings: UserSettings) -> String {
            func onOff(_ value: Bool) -> String { value ? "on" : "off" }
            func list(_ keywords: [String]) -> String { keywords.isEmpty ? "none" : keywords.joined(separator: ", ") }
            switch self {
            case .speakReminders: return onOff(settings.speakReminders)
            case .grace: return "\(settings.graceMinutes) min"
            case .gap: return "\(settings.gapMinutes) min"
            case .idle: return "\(settings.idleMinutes) min"
            case .drift: return "\(settings.driftMinutes) min"
            case .strictGrace: return "\(settings.strictGraceSeconds) s"
            case .offTaskKeywords: return list(settings.offTaskKeywords)
            case .fineKeywords: return list(settings.fineKeywords)
            case .defaultFocusMode: return settings.defaultFocusMode.rawValue
            case .useJev: return onOff(settings.useJev)
            }
        }

        // For the toast: "Voice reminders off", "Grace after estimate: 10 min".
        func phrase(_ value: String) -> String {
            switch self {
            case .speakReminders, .useJev: "\(label) \(value)"
            case .offTaskKeywords, .fineKeywords: "Updated the \(label.lowercased())"
            default: "\(label): \(value)"
            }
        }
    }
}

nonisolated private extension PlanDiff.Field {
    func matches(_ a: Commitment, _ b: Commitment) -> Bool {
        switch self {
        case .title: a.title == b.title
        case .details: a.details == b.details
        case .steps: a.steps == b.steps
        case .estimate: a.estimate == b.estimate
        case .deadline: a.deadline == b.deadline
        case .followUp: a.followUp == b.followUp
        case .focus: a.focus == b.focus
        }
    }
}

nonisolated private extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
