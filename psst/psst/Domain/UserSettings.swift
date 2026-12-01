//
//  UserSettings.swift
//  psst
//

import Foundation

// Everything you can change in Settings (or, from P1, by saying it). Stored in AppState.
nonisolated struct UserSettings: Equatable, Sendable {
    var speakReminders: Bool
    var graceMinutes: Int        // after the estimate runs out, before "overdue"
    var gapMinutes: Int          // minimum time between nudges (derail ignores it)
    var idleMinutes: Int         // no input this long = away
    var driftMinutes: Int        // off task this long = drift / derail
    var strictGraceSeconds: Int  // off a strict task this long → shield
    var offTaskKeywords: [String]   // global "always distracting"
    var fineKeywords: [String]      // global "always fine" (ignored in strict mode)
    var defaultFocusMode: FocusPolicy.Mode
    var useJev: Bool             // ask Jev about screens the lists don't decide (needs a TypeSafe key)
    var dayStartHour: Int        // a day starts at this hour, so "tomorrow" said at 00:30 is the day after you sleep
    var showsFloatingButton: Bool   // psst's button above every window, for a menu bar too full to show psst

    static let defaults = UserSettings(
        speakReminders: false,
        graceMinutes: 5, gapMinutes: 5, idleMinutes: 5, driftMinutes: 5,
        strictGraceSeconds: 20,
        offTaskKeywords: ["instagram", "tiktok", "reddit", "x.com", "twitter", "facebook", "netflix", "youtube.com"],
        fineKeywords: [],
        defaultFocusMode: .relaxed,
        useJev: true,
        dayStartHour: 5,
        showsFloatingButton: true)

    // What the Settings steppers allow, and what anything else is clamped to.
    static let minutesRange = 1...60
    static let dayStartHourRange = 0...12
    static let strictGraceRange = 5...120
}

nonisolated extension UserSettings {
    var grace: TimeInterval { TimeInterval(graceMinutes) * 60 }
    var gap: TimeInterval { TimeInterval(gapMinutes) * 60 }
    var idle: TimeInterval { TimeInterval(idleMinutes) * 60 }
    var drift: TimeInterval { TimeInterval(driftMinutes) * 60 }
    var strictGrace: TimeInterval { TimeInterval(strictGraceSeconds) }

    // "Instagram, x.com ," → ["instagram", "x.com"]. Keywords are matched lowercase.
    static func keywords(from text: String) -> [String] {
        text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
    }

    // Any number of minutes, as a setting can hold it: whole, and within `minutesRange`.
    static func clampedMinutes(_ value: Double) -> Int {
        guard value.isFinite else { return minutesRange.lowerBound }
        return min(max(Int(value.rounded()), minutesRange.lowerBound), minutesRange.upperBound)
    }

    // A keyword list with some added and some removed. Matched lowercase; the list keeps its
    // order, new ones go at the end, and none appears twice.
    static func keywords(_ list: [String], adding added: [String], removing removed: [String]) -> [String] {
        func normalized(_ keyword: String) -> String {
            keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        let removed = Set(removed.map(normalized))
        var seen = Set<String>()
        return (list + added).map(normalized).filter {
            !$0.isEmpty && !removed.contains($0) && seen.insert($0).inserted
        }
    }
}

// A missing key takes its default, so adding a setting later never needs a migration.
nonisolated extension UserSettings: Codable {
    private enum CodingKeys: String, CodingKey {
        case speakReminders, graceMinutes, gapMinutes, idleMinutes, driftMinutes, strictGraceSeconds
        case offTaskKeywords, fineKeywords, defaultFocusMode, useJev, dayStartHour, showsFloatingButton
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) throws -> T {
            try container.decodeIfPresent(T.self, forKey: key) ?? fallback
        }
        let defaults = UserSettings.defaults
        self.init(speakReminders: try value(.speakReminders, defaults.speakReminders),
                  graceMinutes: try value(.graceMinutes, defaults.graceMinutes),
                  gapMinutes: try value(.gapMinutes, defaults.gapMinutes),
                  idleMinutes: try value(.idleMinutes, defaults.idleMinutes),
                  driftMinutes: try value(.driftMinutes, defaults.driftMinutes),
                  strictGraceSeconds: try value(.strictGraceSeconds, defaults.strictGraceSeconds)
                      .clamped(to: UserSettings.strictGraceRange),
                  offTaskKeywords: try value(.offTaskKeywords, defaults.offTaskKeywords),
                  fineKeywords: try value(.fineKeywords, defaults.fineKeywords),
                  defaultFocusMode: try value(.defaultFocusMode, defaults.defaultFocusMode),
                  useJev: try value(.useJev, defaults.useJev),
                  dayStartHour: try value(.dayStartHour, defaults.dayStartHour)
                      .clamped(to: UserSettings.dayStartHourRange),
                  showsFloatingButton: try value(.showsFloatingButton, defaults.showsFloatingButton))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(speakReminders, forKey: .speakReminders)
        try container.encode(graceMinutes, forKey: .graceMinutes)
        try container.encode(gapMinutes, forKey: .gapMinutes)
        try container.encode(idleMinutes, forKey: .idleMinutes)
        try container.encode(driftMinutes, forKey: .driftMinutes)
        try container.encode(strictGraceSeconds, forKey: .strictGraceSeconds)
        try container.encode(offTaskKeywords, forKey: .offTaskKeywords)
        try container.encode(fineKeywords, forKey: .fineKeywords)
        try container.encode(defaultFocusMode, forKey: .defaultFocusMode)
        try container.encode(useJev, forKey: .useJev)
        try container.encode(dayStartHour, forKey: .dayStartHour)
        try container.encode(showsFloatingButton, forKey: .showsFloatingButton)
    }
}

nonisolated extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
