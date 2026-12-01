//
//  TimeResolver.swift
//  psst
//

import Foundation

// TimeSpec → Date. All the clock and timezone math lives here, in code, never in the LLM.
nonisolated enum TimeResolver {
    static func resolve(_ spec: TimeSpec, now: Date, calendar: Calendar = .current) -> Date? {
        switch spec.kind {
        case .relative:
            guard let minutes = spec.minutes else { return nil }
            return now.addingTimeInterval(Double(minutes) * 60)
        case .local:
            return clockTime(spec, in: calendar.timeZone, now: now)
        case .zoned:
            guard let id = spec.timezone, let zone = TimeZone(identifier: id) else { return nil }
            return clockTime(spec, in: zone, now: now)
        }
    }

    // "HH:mm" on `spec.date`, or the next time that clock time comes around, in `zone`.
    // A date with no time is the start of that day.
    private static func clockTime(_ spec: TimeSpec, in zone: TimeZone, now: Date) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone

        let clock: (hour: Int, minute: Int)?
        if let time = spec.time, !time.isEmpty {
            guard let parsed = hourAndMinute(time) else { return nil }   // malformed, not "no time"
            clock = parsed
        } else {
            clock = nil
        }

        if let date = spec.date {
            let ymd = date.split(separator: "-").compactMap { Int($0) }
            guard ymd.count == 3 else { return nil }
            guard let clock else {
                // Via noon, so a zone whose midnight is skipped by DST still gets its real start of day.
                let noon = calendar.date(from: DateComponents(year: ymd[0], month: ymd[1], day: ymd[2], hour: 12))
                return noon.map { calendar.startOfDay(for: $0) }
            }
            return calendar.date(from: DateComponents(year: ymd[0], month: ymd[1], day: ymd[2],
                                                      hour: clock.hour, minute: clock.minute))
        }
        guard let clock else { return nil }
        return calendar.nextDate(after: now, matching: DateComponents(hour: clock.hour, minute: clock.minute),
                                 matchingPolicy: .nextTime)
    }

    private static func hourAndMinute(_ text: String) -> (hour: Int, minute: Int)? {
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) else { return nil }
        return (parts[0], parts[1])
    }
}
