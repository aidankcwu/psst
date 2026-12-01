//
//  AppStoreTests.swift
//  psstTests
//

import Foundation
import Testing
@testable import psst

@MainActor
struct AppStoreTests {
    let first = makeTask("First", status: .active, estimate: minutes(20))
    let second = makeTask("Second")

    func makeStore() -> (AppStore, InMemoryPersistence) {
        let persistence = InMemoryPersistence(makeState(session: [first, second], endsAt: now + minutes(60)))
        return (AppStore(persistence: persistence), persistence)
    }

    @Test func completeStartsTheNextAndKeepsTheInvariants() {
        let (store, _) = makeStore()
        store.complete(first.id, now: now)
        #expect(store.state.currentTask?.id == second.id)
        #expect(store.state.invariantViolations.isEmpty)
    }

    @Test func nudgeResponsesKeepTheInvariants() {
        let (store, _) = makeStore()
        store.addActiveTime(minutes(25))
        store.recordFired(Nudge(kind: .overdue, subjectID: first.id, question: ""), now: now)
        store.extend(first.id, by: minutes(15))
        #expect(store.state.commitments[first.id]?.estimate == minutes(40))
        #expect(store.state.firedNudges.isEmpty)

        store.moveToLater(first.id, now: now)
        #expect(store.state.currentTask?.id == second.id)
        #expect(store.state.later.map(\.id) == [first.id])
        #expect(store.state.invariantViolations.isEmpty)
    }

    @Test func commitRebasesOntoTheLiveState() throws {
        let (store, _) = makeStore()
        let snapshot = store.state
        var edit = PlanEdit(operations: [.update(second.id, estimate: 30)])
        edit.sessionOrder = [second.id.uuidString]
        let proposed = PlanReducer.apply(edit, to: snapshot, now: now, calendar: utc).state

        store.addActiveTime(minutes(1))   // the tick, while the preview is open
        store.commit(proposed: proposed, basedOn: snapshot, now: now + 60)

        #expect(store.state.sessionTasks.map(\.id) == [second.id, first.id])
        #expect(store.state.commitments[second.id]?.estimate == minutes(30))
        #expect(store.state.commitments[first.id]?.activeTime == minutes(1))
        #expect(!store.canUndoPlanEdit)
        #expect(store.state.invariantViolations.isEmpty)
    }

    @Test func undoRestoresThePlanAndKeepsWorkedTime() {
        let (store, _) = makeStore()
        let before = store.state
        let proposed = PlanReducer.apply(PlanEdit(operations: [.update(second.id, placement: .later)]),
                                         to: before, now: now, calendar: utc).state
        store.commit(proposed: proposed, basedOn: before, undoable: true, now: now)
        #expect(store.state.later.map(\.id) == [second.id])
        #expect(store.canUndoPlanEdit)

        store.addActiveTime(minutes(2))
        store.undoLastPlanEdit(now: now + 120)
        #expect(store.state.sessionTasks.map(\.id) == [first.id, second.id])
        #expect(store.state.commitments[first.id]?.activeTime == minutes(2))
        #expect(!store.canUndoPlanEdit)   // one level only

        store.undoLastPlanEdit(now: now + 180)   // nothing left to undo
        #expect(store.state.sessionTasks.map(\.id) == [first.id, second.id])
    }

    @Test func aLaterCommitOrDiscardEndsTheUndo() {
        let (store, _) = makeStore()
        let base = store.state
        var renamed = base
        renamed.edit(first.id, now: now) { $0.title = "Renamed" }
        store.commit(proposed: renamed, basedOn: base, undoable: true, now: now)
        store.discardPlanUndo()
        #expect(!store.canUndoPlanEdit)

        store.commit(proposed: renamed, basedOn: base, undoable: true, now: now)
        store.commit(proposed: store.state, basedOn: store.state, now: now)
        #expect(!store.canUndoPlanEdit)
    }

    @Test func settingsChangeThroughTheStore() {
        let (store, persistence) = makeStore()
        store.updateSettings { $0.graceMinutes = 10 }
        store.updateSettings { $0.speakReminders = true }
        #expect(store.state.settings.graceMinutes == 10)
        store.flush()
        #expect(persistence.saved?.settings.speakReminders == true)
    }

    @Test func savesAreDebounced() async throws {
        let (store, persistence) = makeStore()
        store.complete(first.id, now: now)
        #expect(persistence.saved == nil)   // not on every change

        let deadline = ContinuousClock.now + .seconds(5)
        while persistence.saved == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(persistence.saved == store.state)
    }

    @Test func flushWritesOnlyWhenSomethingChanged() {
        let persistence = InMemoryPersistence(makeState(session: [makeTask("Open")]))
        let store = AppStore(persistence: persistence)
        store.addActiveTime(30)   // nothing is active, so nothing changes
        store.flush()
        #expect(persistence.saved == nil)

        store.updateSettings { $0.gapMinutes = 2 }
        store.flush()
        #expect(persistence.saved?.settings.gapMinutes == 2)
    }
}
