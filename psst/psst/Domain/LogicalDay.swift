//
//  LogicalDay.swift
//  psst
//

import Foundation

// Days as you live them rather than as the calendar counts them (DESIGN §4). A day starts at
// `UserSettings.dayStartHour` (5:00 by default), so at 00:30 on Wednesday it's still Tuesday:
// "tomorrow" means Wednesday, the day after you sleep, and Wednesday's day items wait until 5:00.
//
// A day is given as the start of its calendar date (local midnight), the form a `.day` schedule
// stores, so a logical day and a day item compare directly.
nonisolated extension Calendar {
    // The day `moment` belongs to: its own date, or the date before if it's earlier than the day start.
    // Read from the clock hour, so a DST change can't move the boundary.
    func logicalDay(for moment: Date, dayStartHour: Int) -> Date {
        let midnight = startOfDay(for: moment)
        return component(.hour, from: moment) < dayStartHour ? day(byAdding: -1, to: midnight) : midnight
    }

    func logicalToday(now: Date, dayStartHour: Int) -> Date {
        logicalDay(for: now, dayStartHour: dayStartHour)
    }

    func logicalTomorrow(now: Date, dayStartHour: Int) -> Date {
        day(byAdding: 1, to: logicalToday(now: now, dayStartHour: dayStartHour))
    }

    // How far `day` (any moment on a calendar date) is from today: 0 today, 1 tomorrow, -1 yesterday.
    func logicalDayOffset(of day: Date, now: Date, dayStartHour: Int) -> Int {
        let today = logicalToday(now: now, dayStartHour: dayStartHour)
        return (ordinality(of: .day, in: .era, for: day) ?? 0) - (ordinality(of: .day, in: .era, for: today) ?? 0)
    }

    // The start of the date `count` days from `day`'s. Counted from noon, so a midnight that DST
    // skips can't land it on the wrong date.
    func day(byAdding count: Int, to day: Date) -> Date {
        let noon = date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day
        return startOfDay(for: date(byAdding: .day, value: count, to: noon) ?? noon)
    }
}

nonisolated extension Schedule {
    // The day it falls on, for grouping: a day item is its own date; a timed one is the logical day
    // of its time, so a 1:00 AM reminder belongs with the evening before.
    func logicalDay(calendar: Calendar, dayStartHour: Int) -> Date {
        switch self {
        case .day(let day): calendar.startOfDay(for: day)
        case .at(let date), .whenBack(let date, _): calendar.logicalDay(for: date, dayStartHour: dayStartHour)
        }
    }
}
