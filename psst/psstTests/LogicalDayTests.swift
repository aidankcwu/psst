//
//  LogicalDayTests.swift
//  psstTests
//

import Foundation
import Testing
@testable import psst

// Days start at 5:00 (DESIGN §4): at 00:30 on Wednesday it's still Tuesday.
// Times are New York's, where 2026-11-11 05:00Z is Wednesday midnight.
enum Night {
    static let tuesday = date("2026-11-10T05:00:00Z")      // Tuesday 00:00
    static let wednesday = date("2026-11-11T05:00:00Z")    // Wednesday 00:00
    static let thursday = date("2026-11-12T05:00:00Z")     // Thursday 00:00
    static let halfPastMidnight = date("2026-11-11T05:30:00Z")   // Wednesday 00:30
    static let beforeDayStart = date("2026-11-11T09:59:00Z")     // Wednesday 04:59
    static let dayStart = date("2026-11-11T10:00:00Z")           // Wednesday 05:00
    static let afternoon = date("2026-11-11T20:00:00Z")          // Wednesday 15:00
}

struct LogicalDayTests {
    let hour = UserSettings.defaults.dayStartHour

    @Test func theDayStartsAtFive() {
        #expect(hour == 5)
        #expect(newYork.logicalToday(now: Night.halfPastMidnight, dayStartHour: hour) == Night.tuesday)
        #expect(newYork.logicalToday(now: Night.beforeDayStart, dayStartHour: hour) == Night.tuesday)
        #expect(newYork.logicalToday(now: Night.dayStart, dayStartHour: hour) == Night.wednesday)
        #expect(newYork.logicalToday(now: Night.afternoon, dayStartHour: hour) == Night.wednesday)
        // Midnight as the start is the plain calendar.
        #expect(newYork.logicalToday(now: Night.halfPastMidnight, dayStartHour: 0) == Night.wednesday)
    }

    @Test func tomorrowIsTheDayAfterYouSleep() {
        #expect(newYork.logicalTomorrow(now: Night.halfPastMidnight, dayStartHour: hour) == Night.wednesday)
        #expect(newYork.logicalTomorrow(now: Night.afternoon, dayStartHour: hour) == Night.thursday)
        #expect(newYork.logicalDayOffset(of: Night.wednesday, now: Night.halfPastMidnight, dayStartHour: hour) == 1)
        #expect(newYork.logicalDayOffset(of: Night.tuesday, now: Night.halfPastMidnight, dayStartHour: hour) == 0)
        #expect(newYork.logicalDayOffset(of: Night.tuesday, now: Night.afternoon, dayStartHour: hour) == -1)
    }

    // The boundary is read off the clock, so DST days still turn over at 5:00 local.
    @Test func daylightSavingDaysTurnOverAtFiveToo() {
        // Spring forward, 2026-03-08: 04:30 EDT is still Saturday, 05:00 EDT is Sunday.
        #expect(newYork.logicalToday(now: date("2026-03-08T08:30:00Z"), dayStartHour: hour) == date("2026-03-07T05:00:00Z"))
        #expect(newYork.logicalToday(now: date("2026-03-08T09:00:00Z"), dayStartHour: hour) == date("2026-03-08T05:00:00Z"))
        // Fall back, 2026-11-01: the second 01:30 (EST) is still Saturday; 05:00 EST is Sunday.
        #expect(newYork.logicalToday(now: date("2026-11-01T06:30:00Z"), dayStartHour: hour) == date("2026-10-31T04:00:00Z"))
        #expect(newYork.logicalToday(now: date("2026-11-01T10:00:00Z"), dayStartHour: hour) == date("2026-11-01T04:00:00Z"))
        #expect(newYork.day(byAdding: 1, to: date("2026-10-31T04:00:00Z")) == date("2026-11-01T04:00:00Z"))
    }
}

struct LogicalDayQueryTests {
    let yesterday = makeTask("Yesterday's", placement: .scheduled(.day(Night.tuesday)))
    let wednesday = makeTask("Wednesday's", placement: .scheduled(.day(Night.wednesday)))
    let thursday = makeTask("Thursday's", placement: .scheduled(.day(Night.thursday)))

    // A `.day` is that calendar date: Wednesday's items wait until Wednesday's day starts.
    @Test func todayWaitsForTheDayToStart() {
        let state = makeState(others: [wednesday, thursday, yesterday])
        #expect(state.today(now: Night.halfPastMidnight, calendar: newYork).map(\.title) == ["Yesterday's"])
        #expect(state.today(now: Night.beforeDayStart, calendar: newYork).map(\.title) == ["Yesterday's"])
        #expect(state.today(now: Night.dayStart, calendar: newYork).map(\.title) == ["Yesterday's", "Wednesday's"])

        var midnight = state
        midnight.settings.dayStartHour = 0
        #expect(midnight.today(now: Night.halfPastMidnight, calendar: newYork).map(\.title) == ["Yesterday's", "Wednesday's"])
    }

    @Test func aReminderAfterMidnightBelongsToTheEveningBefore() {
        let late = makeTask("Late", placement: .scheduled(.at(date("2026-11-11T06:00:00Z"))))     // Wed 01:00
        let evening = makeTask("Evening", placement: .scheduled(.at(date("2026-11-11T02:00:00Z")))) // Tue 21:00
        let state = makeState(others: [late, wednesday, evening])
        let groups = state.scheduledByDay(calendar: newYork)

        #expect(groups.map(\.day) == [Night.tuesday, Night.wednesday])
        #expect(groups.map { $0.tasks.map(\.title) } == [["Evening", "Late"], ["Wednesday's"]])
    }

