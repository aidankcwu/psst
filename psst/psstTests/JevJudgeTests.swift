//
//  JevJudgeTests.swift
//  psstTests
//

import Foundation
import Synchronization
import Testing
@testable import psst

// The §11 case: studying floating point, on a YouTube lecture about it.
let lectureQuestion = FocusQuestion(
    task: FocusTask(id: UUID(), title: "Study for COMP 222 test on floating point", details: "Chapters 2 and 3",
                    steps: ["Review IEEE 754", "Practice problems"]),
    policy: FocusPolicy(mode: .strict, scope: "floating point"),
    foreground: Foreground(app: "Google Chrome", bundleID: "com.google.Chrome",
                           title: "Floating Point Representation - CS Lecture", host: "youtube.com"))

struct JevRequestTests {
    // Every key, depth first, in the order it's sent.
    func keyPaths(_ json: OrderedJSON, _ prefix: String = "") -> [String] {
        guard case .object(let members) = json else { return [] }
        return members.flatMap { member -> [String] in
            let path = prefix.isEmpty ? member.key : "\(prefix).\(member.key)"
            return [path] + keyPaths(member.value, path)
        }
    }

    func object(_ data: Data?) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data ?? Data()) as? [String: Any])
    }

    @Test func theRequestFollowsTheContract() throws {
        let request = JevJudge.request(for: lectureQuestion, apiKey: "ts-test")
        #expect(request.url == URL(string: "https://api.typesafe.ai/v1/systemone"))
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer ts-test")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.timeoutInterval == 5)

        let body = try object(request.httpBody)
        #expect(body["model"] as? String == "jev-1.14.0")
        let state = try #require(body["state"] as? [String: String])
        #expect(state == ["app": "Google Chrome", "window_title": "Floating Point Representation - CS Lecture",
                          "site": "youtube.com"])
        let questions = try #require(body["questions"] as? [String: Any])
        let focus = try #require(questions["focus"] as? [String: Any])
        #expect(focus["type"] as? String == "choice")
        let criteria = try #require(focus["criteria"] as? [String: String])
        #expect(criteria == ["on_task": JevJudge.onTaskCriterion, "off_task": JevJudge.offTaskCriterion])

        let instructions = try #require(focus["instructions"] as? [String: Any])
        let task = try #require(instructions["task"] as? [String: Any])
        #expect(task["title"] as? String == "Study for COMP 222 test on floating point")
        #expect(task["description"] as? String == "Chapters 2 and 3")
        #expect(task["sub_items"] as? [String] == ["Review IEEE 754", "Practice problems"])
        #expect(instructions["focus_scope"] as? String == "In the person's own words, what counts as on task: floating point")
        #expect(instructions["mode"] as? String == "strict")
        let includes = try #require(instructions["on_task_includes"] as? [String])
        #expect(includes.contains { $0.contains("Lectures") && $0.contains("YouTube") })
        #expect(includes.contains { $0.contains("research") && $0.contains("documentation") && $0.contains("reference") })
        #expect(includes.contains { $0.contains("tools") })
    }

    // The keys and their order are the contract: on_task must come first (Jev leans to the first option).
    @Test func theKeysGoOutInOrder() {
        #expect(keyPaths(JevJudge.body(for: lectureQuestion)) == [
            "model",
            "state", "state.app", "state.window_title", "state.site",
            "questions", "questions.focus", "questions.focus.type",
            "questions.focus.instructions",
            "questions.focus.instructions.question",
            "questions.focus.instructions.task",
            "questions.focus.instructions.task.title",
            "questions.focus.instructions.task.description",
            "questions.focus.instructions.task.sub_items",
            "questions.focus.instructions.focus_scope",
            "questions.focus.instructions.mode",
            "questions.focus.instructions.mode_meaning",
            "questions.focus.instructions.on_task_includes",
            "questions.focus.instructions.off_task_includes",
            "questions.focus.criteria", "questions.focus.criteria.on_task", "questions.focus.criteria.off_task",
        ])
        let text = JevJudge.body(for: lectureQuestion).serialized
        #expect(text.hasPrefix(#"{"model":"jev-1.14.0","state":{"app":"Google Chrome","window_title":"Floating Point Representation - CS Lecture","site":"youtube.com"},"questions":{"focus":{"type":"choice","instructions":{"question":"#))
        #expect(text.hasSuffix(#""criteria":{"on_task":"\#(JevJudge.onTaskCriterion)","off_task":"\#(JevJudge.offTaskCriterion)"}}}}"#))
    }

    @Test func whatIsntKnownIsLeftOut() {
        let bare = FocusQuestion(task: FocusTask(id: UUID(), title: "Do Duolingo"), policy: FocusPolicy(mode: .relaxed),
                                 foreground: Foreground(app: "Finder"))
        let paths = keyPaths(JevJudge.body(for: bare))
        #expect(paths.filter { $0.hasPrefix("state.") } == ["state.app"])
        #expect(!paths.contains("questions.focus.instructions.task.description"))
        #expect(!paths.contains("questions.focus.instructions.task.sub_items"))
        #expect(!paths.contains("questions.focus.instructions.focus_scope"))
        #expect(paths.contains("questions.focus.instructions.mode"))
    }

    @Test func theWriterProducesValidEscapedJSON() throws {
        let tricky = "Quote \" backslash \\ newline\n tab\t bell\u{07} emoji 🎧 slash / unicode é"
        let json: OrderedJSON = ["text": .string(tricky), "list": ["a", .string("b\"c")], "nested": ["k": "v"]]
        let parsed = try #require(try JSONSerialization.jsonObject(with: Data(json.serialized.utf8)) as? [String: Any])
        #expect(parsed["text"] as? String == tricky)
        #expect(parsed["list"] as? [String] == ["a", "b\"c"])
        #expect(parsed["nested"] as? [String: String] == ["k": "v"])
        #expect(json.serialized.hasPrefix(#"{"text":"Quote \" backslash \\ newline\n tab\t bell\u0007"#))
    }
}

