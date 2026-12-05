//
//  FocusLog.swift
//  psst
//

import Foundation

// What you've been let off with (DESIGN §7.6): time on a blocked site, breaks, and the asks that were
// turned down. It's what makes a grant real (the site stays open until it runs out) and what Claude
// reads when you ask again, so a third break in an hour isn't judged like the first. Kept for a week.
nonisolated struct FocusLogEntry: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case access    // a blocked site, opened for a while
        case rest      // a break: from a pop-up, the shield, or asked for
        case denied    // you asked, and the answer was no
    }

    var kind: Kind
    var at: Date
    var taskID: UUID?
    var site: String?       // the blocked site or app, as an allow entry ("youtube.com")
    var minutes: Int?
    var purpose: String?    // what an opened site is for; what's on it is judged against this
    var said: String?       // what you said when you asked

    init(kind: Kind, at: Date, taskID: UUID? = nil, site: String? = nil, minutes: Int? = nil,
         purpose: String? = nil, said: String? = nil) {
        self.kind = kind
        self.at = at
        self.taskID = taskID
        self.site = site
        self.minutes = minutes
        self.purpose = purpose
        self.said = said
    }

    var ends: Date? { minutes.map { at.addingTimeInterval(TimeInterval($0) * 60) } }
}

nonisolated extension AppState {
    static let focusLogDays = 7

    // Time on what's on screen for this task that hasn't run out: the latest grant for its site, if
    // it's still going. Matched the way the lists match, so a grant made from a page's title in a
    // browser psst couldn't read ("instagram") still covers it.
    func liveAccess(on screen: Foreground, for taskID: UUID, now: Date) -> FocusLogEntry? {
        focusLog.last { entry in
            entry.kind == .access && entry.taskID == taskID && entry.site.map { FocusEvaluator.matches($0, screen) } == true
        }
        .flatMap { entry in entry.ends.map { now < $0 } == true ? entry : nil }
    }

    // Any live grant for this task: what the floating button counts down.
    func liveAccess(for taskID: UUID, now: Date) -> FocusLogEntry? {
        focusLog.last { $0.kind == .access && $0.taskID == taskID && ($0.ends.map { now < $0 } ?? false) }
    }

    // The log since `start`, oldest first: what Claude reads.
    func focusLog(since start: Date) -> [FocusLogEntry] {
        focusLog.filter { $0.at >= start }
    }

    mutating func logFocus(_ entry: FocusLogEntry) {
        let cutoff = entry.at.addingTimeInterval(-TimeInterval(Self.focusLogDays) * 86_400)
        focusLog.removeAll { $0.at < cutoff }
        focusLog.append(entry)
    }
}

// "Block this site for tasks like this" (DESIGN §7.6): a site you blocked from an off-task pop-up or
// the shield, and the tasks you blocked it during. When it comes up during another task, Claude
// decides once whether that task is the same kind of work (`AppState.similarity`).
nonisolated struct SimilarTaskBlock: Codable, Equatable, Sendable, Identifiable {
    var id = UUID()
    var site: String           // as an allow entry: "reddit.com", or an app's name
    var examples: [String]     // the titles of the tasks it was blocked during
    var createdAt: Date
}

nonisolated extension AppState {
    static func similarityKey(_ block: SimilarTaskBlock, _ taskID: UUID) -> String {
        "\(block.id.uuidString):\(taskID.uuidString)"
    }

    // The block for this screen's site, if you made one.
    func similarBlock(for screen: Foreground) -> SimilarTaskBlock? {
        similarBlocks.first { FocusEvaluator.matches($0.site, screen) }
    }

    // Whether this task is like the ones the site was blocked during: nil until Claude has said.
    func isSimilar(_ taskID: UUID, to block: SimilarTaskBlock) -> Bool? {
        similarity[Self.similarityKey(block, taskID)]
    }

    // Blocked now for this task, and from now on for tasks like it.
    mutating func blockForSimilarTasks(_ site: String, during task: Commitment, now: Date) {
        if let index = similarBlocks.firstIndex(where: { $0.site == site }) {
            if !similarBlocks[index].examples.contains(task.title) { similarBlocks[index].examples.append(task.title) }
        } else {
            similarBlocks.append(SimilarTaskBlock(site: site, examples: [task.title], createdAt: now))
        }
        if let block = similarBlocks.first(where: { $0.site == site }) {
            similarity[Self.similarityKey(block, task.id)] = true
        }
    }

    mutating func recordSimilarity(_ similar: Bool, of taskID: UUID, to block: SimilarTaskBlock) {
        similarity[Self.similarityKey(block, taskID)] = similar
    }

    mutating func removeSimilarBlock(_ id: UUID) {
        similarBlocks.removeAll { $0.id == id }
        similarity = similarity.filter { !$0.key.hasPrefix(id.uuidString) }
    }
}
