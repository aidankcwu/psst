//
//  ClaudePlannerTests.swift
//  psstTests
//

import Foundation
import Testing
@testable import psst

struct PlanEditDecodingTests {
    @Test func theBrainDumpFixtureDecodes() throws {
        let edit = try Fixture.planEdit("1-brain-dump.json")
        #expect(edit.operations.map(\.op) == Array(repeating: .add, count: 5))
        #expect(edit.operations.map(\.ref) == ["new-1", "new-2", "new-3", "new-4", "new-5"])
        #expect(edit.operations.map(\.estimateMinutes) == [15, nil, nil, nil, nil])
        #expect(edit.operations[0].steps?.count == 4)
        #expect(edit.operations[1].steps?.count == 2)
        #expect(edit.sessionEnd == .relative(minutes: 60))
        #expect(edit.sessionOrder == nil)
        #expect(edit.note != nil)
    }

    @Test func theFollowUpFixtureDecodes() throws {
        let ui = UUID()
        let edit = try Fixture.planEdit("2-reorder.json", ids: ["uiux": ui, "comp215": UUID(), "startup": UUID(),
                                                                "bot": UUID(), "duolingo": UUID()])
        #expect(edit.operations[0].ref == ui.uuidString)
        #expect(edit.operations[0].placement == .scheduled)
        #expect(edit.operations[0].when == .day("2026-11-11"))
        #expect(edit.operations.map(\.estimateMinutes) == [nil, 30, 20])
        #expect(edit.sessionOrder?.count == 4)
    }

    @Test func theStrictFocusFixtureDecodes() throws {
        let edit = try Fixture.planEdit("3-strict-focus.json")
        #expect(edit.operations.first?.focus == PlanEdit.Focus(mode: .strict, scope: "personal AI"))
        #expect(edit.operations.first?.estimateMinutes == 20)
    }

    // A fallback model, or a hand-written fixture, may leave out keys; null and missing read the same.
    @Test func missingKeysReadAsNullOrEmpty() throws {
        let json = #"{"operations": [{"op": "drop", "ref": "abc"}], "settings": [{"key": "use_jev", "bool": true}]}"#
        let edit = try JSONDecoder().decode(PlanEdit.self, from: Data(json.utf8))
        #expect(edit.operations == [PlanEdit.Operation(op: .drop, ref: "abc")])
        #expect(edit.settings == [PlanEdit.SettingChange(key: .useJev, bool: true)])
        #expect(edit.sessionOrder == nil)
        #expect(edit.note == nil)
    }
}

struct ClaudePlannerRequestTests {
    let context = PlannerContext(state: AppState(), now: Scenario.firstAt, calendar: newYork)

    func body(_ request: URLRequest) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
    }

    @Test func theRequestHasTheContractsHeadersAndBody() throws {
        let request = try ClaudePlanner.request(transcript: "Do Duolingo", context: context,
                                                credentials: AnthropicCredentials(apiKey: "test-key", workspaceID: "ws-1"))
        #expect(request.url == URL(string: "https://api.anthropic.com/v1/messages"))
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "test-key")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01")
        #expect(request.value(forHTTPHeaderField: "anthropic-workspace-id") == "ws-1")

        let body = try body(request)
        #expect(Set(body.keys) == ["model", "max_tokens", "fallbacks", "output_config", "system", "messages"])
        #expect(body["model"] as? String == "claude-opus-5-5")
        #expect(body["max_tokens"] as? Int == 16000)
        #expect(body["fallbacks"] as? String == "default")
        let config = try #require(body["output_config"] as? [String: Any])
        #expect(config["effort"] as? String == "medium")
        let format = try #require(config["format"] as? [String: Any])
        #expect(format["type"] as? String == "json_schema")
        #expect(format["schema"] is [String: Any])
        #expect(body["system"] as? String == PlannerPrompt.system)

        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.count == 1)   // no prefill
        #expect(messages.first?["role"] as? String == "user")
        #expect((messages.first?["content"] as? String)?.hasSuffix("<transcript>\nDo Duolingo\n</transcript>") == true)
    }

    @Test func noWorkspaceMeansNoWorkspaceHeader() throws {
        let request = try ClaudePlanner.request(transcript: "x", context: context,
                                                credentials: AnthropicCredentials(apiKey: "k"))
        #expect(request.value(forHTTPHeaderField: "anthropic-workspace-id") == nil)
    }

    @Test func noKeyFailsBeforeAnyRequest() async {
        let planner = ClaudePlanner(credentials: { nil })
        await #expect(throws: PlannerError.noAPIKey) {
            _ = try await planner.plan(transcript: "x", context: context)
        }
    }
}

struct ClaudePlannerResponseTests {
    func response(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    func text(_ edit: String, stop: String = "end_turn", before: [[String: Any]] = []) throws -> Data {
        try response(["type": "message", "model": "claude-opus-5-5", "stop_reason": stop,
                      "content": before + [["type": "text", "text": edit]]])
    }

    let minimal = #"{"operations": [], "session_order": null, "session_end": null, "settings": [], "note": "Looks fine."}"#

    @Test func readsTheFirstTextBlock() throws {
        let edit = try ClaudePlanner.edit(from: try text(minimal), status: 200)
        #expect(edit.note == "Looks fine.")
    }

    @Test func skipsThinkingAndFallbackBlocksBeforeTheText() throws {
        let data = try text(minimal, before: [
            ["type": "thinking", "thinking": "", "signature": "abc"],
            ["type": "fallback", "from": ["model": "claude-opus-5-5"], "to": ["model": "claude-opus-4-8"]],
        ])
        #expect(try ClaudePlanner.edit(from: data, status: 200).note == "Looks fine.")
    }

    @Test func aRefusalIsAClearError() throws {
        let data = try response(["content": [], "stop_reason": "refusal",
                                 "stop_details": ["type": "refusal", "category": "cyber"]])
        #expect(throws: PlannerError.refused(category: "cyber")) { try ClaudePlanner.edit(from: data, status: 200) }
    }

    @Test func runningOutOfTokensIsIncomplete() throws {
        let data = try text(#"{"operations": [{"op": "add""#, stop: "max_tokens")
        #expect(throws: PlannerError.incomplete) { try ClaudePlanner.edit(from: data, status: 200) }
    }

    @Test func apiErrorsCarryTheirMessage() throws {
        let data = try response(["type": "error", "error": ["type": "invalid_request_error", "message": "bad schema"]])
        #expect(throws: PlannerError.http(400, "bad schema")) { try ClaudePlanner.edit(from: data, status: 400) }
    }

    @Test func noTextOrUnreadableTextAreErrors() throws {
        let empty = try response(["content": [["type": "thinking", "thinking": ""]], "stop_reason": "end_turn"])
        #expect(throws: PlannerError.emptyResponse) { try ClaudePlanner.edit(from: empty, status: 200) }

        let error = #expect(throws: PlannerError.self) {
            try ClaudePlanner.edit(from: try text("not json"), status: 200)
        }
        guard case .unreadable = error else {
            Issue.record("expected unreadable, got \(String(describing: error))")
            return
        }
    }
}
