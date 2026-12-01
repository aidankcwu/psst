//
//  PlanReducerTests.swift
//  psstTests
//

import Foundation
import Testing
@testable import psst

// The §1 acceptance scenario, in New York, from "it's about 12".
enum Scenario {
    static let firstAt = date("2026-11-11T04:56:00Z")    // Tuesday 23:56
    static let secondAt = date("2026-11-11T04:59:00Z")   // Tuesday 23:59, after 3 min on COMP 215
    static let thirdAt = date("2026-11-11T05:10:00Z")    // Wednesday 00:10
    static let oneAM = date("2026-11-11T06:00:00Z")      // Wednesday 01:00
    static let wednesday = date("2026-11-11T05:00:00Z")  // the start of Wednesday

    static func apply(_ edit: PlanEdit, to state: AppState, at time: Date) -> AppState {
        let (next, warnings) = PlanReducer.apply(edit, to: state, now: time, calendar: newYork)
        #expect(warnings.isEmpty)
        #expect(next.invariantViolations.isEmpty)
        return next
    }

    static func afterFirst() throws -> AppState {
        apply(try Fixture.planEdit("1-brain-dump.json"), to: AppState(), at: firstAt)
    }

    static func ids(in state: AppState) -> [String: UUID] {
        ["comp215": state.id("COMP 215"), "uiux": state.id("UI/UX"), "duolingo": state.id("Duolingo"),
         "startup": state.id("startup"), "bot": state.id("accountability")]
    }

    static func afterSecond() throws -> (before: AppState, after: AppState) {
        var state = try afterFirst()
        state.addActiveTime(minutes(3))
        let edit = try Fixture.planEdit("2-reorder.json", ids: ids(in: state))
        return (state, apply(edit, to: state, at: secondAt))
    }
}

struct AcceptanceScenarioTests {
    @Test func theBrainDumpBecomesFiveTasksInTheSpokenOrder() throws {
        let state = try Scenario.afterFirst()

        #expect(state.sessionTasks.map(\.title) == ["Start COMP 215 HW5", "Consolidate UI/UX inspiration", "Do Duolingo",
                                                   "Plan new startup product", "Get started on the accountability bot"])
        #expect(state.currentTask?.title == "Start COMP 215 HW5")   // auto-started
        #expect(state.sessionTasks.map(\.estimate) == [minutes(15), nil, nil, nil, nil])
        #expect(state.task("COMP 215")?.steps.map(\.title) == ["Clone the repository",
                                                              "Save the assignment description in one place",
                                                              "Watch the intro video",
                                                              "Read through the assignment description"])
        #expect(state.task("UI/UX")?.steps.count == 2)
        let end = try #require(state.session?.endsAt)
        #expect(abs(end.timeIntervalSince(Scenario.oneAM)) <= minutes(10))
    }

    @Test func theFollowUpMovesUIUXToTomorrowAndReorders() throws {
        let (before, state) = try Scenario.afterSecond()

        #expect(state.sessionTasks.map(\.title) == ["Start COMP 215 HW5", "Plan new startup product",
                                                   "Get started on the accountability bot", "Do Duolingo"])
        #expect(state.task("startup")?.estimate == minutes(30))
        #expect(state.task("accountability")?.estimate == minutes(20))
        #expect(state.task("UI/UX")?.placement == .scheduled(.day(Scenario.wednesday)))

        // Still working on COMP 215, with the time already worked.
        #expect(state.currentTask?.id == before.currentTask?.id)
        #expect(state.currentTask?.activeTime == minutes(3))
        #expect(state.session?.id == before.session?.id)

        // Tomorrow it's in Today; tonight it isn't.
        #expect(state.today(now: Scenario.secondAt, calendar: newYork).isEmpty)
        #expect(state.today(now: date("2026-11-11T14:00:00Z"), calendar: newYork).map(\.title) == ["Consolidate UI/UX inspiration"])
    }

    @Test func theThirdRecordingAddsAStrictTask() throws {
        let (_, second) = try Scenario.afterSecond()
        let state = Scenario.apply(try Fixture.planEdit("3-strict-focus.json"), to: second, at: Scenario.thirdAt)

        let research = try #require(state.task("personal AI"))
        #expect(state.sessionTasks.last?.id == research.id)
        #expect(research.estimate == minutes(20))
        #expect(research.focus == FocusPolicy(mode: .strict, scope: "personal AI"))
        #expect(state.session?.endsAt == second.session?.endsAt)
        #expect(state.currentTask?.title == "Start COMP 215 HW5")
    }
}

