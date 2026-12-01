//
//  AppStateTests.swift
//  psstTests
//

import Foundation
import Testing
@testable import psst

struct AppStateQueryTests {
    @Test func scheduledIsSoonestFirst() {
        let late = makeTask("Late", placement: .scheduled(.at(now + minutes(90))))
        let soon = makeTask("Soon", placement: .scheduled(.whenBack(from: now + minutes(10), until: now + minutes(60))))
        let tomorrow = makeTask("Tomorrow", placement: .scheduled(.day(date("2026-11-12T00:00:00Z"))))
        let done = makeTask("Done", status: .done, placement: .scheduled(.at(now)))
        let state = makeState(others: [late, soon, tomorrow, done, makeTask("Later", placement: .later)])

        #expect(state.scheduled.map(\.title) == ["Soon", "Late", "Tomorrow"])
    }

    @Test func scheduledByDayGroupsByLocalDay() {
        let morning = makeTask("Morning", placement: .scheduled(.at(date("2026-11-12T08:00:00Z"))))
        let evening = makeTask("Evening", placement: .scheduled(.at(date("2026-11-12T20:00:00Z"))))
        let friday = makeTask("Friday", placement: .scheduled(.day(date("2026-11-13T00:00:00Z"))))
        let today = makeTask("Today", placement: .scheduled(.at(now + minutes(30))))
        let groups = makeState(others: [evening, friday, morning, today]).scheduledByDay(calendar: utc)

        #expect(groups.map(\.day) == [date("2026-11-11T00:00:00Z"), date("2026-11-12T00:00:00Z"), date("2026-11-13T00:00:00Z")])
        #expect(groups.map { $0.tasks.map(\.title) } == [["Today"], ["Morning", "Evening"], ["Friday"]])
    }

    @Test func todayHoldsTodaysAndEarlierDayItems() {
        let yesterday = makeTask("Yesterday", placement: .scheduled(.day(date("2026-11-10T00:00:00Z"))))
        let today = makeTask("Today", placement: .scheduled(.day(date("2026-11-11T00:00:00Z"))))
        let tomorrow = makeTask("Tomorrow", placement: .scheduled(.day(date("2026-11-12T00:00:00Z"))))
        let timed = makeTask("Timed", placement: .scheduled(.at(now + minutes(5))))
        let handled = makeTask("Handled", status: .done, placement: .scheduled(.day(date("2026-11-10T00:00:00Z"))))
        let state = makeState(others: [today, tomorrow, timed, handled, yesterday])

        #expect(state.today(now: now, calendar: utc).map(\.title) == ["Yesterday", "Today"])
    }

    @Test func laterIsUndatedAndUnfinished() {
        let first = makeTask("First", placement: .later, createdAt: now - minutes(2))
        let second = makeTask("Second", placement: .later, createdAt: now - minutes(1))
        let archived = makeTask("Archived", status: .archived, placement: .later)
        let state = makeState(session: [makeTask("Session", status: .active)], others: [second, archived, first])

        #expect(state.later.map(\.title) == ["First", "Second"])
    }

    @Test func currentTaskAndUpNextFollowTheSessionOrder() {
        let b = makeTask("B")
        let a = makeTask("A", status: .active)
        let c = makeTask("C")
        let state = makeState(session: [b, a, c])
        #expect(state.currentTask?.id == a.id)
        #expect(state.upNext.map(\.title) == ["B", "C"])
    }

    @Test func somethingToWatch() {
        #expect(!AppState().hasAnythingToWatch)
        #expect(!makeState(session: [makeTask("Open")]).hasAnythingToWatch)
        #expect(makeState(session: [makeTask("Active", status: .active)]).hasAnythingToWatch)
        #expect(makeState(others: [makeTask("Reminder", placement: .scheduled(.at(now)))]).hasAnythingToWatch)
        #expect(makeState(others: [makeTask("Deadline", placement: .later, deadline: now)]).hasAnythingToWatch)
    }

