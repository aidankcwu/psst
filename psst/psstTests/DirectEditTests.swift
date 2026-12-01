//
//  DirectEditTests.swift
//  psstTests
//

import Foundation
import Testing
@testable import psst

// The popover's edits (DESIGN §6.1): pure transitions, no AI, invariants kept after each.
struct DirectEditTests {
    func check(_ state: AppState, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(state.invariantViolations.isEmpty, "\(state.invariantViolations)", sourceLocation: sourceLocation)
    }

    // MARK: Adding

    @Test func addTaskGoesToTheEndAndStartsOnlyWhenNothingIs() throws {
        let current = makeTask("Current", status: .active)
        var state = makeState(session: [current, makeTask("Next")])

        #expect(state.addTask(titled: "   ", now: now) == nil)
        let newId = state.addTask(titled: "  Email Sam ", now: now)
        let id = try #require(newId)
        #expect(state.sessionTasks.map(\.title) == ["Current", "Next", "Email Sam"])
        #expect(state.commitments[id]?.status == .open)
        #expect(state.currentTask?.id == current.id)
        check(state)

        var empty = AppState()
        let newFirst = empty.addTask(titled: "First thing", now: now)
        let first = try #require(newFirst)
        #expect(empty.currentTask?.id == first)
        #expect(empty.commitments[first]?.startedAt == now)
        check(empty)
    }

    @Test func addTaskToAnOverSessionStartsAFreshOne() throws {
        let leftover = makeTask("Leftover", status: .active)
        var state = makeState(session: [leftover], endsAt: now - minutes(5))
        let old = state.session?.id

        let newId = state.addTask(titled: "Fresh", now: now)
        let id = try #require(newId)
        #expect(state.session?.id != old)
        #expect(state.session?.taskIDs == [id])
        #expect(state.currentTask?.id == id)
        #expect(state.later.map(\.id) == [leftover.id])
        check(state)
    }

    @Test func aTodayItemJoinsTheSessionAtTheEnd() {
        let current = makeTask("Current", status: .active)
        let today = makeTask("UI/UX", placement: .scheduled(.day(utc.startOfDay(for: now))), estimate: minutes(20))
        var state = makeState(session: [current], others: [today], endsAt: now + minutes(60))
        state.firedNudges = [Nudge.id(.budget, state.session!.id)]

        state.addToSession(today.id, now: now)
        #expect(state.sessionTasks.map(\.id) == [current.id, today.id])
        #expect(state.currentTask?.id == current.id)     // added, not started
        #expect(state.today(now: now, calendar: utc).isEmpty)
        #expect(state.firedNudges.isEmpty)                // more work: the budget is checked again
        check(state)
    }

    // The empty popover: tapping a Today item after the session is over starts a new one with it.
    @Test func aTodayItemAfterTheSessionIsOverStartsAFreshSession() {
        let done = makeTask("Done", status: .active)
        let today = makeTask("UI/UX", placement: .scheduled(.day(utc.startOfDay(for: now))))
        var state = makeState(session: [done], others: [today])
        state.complete(done.id, now: now - minutes(30))
        let ended = state.session?.id
        #expect(state.session?.endedAt != nil)

        state.addToSession(today.id, now: now)
        #expect(state.session?.id != ended)
        #expect(state.session?.endedAt == nil)
        #expect(state.session?.taskIDs == [today.id])
        #expect(state.currentTask?.id == today.id)
        #expect(state.commitments[today.id]?.placement == .session)
        check(state)

        var finished = state
        finished.complete(today.id, now: now)
        let before = finished
        finished.addToSession(today.id, now: now)   // finished tasks don't come back
        #expect(finished == before)
    }

    // MARK: Tomorrow and Later

