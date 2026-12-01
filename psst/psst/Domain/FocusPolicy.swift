//
//  FocusPolicy.swift
//  psst
//

import Foundation

// What counts as on task for one task. nil on a task means the global defaults.
nonisolated struct FocusPolicy: Codable, Hashable, Sendable {
    enum Mode: String, Codable, Sendable { case relaxed, strict }

    // The task's own lists of sites and apps (FocusEvaluator.matches says how an entry matches).
    enum List: Sendable { case allow, block }

    var mode: Mode
    var scope: String?          // what counts as on task, in words ("personal AI")
    var allow: [String] = []    // extra allowed sites/apps for this task
    var block: [String] = []    // extra blocked sites/apps for this task
}

nonisolated extension FocusPolicy {
    // What a task is held to: its own focus, or the default mode with no scope and no lists.
    static func effective(for task: Commitment, settings: UserSettings) -> FocusPolicy {
        task.focus ?? FocusPolicy(mode: settings.defaultFocusMode)
    }

    subscript(list: List) -> [String] {
        get {
            switch list {
            case .allow: allow
            case .block: block
            }
        }
        set {
            switch list {
            case .allow: allow = newValue
            case .block: block = newValue
            }
        }
    }
}
