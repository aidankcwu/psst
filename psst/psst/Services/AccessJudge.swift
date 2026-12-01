//
//  AccessJudge.swift
//  psst
//

import Foundation

// Decides whether to let you past a block (DESIGN §7.6). Behind a protocol so flows and tests never
// need the network.
nonisolated protocol AccessJudging: Sendable {
    func decide(_ request: AccessRequest) async throws -> AccessDecision
}

// One short Messages API call (ClaudeMessages), at low effort: a judgment, not a plan, and you're
// waiting at a blocked screen.
nonisolated struct ClaudeAccessJudge: AccessJudging {
    var credentials: @Sendable () -> AnthropicCredentials? = { AnthropicCredentials.current() }
    var session: URLSession = .shared
    var timeout: TimeInterval = 45

    @concurrent
    func decide(_ request: AccessRequest) async throws -> AccessDecision {
        guard let credentials = credentials() else { throw PlannerError.noAPIKey }
        let urlRequest = try ClaudeMessages.request(system: AccessPrompt.system, user: AccessPrompt.userMessage(request),
                                                    schema: AccessPrompt.schema, effort: "low", maxTokens: 4000,
                                                    credentials: credentials, timeout: timeout)
        let (data, status) = try await ClaudeMessages.send(urlRequest, session: session, log: Log.focus)
        return try Self.decision(from: data, status: status)
    }

    static func decision(from data: Data, status: Int) throws -> AccessDecision {
        let json = try ClaudeMessages.text(from: data, status: status)
        do {
            return try JSONDecoder().decode(AccessDecision.self, from: Data(json.utf8)).clamped
        } catch {
            throw PlannerError.unreadable(String(describing: error))
        }
    }
}

// What Claude is told.
nonisolated enum AccessPrompt {
    static let system = """
    You are the gatekeeper in psst, a focus app its user built for themselves and asked to be strict. \
    While they work on a task, sites like Instagram and YouTube are blocked. They hit a block and are \
    asking to get past it. Decide one of three things.

    "access": the site helps with the task right now. "I need a saved reel that explains recursion for \
    this homework" or "the lecture for tomorrow's test is on YouTube" qualify. Give the shortest time \
    that does what they said: finding one thing takes 2 to 5 minutes; watching a lecture or tutorial \
    takes about its length if they say it, otherwise 20 to 30 minutes; never more than 60. Write \
    `purpose`: what the site is open for, specific enough to judge each page they visit against it \
    ("the floating point lecture for COMP 222", "finding the saved reel about recursion"). psst blocks \
    the site again if they wander off to anything else on it.

    "rest": they want a break, or just don't feel like working ("I'm tired", "I feel lazy and want to \
    scroll for a bit"). That's fine now and then: a break after a real stretch of work is healthy. Give \
    5 to 15 minutes, usually 10. Turn it down when breaks are coming too often for the work in between, \
    or one just ended; judge that from <recent>. There's no fixed count: a second break after an hour \
    of work is fine, a third in forty minutes isn't.

    "no": the reason doesn't hold up (the site doesn't serve this task), it's a break when breaks have \
    been too frequent, or it's the same ask that was just turned down, reworded.

    Be fair and firm. Read what they said generously when it plausibly fits the task and skeptically \
    when it's a stretch. Notice when they're asking again for something given or refused minutes ago.

    `message`: one short sentence to them, second person, plain and warm, no lecturing. Name the time \
    when you give some. For example: "3 minutes to find the reel." "Take 10, you've earned it." "You \
    had a break 15 minutes ago. Back to COMP 215." `minutes`: null for "no". `purpose`: null unless \
    "access".
    """

    static let schema: JSONValue = [
        "type": "object",
        "additionalProperties": false,
        "required": ["decision", "minutes", "purpose", "message"],
        "properties": [
            "decision": ["type": "string", "enum": ["access", "rest", "no"]],
            "minutes": ["anyOf": [["type": "integer"], ["type": "null"]]],
            "purpose": ["anyOf": [["type": "string"], ["type": "null"]]],
            "message": ["type": "string"],
        ],
    ]

    // The task, what's blocked and why, the last few hours, and what they said.
    static func userMessage(_ request: AccessRequest) -> String {
        let calendar = request.calendar
        func time(_ date: Date) -> String {
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        }
        let task = request.task
        var taskLines = ["Title: \(task.title)"]
        if let details = task.details?.trimmedNonEmpty { taskLines.append("Notes: \(details)") }
        if !task.steps.isEmpty { taskLines.append("Sub-items: " + task.steps.map(\.title).joined(separator: "; ")) }
        let worked = Int((task.activeTime / 60).rounded())
        taskLines.append(task.estimate.map { "Estimate: \(Int(($0 / 60).rounded())) min, worked so far: \(worked) min" }
                         ?? "No estimate, worked so far: \(worked) min")

        let blocked = switch request.reason {
        case .listed: "\(request.site), which is on their always-blocked list"
        case .shorts: "YouTube Shorts. YouTube is open for something else, and Shorts never count"
        case .offPurpose(let purpose): "a page on \(request.site) that isn't what it's open for (\(purpose))"
        case .similar(let site): "\(site), which they blocked for tasks like this one"
        }

        var recent = request.log.map { entry -> String in
            let task = entry.taskID.flatMap { request.taskTitles[$0] }.map { " during \($0)" } ?? ""
            let said = entry.said.map { ": \"\($0)\"" } ?? ""
            switch entry.kind {
            case .access:
                return "- \(time(entry.at)) gave \(entry.minutes ?? 0) min on \(entry.site ?? "a site")\(task)"
                    + (entry.purpose.map { " for \($0)" } ?? "") + said
            case .rest:
                return "- \(time(entry.at)) break of \(entry.minutes ?? 0) min\(task)\(said)"
            case .denied:
                return "- \(time(entry.at)) turned down an ask for \(entry.site ?? "a site")\(task)\(said)"
            }
        }
        if recent.isEmpty { recent = ["- nothing given or asked in the last few hours"] }
        let lastBreak = request.log.last { $0.kind == .rest }
        let sinceBreak = lastBreak.flatMap(\.ends).map { Int(request.now.timeIntervalSince($0) / 60) }
        recent.append(sinceBreak.map { "Minutes since the last break ended: \(max(0, $0))." }
                      ?? "No break in the last few hours.")

        return """
        <now>\(time(request.now))</now>
        <task>
        \(taskLines.joined(separator: "\n"))
        </task>
        <blocked>\(blocked)</blocked>
        <page_title>\(request.pageTitle ?? "unknown")</page_title>
        <recent>
        \(recent.joined(separator: "\n"))
        </recent>
        <they_said>\(request.said)</they_said>
        """
    }
}

