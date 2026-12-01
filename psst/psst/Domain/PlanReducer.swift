//
//  PlanReducer.swift
//  psst
//

import Foundation

// Applies a planner edit to the plan (DESIGN §5.3). Pure: the same edit on the same state at the
// same moment always gives the same plan. Every change goes through AppState+Changes, so the
// invariants live in one place; this file only decides *which* changes an edit asks for.
//
// The planner is trusted for intent, never for consistency: a ref it got wrong, a time that
// can't be resolved or a setting out of range becomes a warning, not a crash or a broken state.
nonisolated enum PlanReducer {
    static func apply(_ edit: PlanEdit, to state: AppState, now: Date,
                      calendar: Calendar = .current) -> (state: AppState, warnings: [PlanWarning]) {
        var reduction = Reduction(state: state, now: now, calendar: calendar)
        reduction.run(edit)
        return (reduction.state, reduction.warnings)
    }
}

// Something in an edit that couldn't be applied as written. Logged, and the rest still applies.
nonisolated enum PlanWarning: Equatable, Sendable, CustomStringConvertible {
    case unknownTask(ref: String, op: PlanEdit.Operation.Kind)   // no task with that id or ref
    case duplicateRef(String)                                    // an add reused a ref or an existing id
    case missingTitle(ref: String)                               // an add with no title
    case finishedTask(ref: String, op: PlanEdit.Operation.Kind)  // start or move a task that's already finished
    case unresolvedTime(ref: String?, field: String)             // a TimeSpec TimeResolver can't turn into a date
    case scheduledWithoutTime(ref: String)                       // placement "scheduled" with no `when`
    case invalidEstimate(ref: String, minutes: Int)              // zero or negative
    case unknownOrderRef(String)                                 // session_order names no task
    case notInSession(String)                                    // session_order names a task outside the session
    case sessionEndInPast
    case invalidSetting(PlanEdit.SettingChange.Key)              // no usable value for that key

    var description: String {
        switch self {
        case .unknownTask(let ref, let op): "\(op.rawValue) refers to no task: \(ref)"
        case .duplicateRef(let ref): "add reuses a ref that's already taken: \(ref)"
        case .missingTitle(let ref): "add has no title: \(ref)"
        case .finishedTask(let ref, let op): "can't \(op.rawValue) a finished task: \(ref)"
        case .unresolvedTime(let ref, let field): "couldn't resolve \(field)" + (ref.map { " of \($0)" } ?? "")
        case .scheduledWithoutTime(let ref): "scheduled with no time, so it goes to Later: \(ref)"
        case .invalidEstimate(let ref, let minutes): "ignored a \(minutes) min estimate: \(ref)"
        case .unknownOrderRef(let ref): "session_order names no task: \(ref)"
        case .notInSession(let ref): "session_order names a task outside the session: \(ref)"
        case .sessionEndInPast: "ignored a session end that's already passed"
        case .invalidSetting(let key): "no usable value for setting \(key.rawValue)"
        }
    }
}

// MARK: - The algorithm