    @Test func tomorrowAtHalfPastMidnightIsTheDayAfterYouSleep() {
        let task = makeTask("UI/UX")
        var state = makeState(session: [makeTask("Current", status: .active), task])

        var night = state
        night.deferToTomorrow(task.id, now: Night.halfPastMidnight, calendar: newYork)
        #expect(night.commitments[task.id]?.placement == .scheduled(.day(Night.wednesday)))
        #expect(night.today(now: Night.dayStart, calendar: newYork).map(\.id) == [task.id])
        check(night)

        state.deferToTomorrow(task.id, now: Night.afternoon, calendar: newYork)
        #expect(state.commitments[task.id]?.placement == .scheduled(.day(Night.thursday)))
        #expect(state.sessionTasks.map(\.title) == ["Current"])
        check(state)
    }

    @Test func deferringTheActiveTaskStartsTheNext() {
        let active = makeTask("Active", status: .active)
        let next = makeTask("Next")
        var state = makeState(session: [active, next])
        state.deferToTomorrow(active.id, now: now, calendar: utc)
        #expect(state.commitments[active.id]?.status == .open)
        #expect(state.currentTask?.id == next.id)
        check(state)

        // A Later item can go to tomorrow too; a finished one can't.
        let someday = makeTask("Someday", placement: .later)
        let finished = makeTask("Finished", status: .done, placement: .later)
        var parked = makeState(others: [someday, finished])
        parked.deferToTomorrow(someday.id, now: now, calendar: utc)
        parked.deferToTomorrow(finished.id, now: now, calendar: utc)
        #expect(parked.commitments[someday.id]?.placement == .scheduled(.day(date("2026-11-12T00:00:00Z"))))
        #expect(parked.commitments[finished.id]?.placement == .later)
        check(parked)
    }

    // MARK: Order

    @Test func theActiveTaskCanMoveAndStaysActive() {
        let (a, b, c) = (makeTask("A", status: .active), makeTask("B"), makeTask("C"))
        var state = makeState(session: [a, b, c])

        state.moveInSession(a.id, to: 2)
        #expect(state.session?.taskIDs == [b.id, c.id, a.id])
        #expect(state.currentTask?.id == a.id)
        #expect(state.upNext.map(\.id) == [b.id, c.id])
        check(state)

        state.moveInSession(c.id, to: 99)   // clamped to the end
        #expect(state.session?.taskIDs == [b.id, a.id, c.id])
        state.moveToTop(c.id)
        #expect(state.session?.taskIDs == [c.id, b.id, a.id])
        #expect(state.currentTask?.id == a.id)
        check(state)

        let before = state
        state.moveInSession(UUID(), to: 0)
        state.moveToTop(c.id)
        #expect(state == before)
    }

    // What the list shows under the current task is up next; dragging reorders that, wherever
    // the active task sits in the order.
    @Test func reorderingWhatComesNextAroundTheActiveTask() {
        let (a, b, c, d) = (makeTask("A"), makeTask("B"), makeTask("C", status: .active), makeTask("D"))
        var state = makeState(session: [a, b, c, d])
        #expect(state.upNext.map(\.title) == ["A", "B", "D"])

        state.moveUpNext(d.id, to: 0)
        #expect(state.upNext.map(\.title) == ["D", "A", "B"])
        #expect(state.currentTask?.id == c.id)
        check(state)

        state.moveUpNext(d.id, to: 2)
        #expect(state.upNext.map(\.title) == ["A", "B", "D"])
        state.moveUpNext(a.id, to: 1)
        #expect(state.upNext.map(\.title) == ["B", "A", "D"])
        let order = state.session?.taskIDs
        state.moveUpNext(b.id, to: -3)   // clamped to where it already is: nothing moves
        #expect(state.session?.taskIDs == order)
        #expect(state.currentTask?.id == c.id)
        check(state)

        // When C is done, what comes next follows the new order.
        state.complete(c.id, now: now)
        #expect(state.currentTask?.id == b.id)

        let before = state
        state.moveUpNext(b.id, to: 1)   // the active task isn't up next
        #expect(state == before)
    }

    @Test func startNowKeepsThePreviousTaskInItsPlace() {
        let (a, b, c) = (makeTask("A", status: .active), makeTask("B"), makeTask("C"))
        var state = makeState(session: [a, b, c])
        state.start(c.id, now: now)
        #expect(state.currentTask?.id == c.id)
        #expect(state.upNext.map(\.title) == ["A", "B"])
        check(state)
    }