// Whether a task is the same kind of work as the ones you blocked a site during (DESIGN §7.6), so the
// site should be blocked during it too. Asked once per task and block; the answer is kept.
nonisolated protocol TaskSimilarityJudging: Sendable {
    func isSimilar(_ task: Commitment, to block: SimilarTaskBlock) async throws -> Bool
}

nonisolated struct ClaudeSimilarityJudge: TaskSimilarityJudging {
    var credentials: @Sendable () -> AnthropicCredentials? = { AnthropicCredentials.current() }
    var session: URLSession = .shared
    var timeout: TimeInterval = 45

    static let system = """
    psst is a focus app its user built for themselves. They blocked a site while doing some tasks and \
    asked for it to be blocked during tasks like those too. Decide whether the new task is the same \
    kind of work: the same sort of focused work (homework for a class, coding, writing, studying), not \
    necessarily the same topic. Answer false when the new task is a different kind of work, or when it \
    plausibly needs the site itself (posting on Instagram for the startup, researching a video on YouTube).
    """

    static let schema: JSONValue = [
        "type": "object",
        "additionalProperties": false,
        "required": ["similar"],
        "properties": ["similar": ["type": "boolean"]],
    ]

    static func userMessage(_ task: Commitment, _ block: SimilarTaskBlock) -> String {
        var lines = ["Title: \(task.title)"]
        if let details = task.details?.trimmedNonEmpty { lines.append("Notes: \(details)") }
        if !task.steps.isEmpty { lines.append("Sub-items: " + task.steps.map(\.title).joined(separator: "; ")) }
        return """
        <site>\(block.site)</site>
        <blocked_during>
        \(block.examples.map { "- \($0)" }.joined(separator: "\n"))
        </blocked_during>
        <new_task>
        \(lines.joined(separator: "\n"))
        </new_task>
        """
    }

    @concurrent
    func isSimilar(_ task: Commitment, to block: SimilarTaskBlock) async throws -> Bool {
        guard let credentials = credentials() else { throw PlannerError.noAPIKey }
        let request = try ClaudeMessages.request(system: Self.system, user: Self.userMessage(task, block),
                                                 schema: Self.schema, effort: "low", maxTokens: 2000,
                                                 credentials: credentials, timeout: timeout)
        let (data, status) = try await ClaudeMessages.send(request, session: session, log: Log.focus)
        return try Self.answer(from: data, status: status)
    }

    static func answer(from data: Data, status: Int) throws -> Bool {
        struct Answer: Decodable { var similar: Bool }
        let json = try ClaudeMessages.text(from: data, status: status)
        do {
            return try JSONDecoder().decode(Answer.self, from: Data(json.utf8)).similar
        } catch {
            throw PlannerError.unreadable(String(describing: error))
        }
    }
}
