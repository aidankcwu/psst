//
//  JevJudge.swift
//  psst
//

import Foundation
import os

// Judges a screen the rules couldn't decide. Behind a protocol so FocusMonitor and its tests never
// need the network.
nonisolated protocol RelevanceJudge: Sendable {
    // nil when there's no answer (an error, a timeout, still rate limited after a retry):
    // FocusEvaluator's no-judge verdict applies, and nothing is cached.
    func judge(_ question: FocusQuestion) async -> FocusJudgement?
}

// TypeSafe's Jev (the System One API, DESIGN §7.2): one choice question per screen, on_task or
// off_task, over plain HTTPS (there's no Swift SDK). Jev's probabilities become a verdict in
// FocusEvaluator, by the task's mode.
nonisolated struct JevJudge: RelevanceJudge {
    static let endpoint = URL(string: "https://api.typesafe.ai/v1/systemone")!
    // Pinned, so a moving alias (jev-latest) can't shift answers under the thresholds tuned for it.
    static let model = "jev-1.14.0"
    static let questionName = "focus"   // ours alone: Jev never sees it, so `instructions` says it all
    static let retryStatuses: Set<Int> = [429, 529]   // rate limited, overloaded
    static let maxRetryWait: TimeInterval = 5          // asked to wait longer, it's not worth it

    var apiKey: String
    var session: URLSession = .shared
    var timeout: TimeInterval = 5
    var pause: @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }

    @concurrent
    func judge(_ question: FocusQuestion) async -> FocusJudgement? {
        let request = Self.request(for: question, apiKey: apiKey, timeout: timeout)
        let started = ContinuousClock.now
        for attempt in 1...2 {
            do {
                let (data, response) = try await session.data(for: request)
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? 0
                if attempt == 1, Self.retryStatuses.contains(status) {
                    let wait = Self.retryWait(after: http)
                    if wait <= Self.maxRetryWait {
                        Log.focus.notice("Jev answered \(status), retrying in \(wait, format: .fixed(precision: 2)) s")
                        await pause(wait)
                        continue
                    }
                }
                let answer = try Self.answer(from: data, status: status)
                log(answer, for: question, since: started)
                return answer.judgement
            } catch {
                let reason = (error as? JevError)?.description ?? error.localizedDescription
                Log.focus.error("Jev failed: \(reason, privacy: .public)")
                return nil
            }
        }
        return nil
    }

    // Timings, the model that answered and what it cost; the screen itself only in private logs.
    private func log(_ answer: Answer, for question: FocusQuestion, since started: ContinuousClock.Instant) {
        let elapsed = (ContinuousClock.now - started).components
        let milliseconds = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) * 1e-15
        let tokens = answer.inputTokens.map(String.init) ?? "?"
        Log.focus.info("""
            Jev \(answer.model, privacy: .public) in \(milliseconds, format: .fixed(precision: 0)) ms, \
            \(tokens, privacy: .public) input tokens: on \(answer.judgement.onTask, format: .fixed(precision: 2)), \
            off \(answer.judgement.offTask, format: .fixed(precision: 2))
            """)
        Log.focus.debug("Jev judged \(question.foreground.label, privacy: .private): \(question.foreground.title ?? "", privacy: .private)")
        if answer.model != Self.model {
            Log.focus.notice("Jev answered as \(answer.model, privacy: .public), not the pinned \(Self.model, privacy: .public)")
        }
    }

    // MARK: - Request

    static func request(for question: FocusQuestion, apiKey: String, timeout: TimeInterval = 5) -> URLRequest {
        var request = URLRequest(url: endpoint, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(body(for: question).serialized.utf8)
        return request
    }

    // The body, keys in the order written. Jev reads it as text, and the order of a choice's options can
    // sway it toward the first, so on_task goes first: when Jev leans, it leans calm.
    static func body(for question: FocusQuestion) -> OrderedJSON {
        let foreground = question.foreground
        return [
            "model": .string(model),
            "state": [
                "app": .string(foreground.app),
                "window_title": foreground.title.map(OrderedJSON.string),
                "site": foreground.host.map(OrderedJSON.string),
            ],
            "questions": [
                questionName: [
                    "type": "choice",
                    "instructions": instructions(for: question),
                    "criteria": [
                        "on_task": .string(onTaskCriterion),
                        "off_task": .string(offTaskCriterion),
                    ],
                ],
            ],
        ]
    }

    // The whole question: Jev sees neither the question's name nor anything else about psst.
    static func instructions(for question: FocusQuestion) -> OrderedJSON {
        let task = question.task
        let policy = question.policy
        return [
            "question": """
                Is the person working on their task right now? Decide only from what is on their screen: \
                the app in front (`app`), its window or tab title (`window_title`) and the website, if any (`site`).
                """,
            "task": [
                "title": .string(task.title),
                "description": task.details.map(OrderedJSON.string),
                "sub_items": task.steps.isEmpty ? nil : .array(task.steps.map(OrderedJSON.string)),
            ],
            "focus_scope": policy.scope.map { .string("In the person's own words, what counts as on task: \($0)") },
            "mode": .string(policy.mode.rawValue),
            "mode_meaning": .string(policy.mode == .strict
                ? "The person asked to be held to this task: only what serves it counts as on task."
                : "What serves this task counts as on task; anything else is off task."),
            "on_task_includes": [
                "Doing the task itself, or one of its sub-items.",
                "Background research, documentation and reference material for it.",
                "Lectures, tutorials, courses and videos about its subject, on any site, YouTube included.",
                "The tools used to do it, such as a code editor, terminal, notes, documents or files.",
            ],
            "off_task_includes": [
                "Entertainment, social media, games, shopping, news or chat that isn't about the task's subject.",
                "Work on something else.",
            ],
        ]
    }

    static let onTaskCriterion = """
        Working on this task, or on something that directly serves it: its research, documentation or \
        reference material, a lecture or video about its subject, or a tool used to do it.
        """
    static let offTaskCriterion = """
        Something unrelated to this task, such as entertainment, social media, shopping, news, or other work.
        """

    // MARK: - Response

    struct Answer: Equatable, Sendable {
        var judgement: FocusJudgement
        var model: String
        var inputTokens: Int?
    }

    // {"model", "answers": {"focus": {"type": "choice", "choice", "confidence", "probabilities": {...}}},
    //  "usage": {"input_tokens", "output_tokens"}}. Errors are {"detail": "…" | {"message"} | [{"msg"}]}.
    static func answer(from data: Data, status: Int) throws -> Answer {
        guard status == 200 else {
            throw JevError.http(status, errorMessage(in: data))
        }
        let response: Response
        do {
            // No key strategy: snake-case decoding would rewrite the option names in `probabilities` too.
            response = try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw JevError.unreadable(String(describing: error))
        }
        guard let answer = response.answers[questionName], answer.type == "choice",
              let probabilities = answer.probabilities,
              probabilities["on_task"] != nil || probabilities["off_task"] != nil else {
            throw JevError.noAnswer
        }
        let onTask = probabilities["on_task"] ?? 0
        let offTask = probabilities["off_task"] ?? 1 - onTask
        return Answer(judgement: FocusJudgement(onTask: onTask, offTask: offTask), model: response.model,
                      inputTokens: response.usage?.inputTokens)
    }

    static func errorMessage(in data: Data) -> String {
        guard let detail = (try? JSONDecoder().decode(JSONValue.self, from: data))?["detail"] else {
            return String(decoding: data.prefix(300), as: UTF8.self)
        }
        switch detail {
        case .string(let message):
            return message
        case .object:
            if case .string(let message)? = detail["message"] { return message }
            if case .string(let type)? = detail["error_type"] { return type }
        case .array(let items):
            let messages = items.compactMap { item -> String? in
                if case .string(let message)? = item["msg"] { message } else { nil }
            }
            if !messages.isEmpty { return messages.joined(separator: "; ") }
        default:
            break
        }
        return String(decoding: data.prefix(300), as: UTF8.self)
    }

    private struct Response: Decodable {
        struct ChoiceAnswer: Decodable {
            var type: String
            var choice: String?
            var confidence: Double?
            var probabilities: [String: Double]?

            enum CodingKeys: String, CodingKey { case type, choice, confidence, probabilities }
        }

        struct Usage: Decodable {
            var inputTokens: Int?
            var outputTokens: Int?

            enum CodingKeys: String, CodingKey { case inputTokens = "input_tokens", outputTokens = "output_tokens" }
        }

        var model: String
        var answers: [String: ChoiceAnswer]
        var usage: Usage?

        enum CodingKeys: String, CodingKey { case model, answers, usage }
    }

    // MARK: - Retries

    // How long to wait before retrying a 429 or 529: what the response asks for (`retry-after-ms`, or
    // `retry-after` in seconds), else half a second plus a little jitter so retries don't line up.
    static func retryWait(after response: HTTPURLResponse?, jitter: Double = .random(in: 0...0.25)) -> TimeInterval {
        func header(_ name: String) -> Double? {
            response?.value(forHTTPHeaderField: name)
                .flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                .flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        }
        if let milliseconds = header("retry-after-ms") { return milliseconds / 1000 }
        if let seconds = header("retry-after") { return seconds }
        return 0.5 + jitter
    }
}

