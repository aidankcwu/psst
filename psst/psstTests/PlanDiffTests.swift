//
//  PlanDiffTests.swift
//  psstTests
//

import Foundation
import Testing
@testable import psst

struct PlanDiffTests {
    func diff(_ edit: PlanEdit, on state: AppState, at time: Date = Scenario.secondAt) -> PlanDiff {
        PlanDiff(before: state, after: PlanReducer.apply(edit, to: state, now: time, calendar: newYork).state)
    }

    // MARK: §5.4, the small-edit rule

    @Test func leavingUIUXForTomorrowIsSmall() throws {
        let state = try Scenario.afterFirst()
        let diff = diff(PlanEdit(operations: [.update(state.id("UI/UX"), placement: .scheduled, when: .day("2026-11-11"))]),
                        on: state)
        #expect(diff.isSmall)
        #expect(diff.changeCount == 1)
        #expect(diff.moved.isEmpty)   // the rest only closed the gap
        #expect(diff.summary(now: Scenario.secondAt, calendar: newYork) == "Moved *Consolidate UI/UX inspiration* to tomorrow")
    }

    @Test func startupFirstThenTheBotIsSmall() throws {
        let state = try Scenario.afterFirst()
        let ids = Scenario.ids(in: state)
        var edit = PlanEdit(operations: [.update(ids["startup"]!, estimate: 30), .update(ids["bot"]!, estimate: 20)])
        edit.sessionOrder = ["comp215", "startup", "bot"].map { ids[$0]!.uuidString }
        let diff = diff(edit, on: state)

        #expect(diff.isSmall)
        #expect(diff.changeCount == 3)   // two estimates, and the reorder as one
        #expect(diff.moved.map(\.id) == [ids["startup"]!, ids["bot"]!, ids["uiux"]!, ids["duolingo"]!])
        #expect(diff.moved.first == PlanDiff.Move(id: ids["startup"]!, from: 3, to: 1))
        #expect(diff.summary(now: Scenario.secondAt, calendar: newYork) == "Reordered 4 tasks · New estimates for 2 tasks")
    }

    @Test func turningOffVoiceRemindersIsSmall() throws {
        var state = try Scenario.afterFirst()
        state.settings.speakReminders = true
        var edit = PlanEdit()
        edit.settings = [PlanEdit.SettingChange(key: .speakReminders, bool: false)]
        let diff = diff(edit, on: state)

        #expect(diff.isSmall)
        #expect(diff.changeCount == 0)
        #expect(diff.settings == [PlanDiff.SettingChange(field: .speakReminders, before: "on", after: "off")])
        #expect(diff.summary(now: Scenario.secondAt, calendar: newYork) == "Voice reminders off")
    }

    @Test func aBrainDumpOrAnyNewTaskOpensThePreview() throws {
        let brainDump = PlanDiff(before: AppState(), after: try Scenario.afterFirst())
        #expect(!brainDump.isSmall)
        #expect(brainDump.newSession)
        #expect(brainDump.added.count == 5)

        let alsoAdd = diff(PlanEdit(operations: [.add("new-1", "Email Sam")]), on: try Scenario.afterFirst())
        #expect(!alsoAdd.isSmall)
        #expect(!alsoAdd.newSession)
        #expect(alsoAdd.summary(now: Scenario.secondAt, calendar: newYork) == "Added *Email Sam*")
    }

