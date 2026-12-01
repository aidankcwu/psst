//
//  TimeResolverTests.swift
//  psstTests
//

import Foundation
import Testing
@testable import psst

struct TimeResolverTests {
    let newYork: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }()

    func local(_ time: String?, on day: String? = nil) -> TimeSpec {
        TimeSpec(kind: .local, date: day, time: time)
    }

    @Test func relative() {
        let spec = TimeSpec(kind: .relative, minutes: 40)
        #expect(TimeResolver.resolve(spec, now: now) == now + minutes(40))
    }

    @Test func localTimeIsTheNextTimeItComesAround() {
        #expect(TimeResolver.resolve(local("16:00"), now: now, calendar: utc) == date("2026-11-11T16:00:00Z"))
        #expect(TimeResolver.resolve(local("09:00"), now: now, calendar: utc) == date("2026-11-12T09:00:00Z"))
    }

    @Test func localTimeOnADate() {
        #expect(TimeResolver.resolve(local("09:30", on: "2026-11-13"), now: now, calendar: newYork)
                == date("2026-11-13T14:30:00Z"))
    }

    @Test func localDayOnlyIsTheStartOfThatDay() {
        #expect(TimeResolver.resolve(local(nil, on: "2026-11-12"), now: now, calendar: newYork)
                == date("2026-11-12T05:00:00Z"))
        #expect(TimeResolver.resolve(local("", on: "2026-11-12"), now: now, calendar: utc)
                == date("2026-11-12T00:00:00Z"))
    }

    @Test func zonedUsesThatZone() {
        // 12:00 UTC is 20:00 in Hong Kong, so the next 09:00 there is tomorrow.
        let spec = TimeSpec(kind: .zoned, time: "09:00", timezone: "Asia/Hong_Kong")
        #expect(TimeResolver.resolve(spec, now: now, calendar: newYork) == date("2026-11-12T01:00:00Z"))

        let dayOnly = TimeSpec(kind: .zoned, date: "2026-11-12", timezone: "Asia/Hong_Kong")
        #expect(TimeResolver.resolve(dayOnly, now: now) == date("2026-11-11T16:00:00Z"))
    }

    // US clocks fall back at 02:00 on Sunday 1 November 2026.
    @Test func acrossTheFallBack() {
        let saturdayNight = date("2026-11-01T03:30:00Z")   // 23:30 EDT, Saturday
        #expect(TimeResolver.resolve(local("09:00"), now: saturdayNight, calendar: newYork)
                == date("2026-11-01T14:00:00Z"))         // 09:00 EST: 10.5 h later for 9.5 h on the clock
        #expect(TimeResolver.resolve(local("09:00", on: "2026-11-01"), now: saturdayNight, calendar: newYork)
                == date("2026-11-01T14:00:00Z"))
        #expect(TimeResolver.resolve(local(nil, on: "2026-11-01"), now: saturdayNight, calendar: newYork)
                == date("2026-11-01T04:00:00Z"))         // midnight EDT
        #expect(TimeResolver.resolve(TimeSpec(kind: .relative, minutes: 600), now: saturdayNight, calendar: newYork)
                == saturdayNight + minutes(600))          // relative is absolute time
    }

    // And spring forward at 02:00 on Sunday 8 March 2026.
    @Test func acrossTheSpringForward() {
        #expect(TimeResolver.resolve(local(nil, on: "2026-03-08"), now: now, calendar: newYork)
                == date("2026-03-08T05:00:00Z"))         // midnight EST
        #expect(TimeResolver.resolve(local("12:00", on: "2026-03-08"), now: now, calendar: newYork)
                == date("2026-03-08T16:00:00Z"))         // noon EDT
    }

    @Test func malformedSpecsResolveToNothing() {
        #expect(TimeResolver.resolve(local("25:00"), now: now) == nil)
        #expect(TimeResolver.resolve(local("9am"), now: now) == nil)
        #expect(TimeResolver.resolve(local(nil), now: now) == nil)
        #expect(TimeResolver.resolve(local("09:00", on: "next week"), now: now) == nil)
        #expect(TimeResolver.resolve(TimeSpec(kind: .relative), now: now) == nil)
        #expect(TimeResolver.resolve(TimeSpec(kind: .zoned, time: "09:00", timezone: "Mars/Olympus"), now: now) == nil)
    }
}
