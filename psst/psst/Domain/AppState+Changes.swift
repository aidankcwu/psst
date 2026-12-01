//
//  AppState+Changes.swift
//  psst
//

import Foundation

// Every change to the plan, as a pure transform. AppStore calls these (and saves);
// the planner applies its edits through them, so the invariants live in one place.
nonisolated extension AppState {
    // MARK: - Tasks

    // A new task, where its placement says. Session tasks go to the end of the order.
    mutating func add(_ task: Commitment, now: Date) {
        commitments[task.id] = task
        if task.placement == .session, !task.isFinished { joinSession(task.id, now: now) }
    }

    // Content edits (title, details, estimate…). Use `place` and `finish` for placement and status.
    mutating func edit(_ id: UUID, now: Date, _ change: (inout Commitment) -> Void) {
        guard var task = commitments[id] else { return }
        change(&task)
        task.updatedAt = now
        commitments[id] = task
    }

    // Moves a task, keeping the session order in sync. An active task that leaves the
    // session goes back to open, and the next one starts. A new reminder time can fire again.
    mutating func place(_ id: UUID, _ placement: Placement, now: Date) {
        guard let task = commitments[id] else { return }
        let wasActive = task.status == .active
        if placement == .session {
            if !task.isFinished { joinSession(id, now: now) }
        } else {
            session?.taskIDs.removeAll { $0 == id }
            if wasActive { commitments[id]?.status = .open }
        }
        commitments[id]?.placement = placement
        commitments[id]?.updatedAt = now
        if task.placement.schedule?.reminderDate != placement.schedule?.reminderDate { rearm(id, [.reminder]) }
        if wasActive && commitments[id]?.status != .active { autoStart(now: now) }
    }

    // Makes this the one task you're doing now. It joins the session if it isn't in it,
    // and whatever was active goes back to open, keeping its place in the order.
    mutating func start(_ id: UUID, now: Date) {
        guard let task = commitments[id], !task.isFinished, task.status != .active else { return }
        if task.placement != .session { place(id, .session, now: now) }
        if let current = currentTask, current.id != id { commitments[current.id]?.status = .open }
        commitments[id]?.status = .active
        if task.startedAt == nil { commitments[id]?.startedAt = now }
        commitments[id]?.updatedAt = now
    }

    // Gone entirely, as if it had never been added (a proposed task you removed in the preview).
    mutating func delete(_ id: UUID, now: Date) {
        guard let task = commitments.removeValue(forKey: id) else { return }
        session?.taskIDs.removeAll { $0 == id }
        if task.status == .active { autoStart(now: now) }
    }

    // A new estimate means new check-in and overdue times, and maybe a new budget.
    mutating func setEstimate(_ id: UUID, _ estimate: TimeInterval?, now: Date) {
        guard let task = commitments[id], task.estimate != estimate else { return }
        edit(id, now: now) { $0.estimate = estimate }
        rearm(id, [.checkIn, .overdue, .derail])
        rearmBudget()
    }

    mutating func setDeadline(_ id: UUID, _ deadline: Date?, now: Date) {
        guard let task = commitments[id], task.deadline != deadline else { return }
        edit(id, now: now) { $0.deadline = deadline }
        rearm(id, [.deadlineSoon, .deadlinePassed])
    }

    // The full list of sub-items. A step whose title matches an existing one (ignoring case and
    // surrounding whitespace) keeps its id and done state, so re-saying a list never unchecks it.
    mutating func replaceSteps(_ id: UUID, with titles: [String], now: Date) {
        guard let task = commitments[id] else { return }
        var unmatched = task.steps
        let steps = titles.compactMap { title -> Step? in
            let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            if let index = unmatched.firstIndex(where: { Step.matches($0.title, title) }) {
                var step = unmatched.remove(at: index)
                step.title = title
                return step
            }
            return Step(id: UUID(), title: title)
        }
        guard steps != task.steps else { return }
        edit(id, now: now) { $0.steps = steps }
    }

    // Done or dropped. Finished tasks leave the session order; their placement stays as history.
    mutating func finish(_ id: UUID, as status: Commitment.Status, now: Date) {
        guard var task = commitments[id] else { return }
        let wasActive = task.status == .active
        task.status = status
        task.completedAt = now
        task.updatedAt = now
        commitments[id] = task

        if let index = session?.taskIDs.firstIndex(of: id) {
            session?.taskIDs.remove(at: index)
            if session?.taskIDs.isEmpty == true { session?.endedAt = now }   // nothing left: this block is over
        }
        if wasActive { autoStart(now: now) }
    }

    mutating func complete(_ id: UUID, now: Date) {
        finish(id, as: .done, now: now)
    }

    // "Later": out of the session (or schedule) into the undated Later list.
    mutating func moveToLater(_ id: UUID, now: Date) {
        place(id, .later, now: now)
    }

    // "Snooze 15": the reminder comes back in `seconds`.
    mutating func snooze(_ id: UUID, by seconds: TimeInterval, now: Date) {
        guard commitments[id] != nil else { return }
        place(id, .scheduled(.at(now.addingTimeInterval(seconds))), now: now)
        rearm(id, [.reminder])
    }

    // "+15 min": more time, and the task's time-based nudges can fire again.
    mutating func extend(_ id: UUID, by seconds: TimeInterval) {
        guard let task = commitments[id] else { return }
        commitments[id]?.estimate = max(task.estimate ?? 0, task.activeTime) + seconds
        rearm(id, [.checkIn, .overdue, .derail, .drift])
        rearmBudget()
    }

    // Called every tick while you're present.
    mutating func addActiveTime(_ seconds: TimeInterval) {
        guard let id = currentTask?.id else { return }
        commitments[id]?.activeTime += seconds
    }

    // Auto-start: if nothing is active, the next open task in plan order becomes active.
    mutating func autoStart(now: Date) {
        guard currentTask == nil, let next = upNext.first else { return }
        commitments[next.id]?.status = .active
        commitments[next.id]?.startedAt = now
    }

    // MARK: - Direct edits (the popover, no AI)

    // A new task at the end of the session (a fresh one if it's over), started if nothing is active.
    // Returns its id, or nil for a blank title.
    @discardableResult
    mutating func addTask(titled title: String, now: Date) -> UUID? {
        guard let title = title.trimmedNonEmpty else { return nil }
        let task = Commitment(id: UUID(), title: title, placement: .session, createdAt: now, updatedAt: now)
        add(task, now: now)
        autoStart(now: now)
        return task.id
    }

    // A task from Today, Scheduled or Later joins the end of the session (a fresh one if it's over),
    // and starts if nothing is active.
    mutating func addToSession(_ id: UUID, now: Date) {
        guard let task = commitments[id], !task.isFinished else { return }
        place(id, .session, now: now)
        autoStart(now: now)
        if task.estimate != nil { rearmBudget() }
    }

    // "Tomorrow": a day item for the logical tomorrow, so at 00:30 it's the day after you sleep.
    mutating func deferToTomorrow(_ id: UUID, now: Date, calendar: Calendar) {
        guard let task = commitments[id], !task.isFinished else { return }
        let tomorrow = calendar.logicalTomorrow(now: now, dayStartHour: settings.dayStartHour)
        place(id, .scheduled(.day(tomorrow)), now: now)
    }

    // Moves a session task to `index` in the session order (clamped). Any task can move, the active
    // one included, and it stays active: order is priority for what comes next.
    mutating func moveInSession(_ id: UUID, to index: Int) {
        guard var order = session?.taskIDs, let from = order.firstIndex(of: id) else { return }
        order.remove(at: from)
        order.insert(id, at: index.clamped(to: 0...order.count))
        if order != session?.taskIDs { session?.taskIDs = order }
    }

    mutating func moveToTop(_ id: UUID) {
        moveInSession(id, to: 0)
    }

    // Moves an open session task to `position` among the tasks that come next (`upNext`, what the
    // popover lists under the current task). Wherever the active task sits in the order, it stays put.
    mutating func moveUpNext(_ id: UUID, to position: Int) {
        guard commitments[id]?.status == .open, let order = session?.taskIDs, order.contains(id) else { return }
        let others = upNext.map(\.id).filter { $0 != id }
        let position = position.clamped(to: 0...others.count)
        guard upNext.firstIndex(where: { $0.id == id }) != position else { return }
        let rest = order.filter { $0 != id }
        let index = position < others.count ? rest.firstIndex(of: others[position]) ?? rest.count : rest.count
        moveInSession(id, to: index)
    }

    // A new name. Blank names are ignored, so a cleared field never leaves a task without one.
    mutating func rename(_ id: UUID, to title: String, now: Date) {
        guard let title = title.trimmedNonEmpty, commitments[id].map({ $0.title != title }) == true else { return }
        edit(id, now: now) { $0.title = title }
    }

    // The description; blank removes it.
    mutating func setDetails(_ id: UUID, _ details: String?, now: Date) {
        let details = details?.trimmedNonEmpty
        guard commitments[id].map({ $0.details != details }) == true else { return }
        edit(id, now: now) { $0.details = details }
    }

    // How strictly psst holds you to this task; nil goes back to the global defaults.
    mutating func setFocus(_ id: UUID, _ focus: FocusPolicy?, now: Date) {
        var focus = focus
        if let scope = focus?.scope { focus?.scope = scope.trimmedNonEmpty }
        guard commitments[id].map({ $0.focus != focus }) == true else { return }
        edit(id, now: now) { $0.focus = focus }
    }

    // This site or app counts as on task for this task: "It's for this task" on the shield, or an entry
    // added in its details. A task that follows the defaults gets its own focus, in the default mode,
    // so the entry has somewhere to live. Entries are stored as they're matched (lowercase, a pasted
    // address as its site) and never twice.
    mutating func allowForFocus(_ id: UUID, _ entry: String, now: Date) {
        guard let task = commitments[id] else { return }
        let entry = FocusEvaluator.normalizedKeyword(entry)
        guard !entry.isEmpty else { return }
        var focus = FocusPolicy.effective(for: task, settings: settings)
        focus.allow = UserSettings.keywords(focus.allow, adding: [entry], removing: [])
        setFocus(id, focus, now: now)
    }

    // Takes an entry off one of the task's focus lists.
    mutating func removeFromFocus(_ id: UUID, _ entry: String, list: FocusPolicy.List, now: Date) {
        guard var focus = commitments[id]?.focus else { return }
        focus[list] = UserSettings.keywords(focus[list], adding: [], removing: [entry])
        setFocus(id, focus, now: now)
    }

    // MARK: Sub-items

    // A new sub-item at the end. Returns its id, or nil for a blank title.
    @discardableResult
    mutating func addStep(to id: UUID, titled title: String, now: Date) -> UUID? {
        guard commitments[id] != nil, let title = title.trimmedNonEmpty else { return nil }
        let step = Step(id: UUID(), title: title)
        edit(id, now: now) { $0.steps.append(step) }
        return step.id
    }

    // Blank names are ignored; removing a sub-item is its own change.
    mutating func renameStep(_ step: UUID, of id: UUID, to title: String, now: Date) {
        guard let title = title.trimmedNonEmpty,
              let index = commitments[id]?.steps.firstIndex(where: { $0.id == step }),
              commitments[id]?.steps[index].title != title else { return }
        edit(id, now: now) { $0.steps[index].title = title }
    }

    mutating func toggleStep(_ step: UUID, of id: UUID, now: Date) {
        guard let index = commitments[id]?.steps.firstIndex(where: { $0.id == step }) else { return }
        edit(id, now: now) { $0.steps[index].isDone.toggle() }
    }

    mutating func removeStep(_ step: UUID, of id: UUID, now: Date) {
        guard commitments[id]?.steps.contains(where: { $0.id == step }) == true else { return }
        edit(id, now: now) { $0.steps.removeAll { $0.id == step } }
    }

    // MARK: - Nudges

    // A nudge fired: it (and the weaker ones it makes pointless) never repeats.
    mutating func recordFired(_ nudge: Nudge, now: Date) {
        firedNudges.formUnion(nudge.firedIDs)
        // A plain reminder is done once you've been told.
        if nudge.kind == .reminder, commitments[nudge.subjectID]?.followUp == FollowUp.none {
            complete(nudge.subjectID, now: now)
        }
    }

    mutating func rearm(_ id: UUID, _ kinds: [Nudge.Kind]) {
        for kind in kinds { firedNudges.remove(Nudge.id(kind, id)) }
    }

    // The plan changed, so "your plan runs over" can be re-checked.
    mutating func rearmBudget() {
        if let session { firedNudges.remove(Nudge.id(.budget, session.id)) }
    }

    // MARK: - Session

    // A session that can take tasks: the current one, or a fresh one if it's missing or over.
    mutating func ensureLiveSession(now: Date) {
        if session.map({ $0.isOver(now: now) }) ?? true { startFreshSession(now: now) }
    }

    // The block's boundary ("before I sleep"). Starts a fresh session if the current one is over.
    mutating func setSessionEnd(_ end: Date, now: Date) {
        ensureLiveSession(now: now)
        guard session?.endsAt != end else { return }
        session?.endsAt = end
        rearmBudget()
    }

    // Reorders the session: these first, in this order, then every other session task in its
    // previous order. Ids that aren't in the session are ignored. The active task stays active;
    // order is priority for what comes next.
    mutating func setSessionOrder(_ ids: [UUID]) {
        guard let current = session?.taskIDs else { return }
        let members = Set(current)
        var seen = Set<UUID>()
        let listed = ids.filter { members.contains($0) && seen.insert($0).inserted }
        let order = listed + current.filter { !seen.contains($0) }
        if order != current { session?.taskIDs = order }
    }

    // Appends a task to the session order, starting a fresh session if the current one is over.
    private mutating func joinSession(_ id: UUID, now: Date) {
        if session?.taskIDs.contains(id) == true { return }
        ensureLiveSession(now: now)
        session?.taskIDs.append(id)
    }

    // Whatever is left of the old session goes to Later (leftovers never vanish), and a new one begins.
    private mutating func startFreshSession(now: Date) {
        for id in session?.taskIDs ?? [] {
            commitments[id]?.placement = .later
            if commitments[id]?.status == .active { commitments[id]?.status = .open }
            commitments[id]?.updatedAt = now
        }
        session = Session(id: UUID(), startedAt: now)
    }
}
