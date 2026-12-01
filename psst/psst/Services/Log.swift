//
//  Log.swift
//  psst
//

import Foundation
import os

// Unified logging, one category per area. Read with Console.app or `log stream --subsystem io.github.aidankcwu.psst`.
nonisolated enum Log {
    private static let subsystem = Bundle.main.bundleIdentifier ?? "io.github.aidankcwu.psst"

    static let planner = Logger(subsystem: subsystem, category: "planner")
    static let focus = Logger(subsystem: subsystem, category: "focus")
    static let nudge = Logger(subsystem: subsystem, category: "nudge")
    static let speech = Logger(subsystem: subsystem, category: "speech")
    static let store = Logger(subsystem: subsystem, category: "store")
}