    // MARK: Content

    @Test func renameTrimsAndIgnoresBlanks() {
        let task = makeTask("Typo", createdAt: now - minutes(60))
        var state = makeState(session: [task])

        state.rename(task.id, to: "   ", now: now)
        #expect(state.commitments[task.id]?.title == "Typo")
        #expect(state.commitments[task.id]?.updatedAt == now - minutes(60))
        state.rename(task.id, to: "  Fixed ", now: now)
        #expect(state.commitments[task.id]?.title == "Fixed")
        #expect(state.commitments[task.id]?.updatedAt == now)
        check(state)
    }

    @Test func detailsClearWhenBlank() {
        let task = makeTask("Task")
        var state = makeState(session: [task])
        state.setDetails(task.id, "  Due Friday \n", now: now)
        #expect(state.commitments[task.id]?.details == "Due Friday")
        state.setDetails(task.id, " ", now: now)
        #expect(state.commitments[task.id]?.details == nil)
        check(state)
    }

    @Test func focusSetsAndClears() {
        let task = makeTask("Research personal AI")
        var state = makeState(session: [task])

        state.setFocus(task.id, FocusPolicy(mode: .strict, scope: "  personal AI ", allow: ["arxiv.org"]), now: now)
        #expect(state.commitments[task.id]?.focus == FocusPolicy(mode: .strict, scope: "personal AI", allow: ["arxiv.org"]))
        state.setFocus(task.id, FocusPolicy(mode: .strict, scope: " ", allow: ["arxiv.org"]), now: now)
        #expect(state.commitments[task.id]?.focus?.scope == nil)
        #expect(state.commitments[task.id]?.focus?.allow == ["arxiv.org"])
        state.setFocus(task.id, nil, now: now)
        #expect(state.commitments[task.id]?.focus == nil)
        check(state)
    }

    // "It's for this task", or an entry typed in the details: a task on the defaults gets its own focus, in
    // the default mode, and entries are stored as they're matched, never twice.
    @Test func allowingASiteGivesTheTaskItsOwnFocus() {
        let task = makeTask("Research personal AI")
        var settings = UserSettings.defaults
        settings.defaultFocusMode = .strict
        var state = makeState(session: [task], settings: settings)

        state.allowForFocus(task.id, " https://www.ArXiv.org/abs/2401.05459 ", now: now)
        #expect(state.commitments[task.id]?.focus == FocusPolicy(mode: .strict, allow: ["arxiv.org"]))
        state.allowForFocus(task.id, "arxiv.org", now: now)
        state.allowForFocus(task.id, "Xcode", now: now)
        state.allowForFocus(task.id, "  ", now: now)
        #expect(state.commitments[task.id]?.focus?.allow == ["arxiv.org", "xcode"])

        state.setFocus(task.id, FocusPolicy(mode: .strict, allow: ["arxiv.org", "xcode"], block: ["reddit.com"]), now: now)
        state.removeFromFocus(task.id, "ArXiv.org", list: .allow, now: now)
        state.removeFromFocus(task.id, "reddit.com", list: .block, now: now)
        #expect(state.commitments[task.id]?.focus == FocusPolicy(mode: .strict, allow: ["xcode"]))
        check(state)
    }

    @Test func removingFromATaskOnTheDefaultsChangesNothing() {
        let task = makeTask("Essay")
        var state = makeState(session: [task])
        state.removeFromFocus(task.id, "arxiv.org", list: .allow, now: now)
        #expect(state.commitments[task.id]?.focus == nil)
    }

    // MARK: Sub-items