struct PlanReducerTests {
    func reduce(_ edit: PlanEdit, _ state: AppState, at time: Date = now) -> (AppState, [PlanWarning]) {
        let result = PlanReducer.apply(edit, to: state, now: time, calendar: utc)
        #expect(result.state.invariantViolations.isEmpty)
        return result
    }

    // MARK: Refs

    @Test func refsLinkOperationsInOneEdit() {
        let existing = makeTask("Existing", status: .active)
        var edit = PlanEdit()
        edit.operations = [.add("new-1", "First"), .add("new-2", "Second"),
                           PlanEdit.Operation(op: .update, ref: "new-1", estimateMinutes: 25)]
        edit.sessionOrder = ["new-2", existing.id.uuidString, "new-1"]
        let (state, warnings) = reduce(edit, makeState(session: [existing]))

        #expect(warnings.isEmpty)
        #expect(state.sessionTasks.map(\.title) == ["Second", "Existing", "First"])
        #expect(state.task("First")?.estimate == minutes(25))
        #expect(state.currentTask?.id == existing.id)   // order is priority, not a switch
    }

    @Test func unknownRefsAreWarningsNotCrashes() {
        let task = makeTask("Task", status: .active)
        let before = makeState(session: [task])
        var edit = PlanEdit()
        edit.operations = [PlanEdit.Operation(op: .update, ref: UUID().uuidString, title: "Ghost"),
                           PlanEdit.Operation(op: .complete, ref: "new-9")]
        edit.sessionOrder = ["nope", task.id.uuidString]
        let (state, warnings) = reduce(edit, before)

        #expect(warnings.count == 3)
        #expect(warnings.contains(.unknownOrderRef("nope")))
        #expect(warnings.contains(.unknownTask(ref: "new-9", op: .complete)))
        #expect(state == before)
    }

    @Test func anAddCantReuseARef() {
        let task = makeTask("Task")
        var edit = PlanEdit()
        edit.operations = [.add(task.id.uuidString, "Duplicate"), .add("new-1", "One"), .add("new-1", "Two"),
                           PlanEdit.Operation(op: .add, ref: "new-2")]
        let (state, warnings) = reduce(edit, makeState(session: [task]))

        #expect(warnings == [.duplicateRef(task.id.uuidString), .duplicateRef("new-1"), .missingTitle(ref: "new-2")])
        #expect(state.sessionTasks.map(\.title) == ["Task", "One"])
    }

    // MARK: Order

    @Test func sessionOrderPutsListedTasksFirstAndKeepsTheRest() {
        let a = makeTask("A", status: .active), b = makeTask("B"), c = makeTask("C"), d = makeTask("D")
        let later = makeTask("Later", placement: .later)
        var edit = PlanEdit()
        edit.sessionOrder = [c.id.uuidString, a.id.uuidString, later.id.uuidString, c.id.uuidString]
        let (state, warnings) = reduce(edit, makeState(session: [a, b, c, d], others: [later]))

        #expect(state.sessionTasks.map(\.title) == ["C", "A", "B", "D"])
        #expect(state.currentTask?.id == a.id)
        #expect(state.later.map(\.id) == [later.id])   // listing it doesn't move it in
        #expect(warnings == [.notInSession(later.id.uuidString)])
    }

    // MARK: Fields