struct JevResponseTests {
    @Test func theFixtureAnswerDecodes() throws {
        let answer = try JevJudge.answer(from: try Fixture.data("jev/answer.json"), status: 200)
        // Read by the option names as sent: no key strategy rewrote "on_task" or "off_task".
        #expect(answer.judgement == FocusJudgement(onTask: 0.92, offTask: 0.08))
        #expect(answer.model == "jev-1.14.0")
        #expect(answer.inputTokens == 412)
    }

    @Test func aMissingOptionIsTheRest() throws {
        let json = #"{"model":"jev-1.14.0","answers":{"focus":{"type":"choice","choice":"on_task","confidence":0.4,"probabilities":{"on_task":0.7}}},"usage":{"input_tokens":300,"output_tokens":0}}"#
        let answer = try JevJudge.answer(from: Data(json.utf8), status: 200)
        #expect(answer.judgement.onTask == 0.7)
        #expect(abs(answer.judgement.offTask - 0.3) < 1e-9)
    }

    @Test func errorsCarryTheirMessage() throws {
        #expect(throws: JevError.http(401, "Must supply an API key! Check your request and try again.")) {
            try JevJudge.answer(from: try Fixture.data("jev/error-401.json"), status: 401)
        }
        #expect(throws: JevError.http(422, "Field required")) {
            try JevJudge.answer(from: try Fixture.data("jev/error-422.json"), status: 422)
        }
        #expect(throws: JevError.http(400, "max_tokens_exceeded")) {
            try JevJudge.answer(from: Data(#"{"detail":"max_tokens_exceeded"}"#.utf8), status: 400)
        }
        #expect(throws: JevError.http(502, "Bad gateway")) {
            try JevJudge.answer(from: Data("Bad gateway".utf8), status: 502)
        }
    }

    @Test func aReplyWithoutOurAnswerIsAnError() {
        let other = #"{"model":"jev-1.14.0","answers":{"other":{"type":"choice","choice":"a","confidence":1,"probabilities":{"a":1}}}}"#
        #expect(throws: JevError.noAnswer) { try JevJudge.answer(from: Data(other.utf8), status: 200) }
        let noProbabilities = #"{"model":"jev-1.14.0","answers":{"focus":{"type":"noul","noul":0.9}}}"#
        #expect(throws: JevError.noAnswer) { try JevJudge.answer(from: Data(noProbabilities.utf8), status: 200) }
        let error = #expect(throws: JevError.self) { try JevJudge.answer(from: Data("not json".utf8), status: 200) }
        guard case .unreadable = error else {
            Issue.record("expected unreadable, got \(String(describing: error))")
            return
        }
    }

    @Test func retryWaitsHonorTheHeaders() throws {
        func response(_ headers: [String: String]) -> HTTPURLResponse? {
            HTTPURLResponse(url: JevJudge.endpoint, statusCode: 429, httpVersion: nil, headerFields: headers)
        }
        #expect(JevJudge.retryWait(after: response(["retry-after-ms": "250"]), jitter: 0) == 0.25)
        #expect(JevJudge.retryWait(after: response(["Retry-After": "2"]), jitter: 0) == 2)
        #expect(JevJudge.retryWait(after: response(["retry-after": "3", "retry-after-ms": "120"]), jitter: 0) == 0.12)
        #expect(JevJudge.retryWait(after: response([:]), jitter: 0.1) == 0.6)
        #expect(JevJudge.retryWait(after: response(["retry-after": "Wed, 11 Nov 2026 12:00:00 GMT"]), jitter: 0) == 0.5)
        #expect(JevJudge.retryWait(after: response(["retry-after-ms": "-5"]), jitter: 0) == 0.5)
        #expect(JevJudge.retryWait(after: nil, jitter: 0.25) == 0.75)
    }
}

