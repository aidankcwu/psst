//
//  BlockRules.swift
//  psst
//

import Foundation

// Why what's in front of you is blocked (DESIGN §7.6).
nonisolated enum BlockReason: Equatable, Sendable {
    case listed(String)        // on your Off task list, or the task's own block list: the entry that matched
    case shorts                // YouTube Shorts, while YouTube is open for something
    case offPurpose(String)    // the site is open, but for something else: what it's open for
    case similar(String)       // you blocked it for tasks like this one: the site
}

// When a site is blocked outright, rather than nudged about (DESIGN §7.6). Pure.
//
// While a task is running and you're not on a break, anything on your Off task list (or the task's
// block list) is blocked within a look or two, on relaxed and strict tasks alike: no settling, no grace.
// The task's own allow list still wins. Asking for time opens a site for a while (`liveAccess`); while
// it's open, YouTube Shorts are blocked, and so is anything the judge says isn't what it was opened for.
nonisolated enum BlockRules {
    // `purposeVerdict`: the judge's answer for this page against what an open site is for, nil while
    // it's unknown or there's no judge (then the page is let through).
    static func reason(for screen: Foreground, task: Commitment, state: AppState, onBreak: Bool, now: Date,
                       purposeVerdict: FocusVerdict? = nil) -> BlockReason? {
        guard !onBreak else { return nil }
        let policy = FocusPolicy.effective(for: task, settings: state.settings)
        if policy.allow.contains(where: { FocusEvaluator.matches($0, screen) }) { return nil }
        if let access = state.liveAccess(to: screen.allowEntry, for: task.id, now: now) {
            if screen.isShortVideo { return .shorts }
            if let purpose = access.purpose, purposeVerdict == .off, !isGenericPage(screen) { return .offPurpose(purpose) }
            return nil
        }
        if let hit = (policy.block + state.settings.offTaskKeywords).first(where: { FocusEvaluator.matches($0, screen) }) {
            return .listed(hit)
        }
        if let block = state.similarBlock(for: screen), state.isSimilar(task.id, to: block) == true {
            return .similar(block.site)
        }
        return nil
    }

    // A page that says nothing but the site's name ("Instagram" on instagram.com: the feed, your
    // profile, Saved): nothing to judge, and the way to what the site was opened for, so it passes.
    static func isGenericPage(_ screen: Foreground) -> Bool {
        guard let title = screen.title?.lowercased() else { return true }
        guard let host = screen.host else { return false }
        let name = host.split(separator: ".").dropLast().last.map(String.init)
        return title == name || title == host
    }

    // What the judge is asked about a page on an opened site: is it what the site was opened for?
    // Relaxed: only a page it's quite sure is something else is blocked. Getting to the thing (menus,
    // search, a profile) mustn't be.
    static func purposeQuestion(for screen: Foreground, task: Commitment, purpose: String) -> FocusQuestion {
        FocusQuestion(task: FocusTask(id: task.id, title: purpose, details: "Opened during “\(task.title)” for this only."),
                      policy: FocusPolicy(mode: .relaxed, scope: purpose), foreground: screen)
    }
}

// Asking to get past a block (DESIGN §7.6): what you said, and what Claude reads to decide.
nonisolated struct AccessRequest: Sendable {
    var task: Commitment
    var site: String              // the blocked site or app, as an allow entry
    var pageTitle: String?
    var reason: BlockReason
    var said: String
    var now: Date
    var log: [FocusLogEntry]      // the last few hours, oldest first
    var taskTitles: [UUID: String] = [:]   // for log entries about other tasks
    var calendar: Calendar = .current
}

// Claude's answer: time on the site for a purpose, a break, or no.
nonisolated struct AccessDecision: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case access, rest, no }

    var decision: Kind
    var minutes: Int?
    var purpose: String?
    var message: String

    static let accessMinutes = 1...60
    static let restMinutes = 1...30

    // Within the limits, whatever came back: no time for a no, a purpose only for access.
    var clamped: AccessDecision {
        var decision = self
        switch self.decision {
        case .access: decision.minutes = (minutes ?? 5).clamped(to: Self.accessMinutes)
        case .rest: decision.minutes = (minutes ?? 10).clamped(to: Self.restMinutes)
        case .no: decision.minutes = nil
        }
        if self.decision != .access { decision.purpose = nil }
        decision.purpose = decision.purpose?.trimmedNonEmpty
        return decision
    }
}