    @Test func updateOnlyTouchesWhatItSets() throws {
        var task = makeTask("Write report", estimate: minutes(30), deadline: now + minutes(600))
        task.details = "For Friday's meeting"
        task.steps = [Step(id: UUID(), title: "Outline")]
        let before = makeState(session: [task])
        let (state, _) = reduce(PlanEdit(operations: [.update(task.id, title: "Write the report")]), before)

        let after = try #require(state.commitments[task.id])
        #expect(after.title == "Write the report")
        #expect(after.details == task.details)
        #expect(after.steps == task.steps)
        #expect(after.estimate == task.estimate)
        #expect(after.deadline == task.deadline)
        #expect(after.placement == .session)
    }

    @Test func clearRemovesFields() throws {
        var task = makeTask("Task", estimate: minutes(30), deadline: now + minutes(60))
        task.details = "Details"
        task.focus = FocusPolicy(mode: .strict, scope: "work")
        let (state, _) = reduce(PlanEdit(operations: [.update(task.id, clear: [.estimate, .deadline, .details, .focus])]),
                                makeState(session: [task]))

        let after = try #require(state.commitments[task.id])
        #expect(after.estimate == nil)
        #expect(after.deadline == nil)
        #expect(after.details == nil)
        #expect(after.focus == nil)
    }

    @Test func replacingStepsKeepsTheDoneStateOfMatchingTitles() throws {
        var task = makeTask("HW5")
        let clone = Step(id: UUID(), title: "Clone the repo", isDone: true)
        let watch = Step(id: UUID(), title: "Watch the video")
        task.steps = [clone, watch, Step(id: UUID(), title: "Old step", isDone: true)]
        let edit = PlanEdit(operations: [.update(task.id, steps: ["  clone THE repo ", "Read the spec", "Watch the video", " "])])
        let (state, _) = reduce(edit, makeState(session: [task]))

        let steps = try #require(state.commitments[task.id]?.steps)
        #expect(steps.map(\.title) == ["clone THE repo", "Read the spec", "Watch the video"])
        #expect(steps.map(\.isDone) == [true, false, false])
        #expect(steps[0].id == clone.id)
        #expect(steps[2].id == watch.id)
    }

    @Test func aNewEstimateRearmsTheTasksNudges() {
        let task = makeTask("Task", status: .active, estimate: minutes(10), activeTime: minutes(20))
        var before = makeState(session: [task], endsAt: now + minutes(30))
        before.firedNudges = [Nudge.id(.checkIn, task.id), Nudge.id(.overdue, task.id), Nudge.id(.budget, before.session!.id)]
        let (state, _) = reduce(PlanEdit(operations: [.update(task.id, estimate: 40)]), before)

        #expect(state.commitments[task.id]?.estimate == minutes(40))
        #expect(state.firedNudges.isEmpty)
    }

    @Test func estimatesMustBePositive() {
        let task = makeTask("Task", estimate: minutes(10))
        let (state, warnings) = reduce(PlanEdit(operations: [.update(task.id, estimate: 0)]), makeState(session: [task]))
        #expect(state.commitments[task.id]?.estimate == minutes(10))
        #expect(warnings == [.invalidEstimate(ref: task.id.uuidString, minutes: 0)])
    }

