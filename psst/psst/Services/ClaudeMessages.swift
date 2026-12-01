//
//  ClaudeMessages.swift
//  psst
//

import Foundation
import os

// One Messages API call with a structured (JSON schema) answer, over plain HTTPS: Swift has no
// official SDK. The planner (ClaudePlanner) and the access judge (ClaudeAccessJudge) both go through
// here, so they send the same headers, fall back the same way, and read answers the same way.
nonisolated enum ClaudeMessages {
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let model = "claude-opus-5-5"

    static func request(system: String, user: String, schema: JSONValue, effort: String, maxTokens: Int,
                        credentials: AnthropicCredentials, timeout: TimeInterval) throws -> URLRequest {
        var request = URLRequest(url: endpoint, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(credentials.apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        // If a safety classifier declines, the API reruns the request on its recommended fallback model.
        request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        if let workspace = credentials.workspaceID {
            request.setValue(workspace, forHTTPHeaderField: "anthropic-workspace-id")
        }

        let body = Body(model: model, maxTokens: maxTokens, fallbacks: "default",
                        outputConfig: .init(effort: effort, format: .init(type: "json_schema", schema: schema)),
                        system: system, messages: [.init(role: "user", content: user)])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]   // the same bytes every time
        request.httpBody = try encoder.encode(body)
        return request
    }

    // Sends it, logging how long Claude took under `log`.
    static func send(_ request: URLRequest, session: URLSession, log: Logger) async throws -> (Data, Int) {
        let started = ContinuousClock.now
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw PlannerError.network(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let elapsed = (ContinuousClock.now - started).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) * 1e-18
        log.info("Claude answered \(status) in \(seconds, format: .fixed(precision: 1)) s")
        return (data, status)
    }

    // The JSON text of the answer, after checking it came back whole.
    static func text(from data: Data, status: Int) throws -> String {
        guard status == 200 else {
            let apiError = try? JSONDecoder().decode(APIError.self, from: data)
            throw PlannerError.http(status, apiError?.error.message ?? String(decoding: data, as: UTF8.self))
        }
        let message: Message
        do {
            message = try JSONDecoder().decode(Message.self, from: data)
        } catch {
            throw PlannerError.unreadable(String(describing: error))
        }

        switch message.stopReason {
        case "refusal": throw PlannerError.refused(category: message.stopDetails?.category)
        case "max_tokens", "model_context_window_exceeded": throw PlannerError.incomplete
        default: break
        }
        if let served = message.model, served != model {
            Log.planner.notice("Served by fallback model \(served, privacy: .public)")
        }

        // Thinking blocks, and a `fallback` marker when another model took over, can come first.
        guard let json = message.content.first(where: { $0.type == "text" })?.text else {
            throw PlannerError.emptyResponse
        }
        return json
    }

    // MARK: - Wire format

    private struct Body: Encodable {
        struct OutputConfig: Encodable {
            struct Format: Encodable {
                var type: String
                var schema: JSONValue
            }
            var effort: String
            var format: Format
        }

        struct Message: Encodable {
            var role: String
            var content: String
        }

        var model: String
        var maxTokens: Int
        var fallbacks: String
        var outputConfig: OutputConfig
        var system: String
        var messages: [Message]

        enum CodingKeys: String, CodingKey {
            case model, maxTokens = "max_tokens", fallbacks, outputConfig = "output_config", system, messages
        }
    }

    private struct Message: Decodable {
        struct Block: Decodable {
            var type: String
            var text: String?
        }

        struct StopDetails: Decodable {
            var category: String?
        }

        var content: [Block]
        var stopReason: String?
        var stopDetails: StopDetails?
        var model: String?

        enum CodingKeys: String, CodingKey {
            case content, stopReason = "stop_reason", stopDetails = "stop_details", model
        }
    }

    // {"type": "error", "error": {"type": "invalid_request_error", "message": "..."}}
    private struct APIError: Decodable {
        struct Detail: Decodable { var message: String }
        var error: Detail
    }
}