    @Test func upcomingLeavesOutWhatsInToday() {
        let reminder = makeTask("Call", placement: .scheduled(.at(Night.afternoon + minutes(60))))
        let state = makeState(others: [yesterday, wednesday, thursday, reminder, makeTask("Someday", placement: .later)])

        let tonight = state.upcoming(now: Night.halfPastMidnight, calendar: newYork)
        #expect(tonight.flatMap(\.tasks).map(\.title) == ["Wednesday's", "Call", "Thursday's"])
        let morning = state.upcoming(now: Night.dayStart, calendar: newYork)
        #expect(morning.map(\.day) == [Night.wednesday, Night.thursday])
        #expect(morning.flatMap(\.tasks).map(\.title) == ["Call", "Thursday's"])
    }

    @Test func labelsCountLogicalDays() {
        func day(_ date: Date, at time: Date) -> String {
            PlanDiff.day(date, now: time, calendar: newYork, dayStartHour: 4)
        }
        #expect(day(Night.tuesday, at: Night.halfPastMidnight) == "today")
        #expect(day(Night.wednesday, at: Night.halfPastMidnight) == "tomorrow")
        #expect(day(Night.wednesday, at: Night.dayStart) == "today")
        #expect(day(Night.thursday, at: Night.dayStart) == "tomorrow")
        #expect(day(date("2026-11-13T05:00:00Z"), at: Night.halfPastMidnight) == "Friday")

        // 1:00 AM is still tonight at 23:00, and tomorrow's 9:00 at 00:30 is "tomorrow".
        let oneAM = PlanDiff.moment(date("2026-11-11T06:00:00Z"), now: date("2026-11-11T04:00:00Z"), calendar: newYork, dayStartHour: 4)
        #expect(oneAM.hasPrefix("1:00"))
        let nineAM = PlanDiff.moment(date("2026-11-11T14:00:00Z"), now: Night.halfPastMidnight, calendar: newYork, dayStartHour: 4)
        #expect(nineAM.hasPrefix("tomorrow 9:00"))
    }

    // "Leave it for tomorrow" at 00:30: Claude copies Wednesday from <now>, and the toast agrees.
    @Test func theFollowUpAfterMidnightReadsAsTomorrow() throws {
        var state = try Scenario.afterFirst()
        state.addActiveTime(minutes(3))
        let edit = try Fixture.planEdit("2-reorder.json", ids: Scenario.ids(in: state))
        let after = Scenario.apply(edit, to: state, at: Night.halfPastMidnight)

        #expect(after.task("UI/UX")?.placement == .scheduled(.day(Night.wednesday)))
        #expect(PlanDiff(before: state, after: after).summary(now: Night.halfPastMidnight, calendar: newYork)
                .hasPrefix("Moved *Consolidate UI/UX inspiration* to tomorrow"))
        #expect(after.today(now: Night.halfPastMidnight, calendar: newYork).isEmpty)
        #expect(after.today(now: Night.dayStart, calendar: newYork).map(\.title) == ["Consolidate UI/UX inspiration"])
    }
}

struct LogicalDaySettingsTests {
    @Test func olderFilesTakeTheDefaultAndOddValuesAreClamped() throws {
        let missing = try JSONDecoder().decode(UserSettings.self, from: Data(#"{"graceMinutes": 9}"#.utf8))
        #expect(missing.dayStartHour == UserSettings.defaults.dayStartHour)
        let late = try JSONDecoder().decode(UserSettings.self, from: Data(#"{"dayStartHour": 30}"#.utf8))
        #expect(late.dayStartHour == 12)
        let negative = try JSONDecoder().decode(UserSettings.self, from: Data(#"{"dayStartHour": -2}"#.utf8))
        #expect(negative.dayStartHour == 0)
    }

    @Test func aLiveChangeSurvivesARebase() {
        let base = AppState()
        var live = base
        live.settings.dayStartHour = 6
        #expect(base.rebased(onto: live, from: base, now: now).settings.dayStartHour == 6)
    }
}

struct LogicalDayPlannerContextTests {
    func now(at time: Date) throws -> String {
        let text = PlannerPrompt.userMessage(transcript: "x", context: PlannerContext(state: AppState(), now: time, calendar: newYork))
        let start = try #require(text.range(of: "<now>\n")?.upperBound)
        let end = try #require(text.range(of: "\n</now>")?.lowerBound)
        return String(text[start..<end])
    }

    @Test func afterMidnightTodayIsStillYesterday() throws {
        let text = try now(at: Night.halfPastMidnight)
        #expect(text.hasPrefix("Wednesday 2026-11-11 00:30 (America/New_York)\n"))
        #expect(text.contains(#"it's still Tuesday 2026-11-10 for them, and "tomorrow" means Wednesday 2026-11-11."#))
        #expect(text.contains("Days: Tue 2026-11-10 (today), Wed 2026-11-11 (tomorrow), Thu 2026-11-12, "))
        #expect(text.hasSuffix("Tue 2026-11-17"))
    }

    @Test func fromTheDayStartItsTheNewDay() throws {
        let text = try now(at: Night.dayStart)
        #expect(text == """
            Wednesday 2026-11-11 05:00 (America/New_York)
            Days: Wed 2026-11-11 (today), Thu 2026-11-12 (tomorrow), Fri 2026-11-13, Sat 2026-11-14, \
            Sun 2026-11-15, Mon 2026-11-16, Tue 2026-11-17, Wed 2026-11-18
            """)
    }

    @Test func beforeMidnightNothingNeedsExplaining() throws {
        let text = try now(at: Scenario.secondAt)
        #expect(!text.contains("still"))
        #expect(text.contains("Tue 2026-11-10 (today), Wed 2026-11-11 (tomorrow)"))
    }
}
