//
//  NudgeRulesTests.swift
//  psstTests
//

import Foundation
import Testing
@testable import psst

struct NudgeRulesTests {
    func due(_ state: AppState, offTask: TimeInterval = 0, distraction: String? = nil) -> [Nudge] {
        NudgeRules.due(in: state, now: now, offTaskFor: offTask, distraction: distraction)
    }

    func kinds(_ state: AppState, offTask: TimeInterval = 0) -> Set<Nudge.Kind> {
        Set(due(state, offTask: offTask).map(\.kind))
    }

    // MARK: - The current task

    @Test func checkInWhenTheEstimateRunsOut() {
        let before = makeTask("Essay", status: .active, estimate: minutes(30), activeTime: minutes(29))
        #expect(kinds(makeState(session: [before])).isEmpty)

        let atEstimate = makeTask("Essay", status: .active, estimate: minutes(30), activeTime: minutes(30))
        let nudges = due(makeState(session: [atEstimate]))
        #expect(nudges == [Nudge(kind: .checkIn, subjectID: atEstimate.id, fact: "Your 30 min for Essay are up",
                                 question: "Need more time?")])
    }

    @Test func overdueAfterTheGrace() {
        let justBefore = makeTask("Essay", status: .active, estimate: minutes(30), activeTime: minutes(34))
        #expect(kinds(makeState(session: [justBefore])) == [.checkIn])

        let over = makeTask("Essay", status: .active, estimate: minutes(30), activeTime: minutes(35))
        let state = makeState(session: [over])
        #expect(kinds(state) == [.checkIn, .overdue])
        let next = NudgeRules.next(in: state, now: now, offTaskFor: 0, distraction: nil, lastNudgeAt: nil)
        #expect(next?.kind == .overdue)
        #expect(next?.fact == "5 min past your 30 min")
        #expect(next?.question == "More time for Essay?")
    }

    @Test func graceComesFromSettings() {
        var settings = UserSettings.defaults
        settings.graceMinutes = 10
        let over = makeTask("Essay", status: .active, estimate: minutes(30), activeTime: minutes(35))
        #expect(kinds(makeState(session: [over], settings: settings)) == [.checkIn])
    }

    @Test func derailWhenOverAndOffTask() throws {
        let over = makeTask("Essay", status: .active, estimate: minutes(30), activeTime: minutes(36))
        let next = makeTask("Reading")
        let state = makeState(session: [over, next], endsAt: date("2026-11-11T23:00:00Z"))

        #expect(!kinds(state, offTask: minutes(4)).contains(.derail))
        let nudges = due(state, offTask: minutes(5), distraction: "Instagram")
        let derail = try #require(nudges.first { $0.kind == .derail })
        #expect(derail.fact == "6 min over, and you're on Instagram")
        #expect(derail.question == "Move on to Reading?")
        #expect(!nudges.contains { $0.kind == .drift }, "over time, derail says it")

        // Nothing left after it: wrap this one up.
        let alone = makeState(session: [over])
        #expect(due(alone, offTask: minutes(5)).first { $0.kind == .derail }?.question == "Wrap up Essay?")
    }

    @Test func driftWithoutAnEstimate() {
        let open = makeTask("Essay", status: .active)
        let state = makeState(session: [open])
        #expect(kinds(state, offTask: minutes(4)).isEmpty)
        #expect(due(state, offTask: minutes(5), distraction: "Reddit")
                == [Nudge(kind: .drift, subjectID: open.id, fact: "5 min on Reddit", question: "Still on Essay?")])
        #expect(due(state, offTask: minutes(6)).first?.fact == "6 min off task")
    }

    // Off task before the time is up counts too, not only on tasks without an estimate.
    @Test func driftWithTimeLeft() {
        let underway = makeTask("Essay", status: .active, estimate: minutes(30), activeTime: minutes(10))
        #expect(kinds(makeState(session: [underway]), offTask: minutes(5)) == [.drift])
        // Just over, inside the grace: still drift (and the check-in).
        let justOver = makeTask("Essay", status: .active, estimate: minutes(30), activeTime: minutes(32))
        #expect(kinds(makeState(session: [justOver]), offTask: minutes(5)) == [.checkIn, .drift])
    }

    // A break holds everything about the current task and the plan's budget, but not reminders.
    @Test func aBreakHoldsTheCurrentTasksNudges() {
        let over = makeTask("Essay", status: .active, estimate: minutes(30), activeTime: minutes(40))
        let call = makeTask("Call home", placement: .scheduled(.at(now - minutes(1))))
        let state = makeState(session: [over, makeTask("Reading", estimate: minutes(20))], others: [call],
                              endsAt: now + minutes(5))
        #expect(Set(due(state, offTask: minutes(10)).map(\.kind)) == [.checkIn, .overdue, .derail, .budget, .reminder])
        #expect(NudgeRules.due(in: state, now: now, offTaskFor: minutes(10), distraction: nil, onBreak: true).map(\.kind)
                == [.reminder])
    }

    // MARK: - The session

    @Test func budgetWhenWaitingTasksWontFitBeforeTheSessionEnd() {
        let active = makeTask("Essay", status: .active, estimate: minutes(30))
        let unknown = makeTask("No estimate")   // counts as zero, so it's past the end only if the essay is
        let tight = makeState(session: [active, unknown], endsAt: now + minutes(20))
        let budget = due(tight).first { $0.kind == .budget }
        #expect(budget?.subjectID == tight.session?.id)
        #expect(budget?.fact == "No estimate won't fit before \(NudgeRules.time(now + minutes(20)))")
        #expect(budget?.question == "Drop it or move it?")

        // Only the tasks that spill are counted: Reading fits, the two after it don't.
        let reading = makeTask("Reading", estimate: minutes(10))
        let several = makeState(session: [active, reading, makeTask("Notes", estimate: minutes(10)),
                                          makeTask("Email", estimate: minutes(5))], endsAt: now + minutes(45))
        let many = due(several).first { $0.kind == .budget }
        #expect(many?.fact == "2 tasks won't fit before \(NudgeRules.time(now + minutes(45)))")
        #expect(many?.question == "Drop or move some?")

        let roomy = makeState(session: [active, unknown], endsAt: now + minutes(40))
        #expect(!kinds(roomy).contains(.budget))

        let ended = makeState(session: [active], endsAt: now - minutes(1))
        #expect(!kinds(ended).contains(.budget))
    }

    // A lone task running past the end has nothing to drop: that's overdue's to say.
    @Test func noBudgetForALoneTaskRunningPastTheEnd() {
        let studying = makeTask("Study cache", status: .active, estimate: minutes(90), activeTime: minutes(84))
        let state = makeState(session: [studying], endsAt: now + minutes(1))
        #expect(!kinds(state).contains(.budget))
    }

    @Test func noBudgetWithoutACurrentTask() {
        let open = makeTask("Essay", estimate: minutes(30))
        #expect(kinds(makeState(session: [open], endsAt: now + minutes(5))).isEmpty)
    }

    // MARK: - Reminders and deadlines

    @Test func reminderOnceItsTimeComes() {
        let soon = makeTask("Call home", placement: .scheduled(.at(now + minutes(1))))
        #expect(kinds(makeState(others: [soon])).isEmpty)

        let due = makeTask("Call home", placement: .scheduled(.at(now - minutes(10))))
        #expect(self.due(makeState(others: [due])) == [Nudge(kind: .reminder, subjectID: due.id, question: "Call home")])
    }

    @Test func missedRemindersStillFireLate() {
        let late = makeTask("Call home", placement: .scheduled(.at(now - minutes(61))))
        #expect(due(makeState(others: [late])).first?.message
                == "Missed earlier (\(NudgeRules.time(now - minutes(61)))). Call home")

        let windowPassed = makeTask("Backup", placement: .scheduled(.whenBack(from: now - minutes(30), until: now - minutes(5))))
        #expect(due(makeState(others: [windowPassed])).first?.message.hasPrefix("Missed earlier") == true)

        let inWindow = makeTask("Backup", placement: .scheduled(.whenBack(from: now - minutes(30), until: now + minutes(30))))
        #expect(due(makeState(others: [inWindow])).first?.message == "Backup")
    }

    @Test func dayItemsNeverRemind() {
        let today = makeTask("Tidy notes", placement: .scheduled(.day(utc.startOfDay(for: now))))
        let state = makeState(others: [today])
        #expect(kinds(state).isEmpty)
        #expect(!state.hasAnythingToWatch)
    }

    @Test func deadlineSoonAndPassed() {
        let soon = makeTask("Submit form", placement: .later, deadline: now + minutes(20))
        let passed = makeTask("Pay bill", placement: .later, deadline: now - minutes(1))
        let far = makeTask("Renew passport", placement: .later, deadline: now + minutes(120))
        let finished = makeTask("Done already", status: .done, placement: .later, deadline: now - minutes(1))
        let nudges = due(makeState(others: [soon, passed, far, finished]))

        #expect(nudges.count == 2)
        #expect(nudges.contains { $0.kind == .deadlineSoon && $0.subjectID == soon.id
            && $0.fact == "20 min left" && $0.question == "Submit form is due at \(NudgeRules.time(now + minutes(20)))" })
        #expect(nudges.contains { $0.kind == .deadlinePassed && $0.subjectID == passed.id })
    }

    // MARK: - Which one fires

    @Test func firedNudgesNeverRepeat() {
        let atEstimate = makeTask("Essay", status: .active, estimate: minutes(30), activeTime: minutes(30))
        var state = makeState(session: [atEstimate])
        state.firedNudges = [Nudge.id(.checkIn, atEstimate.id)]
        #expect(NudgeRules.next(in: state, now: now, offTaskFor: 0, distraction: nil, lastNudgeAt: nil) == nil)
    }

    @Test func gapHoldsEverythingButDerail() {
        let over = makeTask("Essay", status: .active, estimate: minutes(30), activeTime: minutes(40))
        let state = makeState(session: [over])
        let recently = now - minutes(2)

        #expect(NudgeRules.next(in: state, now: now, offTaskFor: 0, distraction: nil, lastNudgeAt: recently) == nil)
        #expect(NudgeRules.next(in: state, now: now, offTaskFor: minutes(5), distraction: nil, lastNudgeAt: recently)?.kind == .derail)
        #expect(NudgeRules.next(in: state, now: now, offTaskFor: 0, distraction: nil, lastNudgeAt: now - minutes(5))?.kind == .overdue)
    }

    @Test func firingMarksWhatItSupersedes() {
        let over = makeTask("Essay", status: .active, estimate: minutes(30), activeTime: minutes(40))
        var state = makeState(session: [over])
        state.recordFired(Nudge(kind: .derail, subjectID: over.id, question: ""), now: now)
        #expect(state.firedNudges == [Nudge.id(.derail, over.id), Nudge.id(.overdue, over.id), Nudge.id(.checkIn, over.id),
                                      Nudge.id(.drift, over.id)])
        #expect(NudgeRules.next(in: state, now: now, offTaskFor: minutes(10), distraction: nil, lastNudgeAt: nil) == nil)
    }

    @Test func moreTimeRearmsTheTasksNudges() {
        let over = makeTask("Essay", status: .active, estimate: minutes(30), activeTime: minutes(40))
        var state = makeState(session: [over, makeTask("Reading", estimate: minutes(20))], endsAt: now + minutes(5))
        state.recordFired(Nudge(kind: .overdue, subjectID: over.id, question: ""), now: now)
        state.firedNudges.insert(Nudge.id(.budget, state.session!.id))

        state.extend(over.id, by: minutes(15))
        #expect(state.commitments[over.id]?.estimate == minutes(55))   // max(estimate, worked) + 15
        #expect(state.firedNudges.isEmpty)
        #expect(NudgeRules.next(in: state, now: now, offTaskFor: 0, distraction: nil, lastNudgeAt: nil)?.kind == .budget)
    }

    @Test func plainRemindersAreDoneOnceTold() {
        let plain = makeTask("Stretch", placement: .scheduled(.at(now)), followUp: .none)
        let mustAct = makeTask("Email Sam", placement: .scheduled(.at(now)), followUp: .once)
        var state = makeState(others: [plain, mustAct])

        state.recordFired(Nudge(kind: .reminder, subjectID: plain.id, question: ""), now: now)
        state.recordFired(Nudge(kind: .reminder, subjectID: mustAct.id, question: ""), now: now)
        #expect(state.commitments[plain.id]?.status == .done)
        #expect(state.commitments[mustAct.id]?.status == .open)
        #expect(state.invariantViolations.isEmpty)
    }
}