nonisolated enum JevError: Error, Equatable, CustomStringConvertible {
    case http(Int, String)
    case unreadable(String)
    case noAnswer          // a reply without our question's probabilities

    var description: String {
        switch self {
        case .http(let status, let message): "HTTP \(status): \(message.prefix(300))"
        case .unreadable(let detail): "unreadable reply: \(detail.prefix(300))"
        case .noAnswer: "the reply had no answer to the focus question"
        }
    }
}

// JSON whose object keys go out in the order they're written, which JSONEncoder doesn't promise.
// Strings, lists and objects are all a request to Jev needs.
nonisolated enum OrderedJSON: Equatable, Sendable {
    case string(String)
    case array([OrderedJSON])
    case object([Member])

    struct Member: Equatable, Sendable {
        var key: String
        var value: OrderedJSON
    }

    var serialized: String {
        var out = ""
        write(into: &out)
        return out
    }

    private func write(into out: inout String) {
        switch self {
        case .string(let text):
            Self.quote(text, into: &out)
        case .array(let items):
            out += "["
            for (index, item) in items.enumerated() {
                if index > 0 { out += "," }
                item.write(into: &out)
            }
            out += "]"
        case .object(let members):
            out += "{"
            for (index, member) in members.enumerated() {
                if index > 0 { out += "," }
                Self.quote(member.key, into: &out)
                out += ":"
                member.value.write(into: &out)
            }
            out += "}"
        }
    }

    private static func quote(_ text: String, into out: inout String) {
        out += "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where scalar.value < 0x20: out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
    }
}

nonisolated extension OrderedJSON: ExpressibleByStringLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(arrayLiteral elements: OrderedJSON...) { self = .array(elements) }

    // Members in the order written; a nil value leaves its key out.
    init(dictionaryLiteral elements: (String, OrderedJSON?)...) {
        self = .object(elements.compactMap { key, value in value.map { Member(key: key, value: $0) } })
    }
}
