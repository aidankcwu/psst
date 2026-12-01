//
//  RebaseTests.swift
//  psstTests
//

import Foundation
import Testing
@testable import psst

// A proposal sits in the preview (or an undo waits in its toast) while the app keeps running.
struct RebaseTests {
    @Test func workedTimeDuringThePreviewSurvivesTheCommit() throws {
        let (snapshot, proposed) = try Scenario.afterSecond()
        var live = snapshot
        live.addActiveTime(minutes(4))   // two ticks' worth, while you read the preview

        let merged = proposed.rebased(onto: live, from: snapshot, now: Scenario.secondAt + 60)
        #expect(merged.task("COMP 215")?.activeTime == minutes(3 + 4))
        #expect(merged.sessionTasks.map(\.id) == proposed.sessionTasks.map(\.id))
        #expect(merged.task("UI/UX")?.placement == proposed.task("UI/UX")?.placement)
        #expect(merged.invariantViolations.isEmpty)
    }

    @Test func aTaskFinishedDuringThePreviewStaysDone() throws {
        let a = makeTask("A", status: .active), b = makeTask("B"), c = makeTask("C")
        let snapshot = makeState(session: [a, b, c])
        var edit = PlanEdit(operations: [.update(b.id, estimate: 15)])
        edit.sessionOrder = [c.id.uuidString, a.id.uuidString, b.id.uuidString]
        let proposed = PlanReducer.apply(edit, to: snapshot, now: now, calendar: utc).state

        var live = snapshot
        live.complete(a.id, now: now + 30)   // "Done" on a nudge, while the preview is up

        let merged = proposed.rebased(onto: live, from: snapshot, now: now + 60)
        #expect(merged.commitments[a.id]?.status == .done)
        #expect(merged.commitments[a.id]?.completedAt == now + 30)
        #expect(merged.sessionTasks.map(\.title) == ["C", "B"])
        #expect(merged.currentTask?.title == "C")   // the next in the plan you approved
        #expect(merged.commitments[b.id]?.estimate == minutes(15))
        #expect(merged.invariantViolations.isEmpty)
    }

    @Test func undoKeepsWorkedTime() throws {
        let (before, after) = try Scenario.afterSecond()
        var live = after
        live.addActiveTime(minutes(2))

        let undone = before.rebased(onto: live, from: after, now: Scenario.secondAt + 120)
        #expect(undone.sessionTasks.map(\.id) == before.sessionTasks.map(\.id))   // UI/UX is back
        #expect(undone.task("startup")?.estimate == nil)
        #expect(undone.task("COMP 215")?.activeTime == minutes(3 + 2))
        #expect(undone.invariantViolations.isEmpty)
    }

    @Test func firedNudgesKeepBothSidesChanges() {
        let a = makeTask("A", status: .active, estimate: minutes(10)), b = makeTask("B")
        var snapshot = makeState(session: [a, b], endsAt: now + minutes(30))
        let budget = Nudge.id(.budget, snapshot.session!.id)
        snapshot.firedNudges = [budget, Nudge.id(.overdue, a.id)]

        var proposed = snapshot
        proposed.rearmBudget()                       // the edit re-armed the budget nudge
        var live = snapshot
        live.rearm(a.id, [.overdue])                 // "+15 min" re-armed overdue
        live.firedNudges.insert(Nudge.id(.drift, a.id))   // and drift fired

        let merged = proposed.rebased(onto: live, from: snapshot, now: now)
        #expect(merged.firedNudges == [Nudge.id(.drift, a.id)])
    }

    @Test func tasksCreatedLiveAreKept() {
        let a = makeTask("A", status: .active)
        let snapshot = makeState(session: [a])
        let proposed = PlanReducer.apply(PlanEdit(operations: [.add("new-1", "Proposed")]), to: snapshot,
                                         now: now, calendar: utc).state
        var live = snapshot
        live.add(makeTask("Typed in the popover"), now: now)
        live.add(makeTask("Someday", placement: .later), now: now)

        let merged = proposed.rebased(onto: live, from: snapshot, now: now)
        #expect(merged.sessionTasks.map(\.title) == ["A", "Proposed", "Typed in the popover"])
        #expect(merged.later.map(\.title) == ["Someday"])
        #expect(merged.invariantViolations.isEmpty)
    }

    @Test func planFieldsTakeLiveValuesTheProposalLeftAlone() {
        let a = makeTask("Draft", status: .active, estimate: minutes(10)), b = makeTask("B")
        let snapshot = makeState(session: [a, b])
        var proposed = snapshot
        proposed.setEstimate(a.id, minutes(20), now: now)
        proposed.settings.graceMinutes = 10

        var live = snapshot
        live.edit(a.id, now: now) { $0.title = "Draft v2" }
        live.extend(a.id, by: minutes(15))
        live.moveToLater(b.id, now: now)
        live.settings.gapMinutes = 3

        let merged = proposed.rebased(onto: live, from: snapshot, now: now)
        #expect(merged.commitments[a.id]?.title == "Draft v2")
        #expect(merged.commitments[a.id]?.estimate == minutes(20))   // both changed it: the proposal wins
        #expect(merged.later.map(\.id) == [b.id])
        #expect(merged.settings.graceMinutes == 10)
        #expect(merged.settings.gapMinutes == 3)
        #expect(merged.invariantViolations.isEmpty)
    }

    @Test func nothingLiveMeansTheProposalAsIs() throws {
        let (snapshot, proposed) = try Scenario.afterSecond()
        #expect(proposed.rebased(onto: snapshot, from: snapshot, now: Scenario.secondAt) == proposed)
    }
}
