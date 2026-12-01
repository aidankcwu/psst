//
//  NudgePrompt.swift
//  psst
//

import Foundation

// Every answer to a nudge or the shield (DESIGN §6.3). Each has one wording and one icon wherever it
// shows (a pop-up, its More… list, the shield, a notification), so you learn them once.
nonisolated enum NudgeChoice: Hashable, Sendable {
    case backToIt                  // asks again only after another full period off task
    case allowScreen               // "It's for this task": what's on screen counts for it from now on
    case takeBreak(minutes: Int)   // nothing off-task or over-time for that long, and the task's clock stops
    case switchTo(UUID)            // you're on another task in the session: it becomes the current one
    case done
    case moreTime(minutes: Int)
    case later
    case tomorrow
    case snooze(minutes: Int)      // a reminder, again in a while
    case dismiss                   // "Got it", "Not yet": nothing changes
    case blockForSimilar           // what's on screen is blocked now, and during tasks like this one

    // A notification button's identifier: "done", "moreTime:15".
    var identifier: String {
        switch self {
        case .backToIt: "backToIt"
        case .allowScreen: "allowScreen"
        case .takeBreak(let minutes): "takeBreak:\(minutes)"
        case .switchTo(let id): "switchTo:\(id.uuidString)"
        case .done: "done"
        case .moreTime(let minutes): "moreTime:\(minutes)"
        case .later: "later"
        case .tomorrow: "tomorrow"
        case .snooze(let minutes): "snooze:\(minutes)"
        case .dismiss: "dismiss"
        case .blockForSimilar: "blockForSimilar"
        }
    }

    init?(identifier: String) {
        let parts = identifier.split(separator: ":", maxSplits: 1).map(String.init)
        let minutes = parts.count == 2 ? Int(parts[1]) : nil
        switch (parts.first, minutes) {
        case ("backToIt", nil): self = .backToIt
        case ("allowScreen", nil): self = .allowScreen
        case ("takeBreak", let minutes?): self = .takeBreak(minutes: minutes)
        case ("done", nil): self = .done
        case ("moreTime", let minutes?): self = .moreTime(minutes: minutes)
        case ("later", nil): self = .later
        case ("tomorrow", nil): self = .tomorrow
        case ("snooze", let minutes?): self = .snooze(minutes: minutes)
        case ("dismiss", nil): self = .dismiss
        case ("blockForSimilar", nil): self = .blockForSimilar
        case ("switchTo", _):
            guard parts.count == 2, let id = UUID(uuidString: parts[1]) else { return nil }
            self = .switchTo(id)
        default: return nil
        }
    }
}

// An answer as a button says it.
nonisolated struct NudgeAnswer: Hashable, Sendable {
    var choice: NudgeChoice
    var label: String
}

// What a nudge offers, in three weights, never equal (DESIGN §6.3): the one answer psst expects (the
// filled button), the likeliest other one (plain text), and the rest under More… (small, gray), at
// most four rows, each one click with its default built in.
nonisolated struct NudgePrompt: Hashable, Sendable {
    var yes: NudgeAnswer
    var no: NudgeAnswer?
    var more: [NudgeRow] = []
    var close: NudgeChoice = .dismiss   // what ✕ means: "not now"

    static let maxMore = 5

    init(yes: NudgeAnswer, no: NudgeAnswer? = nil, more: [NudgeRow?] = [], close: NudgeChoice = .dismiss) {
        self.yes = yes
        self.no = no
        // What's already a button isn't repeated, and the list stays short.
        let shown = Set([yes.choice, no?.choice].compactMap { $0 })
        self.more = Array(more.compactMap { $0 }.filter { row in row.answer.map { !shown.contains($0.choice) } ?? true }
            .prefix(Self.maxMore))
        self.close = close
    }
}

// A row under More…. One click does `answer`. The faint ⌄ beside it offers `alternatives` (another
// length, Tomorrow). A row with a `list` instead opens it as one more step (which task you're on).
nonisolated struct NudgeRow: Hashable, Sendable {
    var icon: String
    var label: String
    var answer: NudgeAnswer?
    var alternatives: [NudgeAnswer] = []
    var list: [NudgeAnswer] = []

    // What the row shows at its right: its default, unless that's the row's own label ("10 min", "Later").
    var detail: String? {
        answer.flatMap { $0.label == label ? nil : $0.label }
    }
}

// The answers and rows every prompt is made of.
nonisolated extension NudgeAnswer {
    static let backToIt = NudgeAnswer(choice: .backToIt, label: "Back to it")
    static let forThisTask = NudgeAnswer(choice: .allowScreen, label: "It's for this task")
    static let takeABreak = NudgeAnswer(choice: .takeBreak(minutes: NudgeRow.breakLength), label: "Take a break")
    static let iAmDone = NudgeAnswer(choice: .done, label: "I'm done")
    static let gotIt = NudgeAnswer(choice: .dismiss, label: "Got it")

    static func moreTime(_ minutes: Int) -> NudgeAnswer {
        NudgeAnswer(choice: .moreTime(minutes: minutes), label: "+\(minutes) min")
    }

    static func breakFor(_ minutes: Int) -> NudgeAnswer {
        NudgeAnswer(choice: .takeBreak(minutes: minutes), label: "\(minutes) min")
    }
}

nonisolated extension NudgeRow {
    static let breakLength = 10            // one click on "Take a break"
    static let otherBreakLengths = [5, 15]
    static let maxTasks = 5

    static let backToIt = NudgeRow(icon: "arrow.uturn.backward", label: "Back to it", answer: .backToIt)
    static let takeABreak = NudgeRow(icon: "cup.and.saucer", label: "Take a break", answer: .breakFor(breakLength),
                                     alternatives: otherBreakLengths.map(NudgeAnswer.breakFor))
    static let doneWithIt = NudgeRow(icon: "checkmark.circle", label: "Done with it",
                                     answer: NudgeAnswer(choice: .done, label: "Done with it"))
    static let moveIt = NudgeRow(icon: "calendar", label: "Move it", answer: NudgeAnswer(choice: .later, label: "Later"),
                                 alternatives: [NudgeAnswer(choice: .tomorrow, label: "Tomorrow")])
    static let anotherAmount = NudgeRow(icon: "clock", label: "Another amount", answer: .moreTime(30),
                                        alternatives: [.moreTime(5), .moreTime(60)])

    // "Block reddit.com for tasks like this": only when psst knows what you're off task on.
    static func blockForSimilar(_ distraction: String?) -> NudgeRow? {
        distraction.map { site in
            NudgeRow(icon: "hand.raised", label: "Block \(site) for tasks like this",
                     answer: NudgeAnswer(choice: .blockForSimilar, label: "Block \(site) for tasks like this"))
        }
    }

    // "I'm on another task ›": the session's other unfinished tasks. None, no row.
    static func anotherTask(besides id: UUID, in state: AppState) -> NudgeRow? {
        let others = state.sessionTasks.filter { $0.id != id && !$0.isFinished }.prefix(maxTasks)
        guard !others.isEmpty else { return nil }
        return NudgeRow(icon: "arrow.left.arrow.right", label: "I'm on another task",
                        list: others.map { NudgeAnswer(choice: .switchTo($0.id), label: $0.title) })
    }
}