    @Test func invariantsCatchBrokenStates() {
        let active = makeTask("Active", status: .active)
        var state = makeState(session: [active])
        #expect(state.invariantViolations.isEmpty)

        var stray = state
        stray.commitments[active.id]?.placement = .later
        #expect(!stray.invariantViolations.isEmpty)

        var missing = state
        missing.session?.taskIDs = []
        #expect(missing.invariantViolations.count == 2)   // placed in the session but not in it; active outside it

        var finished = state
        finished.commitments[active.id]?.status = .done
        #expect(!finished.invariantViolations.isEmpty)

        let second = makeTask("Second", status: .active)
        state.add(second, now: now)
        #expect(state.invariantViolations == ["2 tasks are active"])
    }
}

struct AppStateChangeTests {
    @Test func completingTheActiveTaskStartsTheNext() throws {
        let first = makeTask("First", status: .active)
        let second = makeTask("Second")
        var state = makeState(session: [first, second])

        state.complete(first.id, now: now)
        #expect(state.commitments[first.id]?.status == .done)
        #expect(state.commitments[first.id]?.completedAt == now)
        #expect(state.currentTask?.id == second.id)
        #expect(state.currentTask?.startedAt == now)
        #expect(state.session?.taskIDs == [second.id])
        #expect(state.invariantViolations.isEmpty)
    }

    @Test func finishingTheLastTaskEndsTheSession() {
        let only = makeTask("Only", status: .active)
        var state = makeState(session: [only], endsAt: now + minutes(60))
        let oldSession = state.session?.id

        state.finish(only.id, as: .dropped, now: now)
        #expect(state.session?.endedAt == now)
        #expect(state.currentTask == nil)

        // The next session task begins a fresh session.
        state.add(makeTask("New"), now: now + minutes(1))
        #expect(state.session?.id != oldSession)
        #expect(state.session?.endsAt == nil)
        #expect(state.currentTask == nil)   // adding alone doesn't start it
        state.autoStart(now: now + minutes(1))
        #expect(state.currentTask?.title == "New")
        #expect(state.invariantViolations.isEmpty)
    }

    @Test func movingTheActiveTaskToLaterStartsTheNext() {
        let first = makeTask("First", status: .active, activeTime: minutes(3))
        let second = makeTask("Second")
        var state = makeState(session: [first, second])

        state.moveToLater(first.id, now: now)
        #expect(state.commitments[first.id]?.placement == .later)
        #expect(state.commitments[first.id]?.status == .open)
        #expect(state.commitments[first.id]?.activeTime == minutes(3))
        #expect(state.currentTask?.id == second.id)
        #expect(state.later.map(\.id) == [first.id])
        #expect(state.invariantViolations.isEmpty)
    }

    @Test func placingKeepsTheSessionOrderInSync() {
        let a = makeTask("A", status: .active)
        let b = makeTask("B")
        let laterTask = makeTask("C", placement: .later)
        var state = makeState(session: [a, b], others: [laterTask], endsAt: now + minutes(60))

        state.place(b.id, .scheduled(.at(now + minutes(30))), now: now)
        #expect(state.session?.taskIDs == [a.id])
        state.place(laterTask.id, .session, now: now)
        #expect(state.session?.taskIDs == [a.id, laterTask.id])
        state.place(laterTask.id, .session, now: now)   // already there: nothing moves
        #expect(state.session?.taskIDs == [a.id, laterTask.id])
        #expect(state.currentTask?.id == a.id)
        #expect(state.invariantViolations.isEmpty)
    }

    @Test func anOverSessionHandsItsLeftoversToLater() {
        let active = makeTask("Still going", status: .active)
        let open = makeTask("Never started")
        var state = makeState(session: [active, open], endsAt: now - minutes(10))
        let oldSession = state.session?.id

        let fresh = makeTask("Fresh")
        state.add(fresh, now: now)
        state.autoStart(now: now)
        #expect(state.session?.id != oldSession)
        #expect(state.session?.taskIDs == [fresh.id])
        #expect(state.commitments[active.id]?.placement == .later)
        #expect(state.commitments[active.id]?.status == .open)
        #expect(state.commitments[open.id]?.placement == .later)
        #expect(state.currentTask?.id == fresh.id)
        #expect(state.invariantViolations.isEmpty)
    }

