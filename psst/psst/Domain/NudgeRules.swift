//
//  NudgeRules.swift
//  psst
//

import Foundation

// Which nudges are due, which one fires, and what each one asks. Pure: reads the state, changes
// nothing. NudgeEngine supplies what only the Mac knows: presence, whether you're on a break, and
// from FocusMonitor how long you've been off task (since your last answer) and on what.
nonisolated enum NudgeRules {
    // Everything that *could* fire right now, fired or not.
    static func due(in state: AppState, now: Date, offTaskFor offTask: TimeInterval,
                    distraction: String?, onBreak: Bool = false) -> [Nudge] {
        let settings = state.settings
        var due: [Nudge] = []

        // A break holds everything about the current task, and the plan's budget with it.
        if let task = state.currentTask, !onBreak {
            // On a strict task, being off task is the shield's job (ShieldRules), not a nudge's.
            let drifted = FocusPolicy.effective(for: task, settings: settings).mode == .relaxed
                && offTask >= settings.drift
            let offWhere = distraction.map { "you're on \($0)" } ?? "you're off task"
            let over = task.estimate.map { task.activeTime - $0 }
            if let estimate = task.estimate, let over, over >= 0 {
                due.append(Nudge(kind: .checkIn, subjectID: task.id,
                                 fact: "Your \(minutes(estimate)) min for \(task.title) are up",
                                 question: "Need more time?"))
                if over >= settings.grace {
                    due.append(Nudge(kind: .overdue, subjectID: task.id,
                                     fact: "\(minutes(over)) min past your \(minutes(estimate)) min",
                                     question: "More time for \(task.title)?"))
                    if drifted {
                        let question = state.upNext.first.map { "Move on to \($0.title)?" } ?? "Wrap up \(task.title)?"
                        due.append(Nudge(kind: .derail, subjectID: task.id,
                                         fact: "\(minutes(over)) min over, and \(offWhere)",
                                         question: question))
                    }
                }
            }
            // Off task before the time is up (or with no estimate at all). Once it's over, derail says it.
            if drifted, (over ?? 0) < settings.grace {
                due.append(Nudge(kind: .drift, subjectID: task.id,
                                 fact: distraction.map { "\(minutes(offTask)) min on \($0)" } ?? "\(minutes(offTask)) min off task",
                                 question: "Still on \(task.title)?"))
            }
        }

        // The tasks waiting after this one that won't fit before the session's end. The current task
        // running long on its own is overdue's to say: with nothing waiting, there's nothing to drop.
        if !onBreak, let session = state.session, let end = session.endsAt, end > now, state.currentTask != nil {
            let wontFit = state.tasksPast(end, now: now)
            if !wontFit.isEmpty {
                let fact = wontFit.count == 1 ? "\(wontFit[0].title) won't fit before \(time(end))"
                                              : "\(wontFit.count) tasks won't fit before \(time(end))"
                due.append(Nudge(kind: .budget, subjectID: session.id, fact: fact,
                                 question: wontFit.count == 1 ? "Drop it or move it?" : "Drop or move some?"))
            }
        }

        for task in state.scheduled {
            guard let schedule = task.placement.schedule, let start = schedule.reminderDate, now >= start else { continue }
            // Missed the window entirely (never back at the Mac)? Still fire, just late.
            let missed = (schedule.windowEnd.map { now > $0 } ?? false) || now.timeIntervalSince(start) > 3600
            due.append(Nudge(kind: .reminder, subjectID: task.id,
                             fact: missed ? "Missed earlier (\(time(start)))" : nil, question: task.title))
        }

        for task in state.unfinished {
            guard let deadline = task.deadline else { continue }
            let left = deadline.timeIntervalSince(now)
            if left <= 0 {
                due.append(Nudge(kind: .deadlinePassed, subjectID: task.id,
                                 fact: "Due at \(time(deadline))", question: "Done with \(task.title)?"))
            } else if left <= 30 * 60 {
                due.append(Nudge(kind: .deadlineSoon, subjectID: task.id,
                                 fact: "\(minutes(left)) min left", question: "\(task.title) is due at \(time(deadline))"))
            }
        }

        return due
    }

    // The one nudge to fire this tick, if any: never fired before, the highest priority,
    // and at least `gap` after the last one (derail ignores the gap).
    static func next(in state: AppState, now: Date, offTaskFor offTask: TimeInterval,
                     distraction: String?, lastNudgeAt: Date?, onBreak: Bool = false) -> Nudge? {
        let candidates = due(in: state, now: now, offTaskFor: offTask, distraction: distraction, onBreak: onBreak)
            .filter { !state.firedNudges.contains($0.id) }
        guard let best = candidates.max(by: { $0.kind.priority < $1.kind.priority }) else { return nil }

        let gapPassed = lastNudgeAt.map { now.timeIntervalSince($0) >= state.settings.gap } ?? true
        return gapPassed || best.kind == .derail ? best : nil
    }

    // MARK: - What each one asks

    // The answers, by how likely each is in that situation (DESIGN §6.3). `distraction` is what you're
    // off task on, if psst knows: only then can it count for the task.
    static func prompt(for nudge: Nudge, in state: AppState, distraction: String?) -> NudgePrompt {
        let id = nudge.subjectID
        switch nudge.kind {
        case .drift:
            return NudgePrompt(yes: .backToIt, no: distraction != nil ? .forThisTask : .takeABreak,
                               more: [.takeABreak, .anotherTask(besides: id, in: state), .blockForSimilar(distraction),
                                      .doneWithIt, .moveIt],
                               close: .backToIt)
        case .derail:
            let done = NudgeAnswer(choice: .done, label: state.upNext.isEmpty ? "Done" : "Done, start next")
            return NudgePrompt(yes: done, no: .moreTime(15),
                               more: [.backToIt, .takeABreak, .anotherTask(besides: id, in: state),
                                      .blockForSimilar(distraction), .moveIt],
                               close: .backToIt)
        case .overdue:
            return NudgePrompt(yes: .moreTime(15), no: .iAmDone, more: [.anotherAmount, .takeABreak, .moveIt])
        case .deadlinePassed:
            return NudgePrompt(yes: NudgeAnswer(choice: .done, label: "Done"),
                               no: NudgeAnswer(choice: .dismiss, label: "Not yet"), more: [.moveIt])
        case .budget:
            return NudgePrompt(yes: .gotIt)
        case .checkIn, .reminder, .deadlineSoon:
            let answers = notificationAnswers(for: nudge.kind)
            return NudgePrompt(yes: answers[0], no: answers.dropFirst().first)
        }
    }

    // The buttons on a notification, which are set per kind when psst starts: yes, then no.
    static func notificationAnswers(for kind: Nudge.Kind) -> [NudgeAnswer] {
        switch kind {
        case .checkIn: [.moreTime(15), .iAmDone]
        case .reminder: [NudgeAnswer(choice: .done, label: "Done"), NudgeAnswer(choice: .snooze(minutes: 15), label: "Snooze 15 min")]
        case .deadlineSoon: [NudgeAnswer(choice: .done, label: "Done"), .gotIt]
        default: []
        }
    }

    static func minutes(_ seconds: TimeInterval) -> Int {
        max(1, Int((seconds / 60).rounded()))
    }

    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}