// MARK: - Retries, over a stubbed network

// Answers requests from a script, per API key, so tests running at once don't share replies.
final class StubURLProtocol: URLProtocol {
    struct Reply: Sendable {
        var status: Int
        var headers: [String: String] = [:]
        var body = Data(#"{"model":"jev-1.14.0","answers":{"focus":{"type":"choice","choice":"on_task","confidence":0.8,"probabilities":{"on_task":0.9,"off_task":0.1}}},"usage":{"input_tokens":10,"output_tokens":0}}"#.utf8)
    }

    private struct Script {
        var replies: [Reply]
        var requests = 0
    }

    private static let scripts = Mutex<[String: Script]>([:])

    // A session whose requests with this key get these replies, in order.
    static func session(for apiKey: String, replies: [Reply]) -> URLSession {
        scripts.withLock { $0["Bearer \(apiKey)"] = Script(replies: replies) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    static func requestCount(for apiKey: String) -> Int {
        scripts.withLock { $0["Bearer \(apiKey)"]?.requests ?? 0 }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let key = request.value(forHTTPHeaderField: "Authorization") ?? ""
        let reply = Self.scripts.withLock { scripts -> Reply? in
            guard var script = scripts[key], !script.replies.isEmpty else { return nil }
            script.requests += 1
            let reply = script.replies.removeFirst()
            scripts[key] = script
            return reply
        }
        guard let reply, let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                             headerFields: reply.headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class PauseRecorder: Sendable {
    private let waits = Mutex<[TimeInterval]>([])
    var recorded: [TimeInterval] { waits.withLock { $0 } }
    func record(_ wait: TimeInterval) { waits.withLock { $0.append(wait) } }
}

struct JevRetryTests {
    func judge(_ replies: [StubURLProtocol.Reply]) -> (JevJudge, key: String, pauses: PauseRecorder) {
        let key = "ts-\(UUID().uuidString)"
        let pauses = PauseRecorder()
        let judge = JevJudge(apiKey: key, session: StubURLProtocol.session(for: key, replies: replies),
                             pause: { pauses.record($0) })
        return (judge, key, pauses)
    }

    @Test func aRateLimitIsRetriedOnce() async {
        let (judge, key, pauses) = judge([.init(status: 429, headers: ["retry-after-ms": "120"]), .init(status: 200)])
        let judgement = await judge.judge(lectureQuestion)
        #expect(judgement == FocusJudgement(onTask: 0.9, offTask: 0.1))
        #expect(StubURLProtocol.requestCount(for: key) == 2)
        #expect(pauses.recorded == [0.12])
    }

    @Test func overloadedIsRetriedOnceWithBackoff() async throws {
        let (judge, key, pauses) = judge([.init(status: 529, body: Data(#"{"detail":"overloaded"}"#.utf8)), .init(status: 200)])
        #expect(await judge.judge(lectureQuestion) != nil)
        #expect(StubURLProtocol.requestCount(for: key) == 2)
        let wait = try #require(pauses.recorded.first)
        #expect((0.5...0.75).contains(wait))
    }

    @Test func onlyOnce() async {
        let (judge, key, pauses) = judge([.init(status: 429), .init(status: 429), .init(status: 200)])
        #expect(await judge.judge(lectureQuestion) == nil)
        #expect(StubURLProtocol.requestCount(for: key) == 2)
        #expect(pauses.recorded.count == 1)
    }

    @Test func aBadKeyIsntRetried() async throws {
        let (judge, key, pauses) = judge([.init(status: 401, body: try Fixture.data("jev/error-401.json")), .init(status: 200)])
        #expect(await judge.judge(lectureQuestion) == nil)
        #expect(StubURLProtocol.requestCount(for: key) == 1)
        #expect(pauses.recorded.isEmpty)
    }

    @Test func aLongWaitIsntWorthIt() async {
        let (judge, key, pauses) = judge([.init(status: 429, headers: ["retry-after": "30"]), .init(status: 200)])
        #expect(await judge.judge(lectureQuestion) == nil)
        #expect(StubURLProtocol.requestCount(for: key) == 1)
        #expect(pauses.recorded.isEmpty)
    }

    @Test func noConnectionIsNoJudgement() async {
        let (judge, key, _) = judge([])
        #expect(await judge.judge(lectureQuestion) == nil)
        #expect(StubURLProtocol.requestCount(for: key) == 0)
    }
}
