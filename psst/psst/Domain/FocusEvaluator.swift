//
//  FocusEvaluator.swift
//  psst
//

import Foundation

nonisolated enum FocusVerdict: String, Equatable, Sendable {
    case on, off, unclear
}

// What the judge reads about the task: the same for every screen while the task doesn't change.
// Sub-items go by title only, so checking one off doesn't make it a new question.
nonisolated struct FocusTask: Hashable, Sendable {
    var id: UUID
    var title: String
    var details: String?
    var steps: [String]

    init(id: UUID, title: String, details: String? = nil, steps: [String] = []) {
        self.id = id
        self.title = title
        self.details = details
        self.steps = steps
    }

    init(_ task: Commitment) {
        self.init(id: task.id, title: task.title, details: task.details, steps: task.steps.map(\.title))
    }
}

// One screen, for one task under its policy: what the rules look at, and what Jev is asked.
nonisolated struct FocusQuestion: Hashable, Sendable {
    var task: FocusTask
    var policy: FocusPolicy
    var foreground: Foreground
}

// Where a judgement is remembered: the task (and what the judge reads of it), its focus policy, and
// the screen as the site (or the app, when there's no site) plus the normalized title. The same page
// in Arc and Chrome shares a verdict; a lecture and a music video on YouTube don't.
nonisolated struct FocusCacheKey: Hashable, Sendable {
    var task: FocusTask
    var policy: FocusPolicy
    var place: String
    var title: String?

    init(_ question: FocusQuestion) {
        task = question.task
        policy = question.policy
        place = question.foreground.host ?? question.foreground.app.lowercased()
        title = question.foreground.title?.lowercased()
    }
}

// Jev's answer: how likely the screen is on and off the task (they sum to about 1).
nonisolated struct FocusJudgement: Equatable, Sendable {
    var onTask: Double
    var offTask: Double
}

// What the rules make of a screen.
nonisolated enum FocusEvaluation: Equatable, Sendable {
    case ignore                                   // psst itself: keep what you had
    case decided(FocusVerdict, by: FocusRule)
    case pending                                  // ask the judge
}

// Which rule decided, for logs and tests. Keyword cases carry the entry that matched.
nonisolated enum FocusRule: Equatable, Sendable {
    case allowed(String)        // the task's allow list
    case blocked(String)        // the task's block list
    case offTaskKeyword(String) // your global "off task" list
    case fineKeyword(String)    // your global "always fine" list (relaxed tasks only)
    case cached                 // judged before
    case noJudge                // nobody to ask: Jev is off, or there's no key
}

// Whether a screen is part of the task (DESIGN §7.1). Pure: the rules, in order, then the mapping
// from Jev's probabilities to a verdict.
nonisolated enum FocusEvaluator {
    // Relaxed: off only when Jev is quite sure; strict: on only when it's fairly sure.
    static let onThreshold = 0.60
    static let offThreshold = 0.85

    // 1. psst itself → ignore
    // 2. the task's allow list → on
    // 3. the task's block list, or your off-task keywords → off
    // 4. relaxed only: your "always fine" keywords → on
    // 5. judged before → that verdict
    // 6. otherwise ask the judge, or with nobody to ask, the no-judge verdict for the mode
    static func evaluate(_ question: FocusQuestion, settings: UserSettings, ownBundleID: String?,
                         cached: (FocusCacheKey) -> FocusVerdict?, canAskJudge: Bool) -> FocusEvaluation {
        let foreground = question.foreground
        let policy = question.policy
        if isOwn(foreground, ownBundleID: ownBundleID) { return .ignore }
        if let hit = firstMatch(policy.allow, foreground) { return .decided(.on, by: .allowed(hit)) }
        if let hit = firstMatch(policy.block, foreground) { return .decided(.off, by: .blocked(hit)) }
        if let hit = firstMatch(settings.offTaskKeywords, foreground) { return .decided(.off, by: .offTaskKeyword(hit)) }
        if policy.mode == .relaxed, let hit = firstMatch(settings.fineKeywords, foreground) {
            return .decided(.on, by: .fineKeyword(hit))
        }
        if let verdict = cached(FocusCacheKey(question)) { return .decided(verdict, by: .cached) }
        return canAskJudge ? .pending : .decided(verdict(for: nil, mode: policy.mode), by: .noJudge)
    }

    // Jev's probabilities as a verdict. With no judgement (no judge, or it failed), relaxed is
    // unclear, which never nudges, and strict is off: strict means only what's known to be on task.
    static func verdict(for judgement: FocusJudgement?, mode: FocusPolicy.Mode) -> FocusVerdict {
        switch mode {
        case .relaxed:
            guard let judgement else { return .unclear }
            if judgement.offTask >= offThreshold { return .off }
            return judgement.onTask >= onThreshold ? .on : .unclear
        case .strict:
            guard let judgement else { return .off }
            return judgement.onTask >= onThreshold ? .on : .off
        }
    }

    static func isOwn(_ foreground: Foreground, ownBundleID: String?) -> Bool {
        ownBundleID != nil && foreground.bundleID == ownBundleID
    }

    // MARK: - Keywords

    private static func firstMatch(_ keywords: [String], _ foreground: Foreground) -> String? {
        keywords.first { matches($0, foreground) }
    }

    // A keyword with a dot is a site: it matches that site or one under it, so "x.com" matches
    // x.com and mobile.x.com but not netflix.com (or an app called exactly that, like draw.io).
    // Any other keyword matches the app name, the title or the site, ignoring case.
    static func matches(_ keyword: String, _ foreground: Foreground) -> Bool {
        let keyword = normalizedKeyword(keyword)
        guard !keyword.isEmpty else { return false }
        if keyword.contains(".") {
            if foreground.app.lowercased() == keyword { return true }
            guard let host = foreground.host else { return false }
            return host == keyword || host.hasSuffix("." + keyword)
        }
        return [foreground.app, foreground.title ?? "", foreground.host ?? ""]
            .contains { $0.localizedCaseInsensitiveContains(keyword) }
    }

    // How a keyword is compared and stored: lowercase, and a pasted address is just its site
    // ("https://www.arxiv.org/abs/1" → "arxiv.org").
    static func normalizedKeyword(_ keyword: String) -> String {
        var keyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for scheme in ["https://", "http://"] where keyword.hasPrefix(scheme) {
            keyword.removeFirst(scheme.count)
        }
        if keyword.hasPrefix("www.") { keyword.removeFirst(4) }
        if keyword.contains("."), let slash = keyword.firstIndex(of: "/") { keyword = String(keyword[..<slash]) }
        return keyword
    }
}