nonisolated private struct Reduction {
    var state: AppState
    let now: Date
    let calendar: Calendar
    var warnings: [PlanWarning] = []
    var refs: [String: UUID] = [:]   // new labels ("new-1") → the ids of the tasks they created
    var addedCount = 0

    init(state: AppState, now: Date, calendar: Calendar) {
        self.state = state
        self.now = now
        self.calendar = calendar
    }

    mutating func run(_ edit: PlanEdit) {
        // 1. Anything headed for the session, or a new boundary, needs a session that can take it.
        //    One made here means every session task in this edit lands in the same fresh session.
        if edit.sessionEnd != nil || edit.operations.contains(where: \.joinsSession) {
            state.ensureLiveSession(now: now)
        }
        // 2. Operations in order, so a later one can refer to a task an earlier one added.
        for operation in edit.operations { apply(operation) }
        // 3. The new order: listed tasks first, everything else in the session after them.
        if let order = edit.sessionOrder { applyOrder(order) }
        // 4. The boundary and global preferences.
        if let spec = edit.sessionEnd { applySessionEnd(spec) }
        for change in edit.settings { applySetting(change) }
        // 5–6. Something to do right now, and a fresh look at whether the plan fits.
        state.autoStart(now: now)
        state.rearmBudget()
    }

    // MARK: Operations

    private mutating func apply(_ operation: PlanEdit.Operation) {
        switch operation.op {
        case .add:
            add(operation)
        case .update:
            guard let id = existingTask(operation) else { return }
            update(id, with: operation)
        case .start:
            guard let id = existingTask(operation) else { return }
            update(id, with: operation)
            if state.commitments[id]?.isFinished == true {
                warnings.append(.finishedTask(ref: operation.ref, op: .start))
            } else {
                state.start(id, now: now)
            }
        case .complete, .drop:
            guard let id = existingTask(operation), state.commitments[id]?.isFinished == false else { return }
            state.finish(id, as: operation.op == .complete ? .done : .dropped, now: now)
        }
    }

    private mutating func add(_ operation: PlanEdit.Operation) {
        let ref = operation.ref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let title = operation.title?.trimmedNonEmpty else {
            warnings.append(.missingTitle(ref: ref))
            return
        }
        guard lookup(ref) == nil else {
            warnings.append(.duplicateRef(ref))
            return
        }

        // Nothing said about where: it's for this session. Something said but unusable: Later,
        // the one place that needs no time.
        let saysWhere = operation.placement != nil || operation.when != nil
        let placement = placement(for: operation, current: nil) ?? (saysWhere ? .later : .session)

        // Tasks from one edit keep their spoken order wherever lists fall back to creation order.
        let createdAt = now.addingTimeInterval(Double(addedCount) / 1000)
        addedCount += 1

        var task = Commitment(id: UUID(), title: title, placement: placement,
                              createdAt: createdAt, updatedAt: createdAt)
        task.details = operation.details?.trimmedNonEmpty
        task.steps = (operation.steps ?? []).compactMap { $0.trimmedNonEmpty }.map { Step(id: UUID(), title: $0) }
        task.estimate = estimate(operation)
        task.deadline = operation.deadline.flatMap { resolve($0, ref: ref, field: "deadline") }
        task.followUp = operation.followUp ?? task.followUp
        task.focus = operation.focus.map(Self.policy)

        state.add(task, now: now)
        refs[ref] = task.id
    }

    // Only the fields the operation sets; `clear` removes, and goes first so a value set
    // alongside it wins.
    private mutating func update(_ id: UUID, with operation: PlanEdit.Operation) {
        for field in operation.clear {
            switch field {
            case .estimate: state.setEstimate(id, nil, now: now)
            case .deadline: state.setDeadline(id, nil, now: now)
            case .details: change(id) { $0.details = nil }
            case .focus: change(id) { $0.focus = nil }
            }
        }
        if let title = operation.title?.trimmedNonEmpty { change(id) { $0.title = title } }
        if let details = operation.details { change(id) { $0.details = details.trimmedNonEmpty } }
        if let steps = operation.steps { state.replaceSteps(id, with: steps, now: now) }
        if let estimate = estimate(operation) { state.setEstimate(id, estimate, now: now) }
        if let spec = operation.deadline, let deadline = resolve(spec, ref: operation.ref, field: "deadline") {
            state.setDeadline(id, deadline, now: now)
        }
        if let followUp = operation.followUp { change(id) { $0.followUp = followUp } }
        if let focus = operation.focus { change(id) { $0.focus = Self.policy(focus) } }

        guard operation.placement != nil || operation.when != nil, let task = state.commitments[id] else { return }
        if task.isFinished {
            warnings.append(.finishedTask(ref: operation.ref, op: operation.op))
        } else if let placement = placement(for: operation, current: task.placement), placement != task.placement {
            state.place(id, placement, now: now)
        }
    }

    // A content edit, only if it changes something, so unchanged tasks stay untouched.
    private mutating func change(_ id: UUID, _ body: (inout Commitment) -> Void) {
        guard var task = state.commitments[id] else { return }
        body(&task)
        if task != state.commitments[id] { state.edit(id, now: now, body) }
    }

    // MARK: Placement and time

    // Where the operation says the task goes; nil when it says nothing usable.
    private mutating func placement(for operation: PlanEdit.Operation, current: Placement?) -> Placement? {
        switch operation.placement {
        case .session: return .session
        case .later: return .later
        case .scheduled, nil:
            if let when = operation.when {
                return schedule(when, ref: operation.ref).map(Placement.scheduled)
            }
            guard operation.placement == .scheduled else { return nil }
            if case .scheduled = current { return current }   // already scheduled: keep its time
            warnings.append(.scheduledWithoutTime(ref: operation.ref))
            return nil
        }
    }

    private mutating func schedule(_ when: PlanEdit.When, ref: String) -> Schedule? {
        guard let start = resolve(when.time, ref: ref, field: "when.time") else { return nil }
        switch when.kind {
        case .at:
            return .at(start)
        case .day:
            return .day(calendar.startOfDay(for: start))   // a day, in your calendar; no time
        case .whenBack:
            var until = when.until.flatMap { resolve($0, ref: ref, field: "when.until") }
            if let end = until, end <= start {
                // "10pm until 1am": the end is the first time that clock time comes after the start.
                let calendar = calendar
                until = (1...7).lazy.compactMap { calendar.date(byAdding: .day, value: $0, to: end) }.first { $0 > start }
            }
            // No end: the rest of that day.
            let end = until
                ?? calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: start))
                ?? start.addingTimeInterval(24 * 3600)
            return .whenBack(from: start, until: end)
        }
    }

    private mutating func resolve(_ spec: TimeSpec, ref: String?, field: String) -> Date? {
        guard let date = TimeResolver.resolve(spec, now: now, calendar: calendar) else {
            warnings.append(.unresolvedTime(ref: ref, field: field))
            return nil
        }
        return date
    }

    private mutating func estimate(_ operation: PlanEdit.Operation) -> TimeInterval? {
        guard let minutes = operation.estimateMinutes else { return nil }
        guard minutes > 0 else {
            warnings.append(.invalidEstimate(ref: operation.ref, minutes: minutes))
            return nil
        }
        return TimeInterval(minutes) * 60
    }

    // MARK: Session

    private mutating func applyOrder(_ order: [String]) {
        let members = Set(state.session?.taskIDs ?? [])
        var ids: [UUID] = []
        for ref in order {
            guard let id = lookup(ref) else {
                warnings.append(.unknownOrderRef(ref))
                continue
            }
            // Placement changes only by saying so; a task listed here never moves in by accident.
            guard members.contains(id) else {
                warnings.append(.notInSession(ref))
                continue
            }
            ids.append(id)
        }
        state.setSessionOrder(ids)
    }

    private mutating func applySessionEnd(_ spec: TimeSpec) {
        guard let end = resolve(spec, ref: nil, field: "session_end") else { return }
        guard end > now else {
            warnings.append(.sessionEndInPast)
            return
        }
        state.setSessionEnd(end, now: now)
    }

    // MARK: Settings

    // Each value is read from the field that fits its key and clamped to what Settings allows.
    private mutating func applySetting(_ change: PlanEdit.SettingChange) {
        if let settings = Self.settings(state.settings, changedBy: change) {
            state.settings = settings
        } else {
            warnings.append(.invalidSetting(change.key))
        }
    }

    // The settings with one change applied, or nil if the change has no usable value for its key.
    private static func settings(_ settings: UserSettings, changedBy change: PlanEdit.SettingChange) -> UserSettings? {
        var settings = settings
        let text = change.text?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch change.key {
        case .speakReminders, .useJev:
            guard let value = change.bool else { return nil }
            if change.key == .speakReminders { settings.speakReminders = value } else { settings.useJev = value }
        case .graceMinutes, .gapMinutes, .idleMinutes, .driftMinutes:
            guard let number = change.number ?? text.flatMap(Double.init) else { return nil }
            let minutes = UserSettings.clampedMinutes(number)
            switch change.key {
            case .graceMinutes: settings.graceMinutes = minutes
            case .gapMinutes: settings.gapMinutes = minutes
            case .idleMinutes: settings.idleMinutes = minutes
            default: settings.driftMinutes = minutes
            }
        case .defaultFocusMode:
            guard let mode = text.flatMap({ FocusPolicy.Mode(rawValue: $0.lowercased()) }) else { return nil }
            settings.defaultFocusMode = mode
        case .offTaskKeywords, .fineKeywords:
            // add/remove is the contract; a bare comma-separated `text` is read as additions.
            let added = change.add.isEmpty && change.remove.isEmpty ? UserSettings.keywords(from: text ?? "") : change.add
            if change.key == .offTaskKeywords {
                settings.offTaskKeywords = UserSettings.keywords(settings.offTaskKeywords, adding: added, removing: change.remove)
            } else {
                settings.fineKeywords = UserSettings.keywords(settings.fineKeywords, adding: added, removing: change.remove)
            }
        }
        return settings
    }

    // MARK: Refs

    // A ref from this edit, or the id of a task that exists.
    private func lookup(_ ref: String) -> UUID? {
        let ref = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = refs[ref] { return id }
        guard let id = UUID(uuidString: ref), state.commitments[id] != nil else { return nil }
        return id
    }

    private mutating func existingTask(_ operation: PlanEdit.Operation) -> UUID? {
        guard let id = lookup(operation.ref) else {
            warnings.append(.unknownTask(ref: operation.ref, op: operation.op))
            return nil
        }
        return id
    }

    private static func policy(_ focus: PlanEdit.Focus) -> FocusPolicy {
        FocusPolicy(mode: focus.mode, scope: focus.scope?.trimmedNonEmpty,
                    allow: UserSettings.keywords([], adding: focus.allow, removing: []),
                    block: UserSettings.keywords([], adding: focus.block, removing: []))
    }
}

nonisolated private extension PlanEdit.Operation {
    // Puts a task into the session: a new one placed there (or anywhere unsaid), a move there, or a start.
    var joinsSession: Bool {
        switch op {
        case .add: placement == .session || (placement == nil && when == nil)
        case .update: placement == .session
        case .start: true
        case .complete, .drop: false
        }
    }
}

nonisolated extension String {
    // Trimmed, or nil if nothing is left.
    var trimmedNonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // "tomorrow" → "Tomorrow", for a label that starts a line.
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