    @Test func snoozeReschedulesAndRearms() {
        let reminder = makeTask("Call", placement: .scheduled(.at(now - minutes(1))), followUp: .once)
        var state = makeState(others: [reminder])
        state.recordFired(Nudge(kind: .reminder, subjectID: reminder.id, question: ""), now: now)

        state.snooze(reminder.id, by: minutes(15), now: now)
        #expect(state.commitments[reminder.id]?.placement == .scheduled(.at(now + minutes(15))))
        #expect(state.firedNudges.isEmpty)
        #expect(state.invariantViolations.isEmpty)
    }

    @Test func activeTimeOnlyAccruesToTheCurrentTask() {
        let active = makeTask("Active", status: .active)
        let open = makeTask("Open")
        var state = makeState(session: [active, open])
        state.addActiveTime(30)
        #expect(state.commitments[active.id]?.activeTime == 30)
        #expect(state.commitments[open.id]?.activeTime == 0)

        var idle = makeState(session: [makeTask("Open")])
        let before = idle
        idle.addActiveTime(30)
        #expect(idle == before)
    }

    @Test func editsTouchUpdatedAt() {
        let item = makeTask("Typo", placement: .later, createdAt: now - minutes(60))
        var state = makeState(others: [item])
        state.edit(item.id, now: now) { $0.title = "Fixed" }
        #expect(state.commitments[item.id]?.title == "Fixed")
        #expect(state.commitments[item.id]?.updatedAt == now)
    }
}

struct AppStateCodingTests {
    @Test func roundTripsEveryShape() throws {
        var focused = makeTask("Focused", status: .active, estimate: minutes(20), activeTime: 12.5)
        focused.steps = [Step(id: UUID(), title: "Clone the repo", isDone: true), Step(id: UUID(), title: "Read the brief")]
        focused.focus = FocusPolicy(mode: .strict, scope: "personal AI", allow: ["arxiv.org"])
        let others = [
            makeTask("At", placement: .scheduled(.at(now + minutes(60))), followUp: .none),
            makeTask("Back", placement: .scheduled(.whenBack(from: now, until: now + minutes(120)))),
            makeTask("Day", placement: .scheduled(.day(date("2026-11-12T00:00:00Z")))),
            makeTask("Later", placement: .later, deadline: now + minutes(600)),
            makeTask("Done", status: .done, placement: .session),
        ]
        var original = makeState(session: [focused], others: others, endsAt: now + minutes(90))
        original.firedNudges = ["b", "a"]
        original.settings.graceMinutes = 7
        original.settings.fineKeywords = ["xcode"]

        let data = try AppState.jsonEncoder().encode(original)
        #expect(try AppState.jsonDecoder().decode(AppState.self, from: data) == original)
    }

    @Test func fileIsReadable() throws {
        let item = makeTask("At", placement: .scheduled(.at(now)))
        var state = makeState(others: [item])
        state.firedNudges = ["z", "a"]
        let json = String(decoding: try AppState.jsonEncoder().encode(state), as: UTF8.self)

        #expect(json.contains(#""schemaVersion" : 2"#))
        #expect(json.contains(#""date" : "2026-11-11T12:00:00Z""#))
        #expect(json.contains(#""kind" : "scheduled""#))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(object["commitments"] is [Any])
        #expect(object["firedNudges"] as? [String] == ["a", "z"])
    }

    // Adding a setting later must not make older files unreadable.
    @Test func missingSettingsTakeTheirDefaults() throws {
        let data = Data(#"{"graceMinutes": 9, "speakReminders": true}"#.utf8)
        let settings = try JSONDecoder().decode(UserSettings.self, from: data)
        var expected = UserSettings.defaults
        expected.graceMinutes = 9
        expected.speakReminders = true
        #expect(settings == expected)
    }
}