    @Test func subItemsAddRenameCheckAndRemove() throws {
        let task = makeTask("COMP 215")
        var state = makeState(session: [task])

        #expect(state.addStep(to: task.id, titled: "  ", now: now) == nil)
        #expect(state.addStep(to: UUID(), titled: "Orphan", now: now) == nil)
        let newClone = state.addStep(to: task.id, titled: " Clone the repo ", now: now)
        let clone = try #require(newClone)
        let newRead = state.addStep(to: task.id, titled: "Read the brief", now: now)
        let read = try #require(newRead)
        #expect(state.commitments[task.id]?.steps.map(\.title) == ["Clone the repo", "Read the brief"])

        state.toggleStep(clone, of: task.id, now: now)
        #expect(state.commitments[task.id]?.steps.first?.isDone == true)
        state.renameStep(read, of: task.id, to: "", now: now)
        state.renameStep(read, of: task.id, to: "Read the assignment ", now: now)
        #expect(state.commitments[task.id]?.steps.map(\.title) == ["Clone the repo", "Read the assignment"])

        state.removeStep(clone, of: task.id, now: now)
        #expect(state.commitments[task.id]?.steps.map(\.id) == [read])
        state.toggleStep(clone, of: task.id, now: now)   // gone: nothing happens
        #expect(state.commitments[task.id]?.steps.map(\.isDone) == [false])
        check(state)
    }

    @Test func theEstimateStepsByFiveThenFifteen() {
        func step(_ minutes: Double?, up: Bool) -> Double? {
            Commitment.steppedEstimate(minutes.map { $0 * 60 }, up: up).map { $0 / 60 }
        }
        #expect(step(nil, up: true) == 5)
        #expect(step(nil, up: false) == nil)
        #expect(step(5, up: false) == nil)        // down from the smallest clears it
        #expect(step(12, up: true) == 15)
        #expect(step(12, up: false) == 10)
        #expect(step(55, up: true) == 60)
        #expect(step(60, up: true) == 75)
        #expect(step(60, up: false) == 55)
        #expect(step(70, up: false) == 60)
        #expect(step(720, up: true) == 720)
    }

    @Test func deleteRemovesItAndStartsTheNext() {
        let (a, b) = (makeTask("A", status: .active), makeTask("B"))
        var state = makeState(session: [a, b])
        state.delete(a.id, now: now)
        #expect(state.commitments[a.id] == nil)
        #expect(state.currentTask?.id == b.id)
        check(state)
    }
}

@MainActor
struct AppStoreDirectEditTests {
    @Test func everyDirectEditGoesThroughTheStoreAndIsSaved() throws {
        let current = makeTask("Current", status: .active)
        let today = makeTask("Today item", placement: .scheduled(.day(utc.startOfDay(for: now))))
        let persistence = InMemoryPersistence(makeState(session: [current], others: [today], endsAt: now + minutes(60)))
        let store = AppStore(persistence: persistence)

        let added = try #require(store.addTask(titled: "Added", now: now))
        store.addToSession(today.id, now: now)
        store.moveUpNext(today.id, to: 0)
        store.rename(added, to: "Renamed", now: now)
        store.setDetails(added, "Notes", now: now)
        store.setEstimate(added, minutes(25), now: now)
        store.setDeadline(added, now + minutes(600), now: now)
        store.setFocus(added, FocusPolicy(mode: .strict, scope: "writing"), now: now)
        let step = try #require(store.addStep(to: added, titled: "First", now: now))
        store.toggleStep(step, of: added, now: now)
        store.start(added, now: now)
        store.moveToTop(added)
        store.deferToTomorrow(today.id, now: now, calendar: utc)

        let state = store.state
        #expect(state.currentTask?.title == "Renamed")
        #expect(state.sessionTasks.map(\.title) == ["Renamed", "Current"])
        #expect(state.commitments[added]?.steps.first?.isDone == true)
        #expect(state.commitments[today.id]?.placement == .scheduled(.day(date("2026-11-12T00:00:00Z"))))
        #expect(state.invariantViolations.isEmpty)

        store.removeStep(step, of: added, now: now)
        store.moveToLater(current.id, now: now)
        store.delete(added, now: now)
        #expect(store.state.sessionTasks.isEmpty)
        #expect(store.state.later.map(\.id) == [current.id])
        store.flush()
        #expect(persistence.saved == store.state)
    }
}