    @Test func theAcceptanceFollowUpIsFourChangesSoItPreviews() throws {
        let (before, after) = try Scenario.afterSecond()
        let diff = PlanDiff(before: before, after: after)
        let ids = Scenario.ids(in: before)

        #expect(diff.relocated == [PlanDiff.Relocation(id: ids["uiux"]!, from: .session, to: .scheduled(.day(Scenario.wednesday)))])
        #expect(diff.moved.map(\.id) == [ids["startup"]!, ids["bot"]!, ids["duolingo"]!])
        #expect(diff.changed == [ids["startup"]!: [.estimate], ids["bot"]!: [.estimate]])
        #expect(diff.changeCount == 4)
        #expect(!diff.isSmall)
        #expect(diff.summary(now: Scenario.secondAt, calendar: newYork)
                == "Moved *Consolidate UI/UX inspiration* to tomorrow · Reordered 3 tasks · New estimates for 2 tasks")
    }

    @Test func fourChangedTasksAreTooManyForInstant() throws {
        let state = try Scenario.afterFirst()
        let edit = PlanEdit(operations: ["COMP", "UI/UX", "Duolingo", "startup"].map {
            PlanEdit.Operation.update(state.id($0), estimate: 10)
        })
        #expect(diff(edit, on: state).changeCount == 4)
        #expect(!diff(edit, on: state).isSmall)
    }

    @Test func aNewSessionIsNeverSmall() {
        let leftover = makeTask("Leftover", status: .active)
        let state = makeState(session: [leftover], endsAt: now - minutes(1))
        var edit = PlanEdit()
        edit.sessionEnd = .relative(minutes: 30)
        let diff = PlanDiff(before: state, after: PlanReducer.apply(edit, to: state, now: now, calendar: utc).state)
        #expect(diff.newSession)
        #expect(!diff.isSmall)
        #expect(diff.relocated.map(\.to) == [.later])   // the leftover went to Later
    }

    // MARK: What it reports

    @Test func changedFieldsCompletedDroppedAndStarted() {
        let a = makeTask("A", status: .active), b = makeTask("B"), c = makeTask("C")
        let before = makeState(session: [a, b, c])
        var after = before
        after.edit(c.id, now: now) { $0.title = "C, renamed"; $0.details = "More" }
        after.complete(a.id, now: now)
        after.finish(b.id, as: .dropped, now: now)
        let diff = PlanDiff(before: before, after: after)

        #expect(diff.changed == [c.id: [.title, .details]])
        #expect(diff.completed == [a.id])
        #expect(diff.dropped == [b.id])
        #expect(diff.started == c.id)
        #expect(diff.tasks[c.id]?.title == "C, renamed")
        #expect(diff.summary(now: now, calendar: utc) == "Updated *C, renamed* · Marked *A* done · Dropped *B*")
    }

    @Test func movingIntoTheSessionIsARelocation() {
        let a = makeTask("A", status: .active)
        let later = makeTask("Later thing", placement: .later)
        let before = makeState(session: [a], others: [later])
        var after = before
        after.place(later.id, .session, now: now)
        let diff = PlanDiff(before: before, after: after)

        #expect(diff.relocated == [PlanDiff.Relocation(id: later.id, from: .later, to: .session)])
        #expect(diff.moved.isEmpty)
        #expect(diff.summary(now: now, calendar: utc) == "Moved *Later thing* into this session")
    }

    @Test func anUnchangedPlanIsEmpty() throws {
        let state = try Scenario.afterFirst()
        #expect(PlanDiff(before: state, after: state).isEmpty)
        #expect(PlanDiff(before: state, after: state).isSmall)
    }

    @Test func taskNamesAreEscapedInTheSummary() {
        let task = makeTask("Fix *all* the [bugs]_now", status: .active)
        let before = makeState(session: [task])
        var after = before
        after.complete(task.id, now: now)
        let summary = PlanDiff(before: before, after: after).summary(now: now, calendar: utc)
        #expect(summary == #"Marked *Fix \*all\* the \[bugs\]\_now* done"#)
        let parsed = try? AttributedString(markdown: summary, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        #expect(parsed.map { String($0.characters) } == "Marked Fix *all* the [bugs]_now done")
    }

    @Test func destinationsReadNaturally() {
        let wednesdayNoon = date("2026-11-11T17:00:00Z")
        #expect(PlanDiff.destination(.later, now: wednesdayNoon, calendar: newYork, dayStartHour: 4) == "to Later")
        #expect(PlanDiff.destination(.scheduled(.day(date("2026-11-13T05:00:00Z"))), now: wednesdayNoon, calendar: newYork, dayStartHour: 4)
                == "to Friday")
        #expect(PlanDiff.destination(.scheduled(.day(date("2026-11-30T05:00:00Z"))), now: wednesdayNoon, calendar: newYork, dayStartHour: 4)
                == "to Nov 30")
        let reminder = PlanDiff.destination(.scheduled(.at(date("2026-11-11T21:00:00Z"))), now: wednesdayNoon, calendar: newYork, dayStartHour: 4)
        #expect(reminder.hasPrefix("to 4:00"))   // the space before PM varies by OS version
    }
}
