//
//  TimeSpec.swift
//  psst
//

import Foundation

// A time as the LLM describes it. The LLM never does clock or timezone math;
// it says *what* you meant, and `TimeResolver` turns that into a real Date.
nonisolated struct TimeSpec: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case relative   // "in 40 minutes"
        case local      // "at 4pm", "tomorrow at 9", "tomorrow"
        case zoned      // "when it's 9am in Hong Kong"
    }

    var kind: Kind
    var minutes: Int?       // relative: minutes from now
    var date: String?       // "YYYY-MM-DD"; nil = next time `time` comes around
    var time: String?       // "HH:mm", 24h; nil with a date = that whole day (a day item)
    var timezone: String?   // IANA name, zoned only
}

nonisolated extension TimeSpec {
    static func relative(minutes: Int) -> TimeSpec {
        TimeSpec(kind: .relative, minutes: minutes)
    }

    // A clock time on a date, the next time a clock time comes around (no date), or a whole day (no time).
    static func local(date: String? = nil, time: String? = nil) -> TimeSpec {
        TimeSpec(kind: .local, date: date, time: time)
    }

    static func zoned(_ timezone: String, date: String? = nil, time: String? = nil) -> TimeSpec {
        TimeSpec(kind: .zoned, date: date, time: time, timezone: timezone)
    }
}