    @Test func focusIsTidied() {
        var edit = PlanEdit()
        edit.operations = [PlanEdit.Operation(op: .add, ref: "new-1", title: "Research",
                                              focus: PlanEdit.Focus(mode: .strict, scope: "  personal AI ",
                                                                    allow: ["arXiv.org", "arxiv.org ", ""], block: ["YouTube"]))]
        let (state, _) = reduce(edit, AppState())
        #expect(state.task("Research")?.focus == FocusPolicy(mode: .strict, scope: "personal AI",
                                                             allow: ["arxiv.org"], block: ["youtube"]))
    }

    // MARK: Status

    @Test func startSwitchesTheActiveTask() {
        let a = makeTask("A", status: .active), b = makeTask("B")
        let later = makeTask("Later", placement: .later)
        let before = makeState(session: [a, b], others: [later])

        let (switched, _) = reduce(PlanEdit(operations: [PlanEdit.Operation(op: .start, ref: b.id.uuidString)]), before)
        #expect(switched.currentTask?.id == b.id)
        #expect(switched.commitments[a.id]?.status == .open)
        #expect(switched.sessionTasks.map(\.title) == ["A", "B"])   // the order stays

        let (pulledIn, _) = reduce(PlanEdit(operations: [PlanEdit.Operation(op: .start, ref: later.id.uuidString,
                                                                            estimateMinutes: 20)]), before)
        #expect(pulledIn.currentTask?.id == later.id)
        #expect(pulledIn.currentTask?.estimate == minutes(20))
        #expect(pulledIn.sessionTasks.map(\.title) == ["A", "B", "Later"])
    }

    @Test func completeAndDropFinishTasks() {
        let a = makeTask("A", status: .active), b = makeTask("B"), c = makeTask("C")
        let edit = PlanEdit(operations: [PlanEdit.Operation(op: .complete, ref: a.id.uuidString),
                                         PlanEdit.Operation(op: .drop, ref: b.id.uuidString)])
        let (state, _) = reduce(edit, makeState(session: [a, b, c]))

        #expect(state.commitments[a.id]?.status == .done)
        #expect(state.commitments[b.id]?.status == .dropped)
        #expect(state.currentTask?.id == c.id)
    }

    // MARK: Placement

    @Test func movingTheActiveTaskOutStartsTheNext() {
        let a = makeTask("A", status: .active), b = makeTask("B")
        let (state, _) = reduce(PlanEdit(operations: [.update(a.id, placement: .later)]), makeState(session: [a, b]))
        #expect(state.later.map(\.id) == [a.id])
        #expect(state.currentTask?.id == b.id)
    }

    @Test func aDayIsTheStartOfThatDayInYourCalendar() {
        let task = makeTask("Task")
        let afternoon = PlanEdit.When(kind: .day, time: .local(date: "2026-11-13", time: "15:30"))
        let (state, _) = reduce(PlanEdit(operations: [.update(task.id, placement: .scheduled, when: afternoon)]),
                                makeState(session: [task]))
        #expect(state.commitments[task.id]?.placement == .scheduled(.day(date("2026-11-13T00:00:00Z"))))

        let (inNewYork, _) = PlanReducer.apply(PlanEdit(operations: [.update(task.id, when: .day("2026-11-13"))]),
                                              to: makeState(session: [task]), now: now, calendar: newYork)
        #expect(inNewYork.commitments[task.id]?.placement == .scheduled(.day(date("2026-11-13T05:00:00Z"))))
    }

    @Test func whenBackRunsUntilTheNextTimeItsEndComesAround() {
        // 12:00 UTC: "tonight from 10pm until 1am" ends tomorrow at 1am.
        let window = PlanEdit.When(kind: .whenBack, time: .local(time: "22:00"), until: .local(time: "01:00"))
        let noEnd = PlanEdit.When(kind: .whenBack, time: .local(time: "20:00"))
        var edit = PlanEdit()
        edit.operations = [.add("new-1", "Tonight", when: window), .add("new-2", "This evening", when: noEnd)]
        let (state, _) = reduce(edit, AppState())

        #expect(state.task("Tonight")?.placement == .scheduled(.whenBack(from: date("2026-11-11T22:00:00Z"),
                                                                          until: date("2026-11-12T01:00:00Z"))))
        #expect(state.task("This evening")?.placement == .scheduled(.whenBack(from: date("2026-11-11T20:00:00Z"),
                                                                               until: date("2026-11-12T00:00:00Z"))))
        #expect(state.session == nil)   // nothing joined a session
    }

    @Test func scheduledWithNoTimeIsLater() {
        let (state, warnings) = reduce(PlanEdit(operations: [.add("new-1", "Someday", placement: .scheduled)]), AppState())
        #expect(state.later.map(\.title) == ["Someday"])
        #expect(warnings == [.scheduledWithoutTime(ref: "new-1")])
    }

    // MARK: Session

    @Test func aFreshSessionWhenTheOldOneIsOver() throws {
        let leftover = makeTask("Leftover", status: .active)
        let before = makeState(session: [leftover], endsAt: now - minutes(5))
        var edit = PlanEdit(operations: [.add("new-1", "New")])
        edit.sessionEnd = .relative(minutes: 45)
        let (state, _) = reduce(edit, before)

        let session = try #require(state.session)
        #expect(session.id != before.session?.id)
        #expect(session.endsAt == now + minutes(45))
        #expect(state.sessionTasks.map(\.title) == ["New"])
        #expect(state.currentTask?.title == "New")
        #expect(state.commitments[leftover.id]?.placement == .later)
        #expect(state.commitments[leftover.id]?.status == .open)
    }

    @Test func aSessionEndAloneMakesASessionWhenThereIsNone() {
        var edit = PlanEdit()
        edit.sessionEnd = .local(time: "13:00")
        let (state, _) = reduce(edit, AppState())
        #expect(state.session?.endsAt == date("2026-11-11T13:00:00Z"))
        #expect(state.session?.taskIDs == [])
    }

    @Test func aLiveSessionKeepsItsIdentity() {
        let task = makeTask("Task", status: .active)
        let before = makeState(session: [task], endsAt: now + minutes(30))
        var edit = PlanEdit(operations: [.add("new-1", "Another")])
        edit.sessionEnd = .relative(minutes: 90)
        let (state, warnings) = reduce(edit, before)
        #expect(warnings.isEmpty)
        #expect(state.session?.id == before.session?.id)
        #expect(state.session?.endsAt == now + minutes(90))
    }

    @Test func aSessionEndInThePastIsIgnored() {
        let before = makeState(session: [makeTask("Task", status: .active)], endsAt: now + minutes(30))
        let (state, warnings) = reduce(PlanEdit(sessionEnd: .relative(minutes: -10)), before)
        #expect(state.session?.endsAt == now + minutes(30))
        #expect(warnings == [.sessionEndInPast])
    }

    // MARK: Settings

    @Test func settingsAreClampedToWhatSettingsAllows() {
        var edit = PlanEdit()
        edit.settings = [
            PlanEdit.SettingChange(key: .graceMinutes, number: 120),
            PlanEdit.SettingChange(key: .gapMinutes, number: 0),
            PlanEdit.SettingChange(key: .driftMinutes, number: 7.4),
            PlanEdit.SettingChange(key: .idleMinutes, text: "10"),
            PlanEdit.SettingChange(key: .speakReminders, bool: true),
            PlanEdit.SettingChange(key: .useJev, bool: false),
            PlanEdit.SettingChange(key: .defaultFocusMode, text: " Strict "),
        ]
        let (state, warnings) = reduce(edit, AppState())
        #expect(warnings.isEmpty)
        #expect(state.settings.graceMinutes == 60)
        #expect(state.settings.gapMinutes == 1)
        #expect(state.settings.driftMinutes == 7)
        #expect(state.settings.idleMinutes == 10)
        #expect(state.settings.speakReminders)
        #expect(!state.settings.useJev)
        #expect(state.settings.defaultFocusMode == .strict)
    }

    @Test func keywordsAreAddedAndRemovedIgnoringCase() {
        var before = AppState()
        before.settings.offTaskKeywords = ["instagram", "tiktok"]
        var edit = PlanEdit()
        edit.settings = [
            PlanEdit.SettingChange(key: .offTaskKeywords, add: ["Instagram", "YouTube", " youtube "], remove: ["TIKTOK"]),
            PlanEdit.SettingChange(key: .fineKeywords, text: "Xcode, overleaf.com"),
        ]
        let (state, _) = reduce(edit, before)
        #expect(state.settings.offTaskKeywords == ["instagram", "youtube"])
        #expect(state.settings.fineKeywords == ["xcode", "overleaf.com"])
    }

    @Test func aSettingWithNoUsableValueIsAWarning() {
        var edit = PlanEdit()
        edit.settings = [PlanEdit.SettingChange(key: .speakReminders, text: "yes"),
                         PlanEdit.SettingChange(key: .defaultFocusMode, text: "intense")]
        let (state, warnings) = reduce(edit, AppState())
        #expect(state.settings == .defaults)
        #expect(warnings == [.invalidSetting(.speakReminders), .invalidSetting(.defaultFocusMode)])
    }
}
