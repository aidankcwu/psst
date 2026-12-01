//
//  ClaudePlanner.swift
//  psst
//

import Foundation
import os

// Turns what you said into a PlanEdit. Behind a protocol so flows and tests never need the network.
nonisolated protocol PlannerService: Sendable {
    func plan(transcript: String, context: PlannerContext) async throws -> PlanEdit
}

// The plan as it stood when you spoke, and when and where that was.
nonisolated struct PlannerContext: Sendable {
    var state: AppState
    var now: Date
    var calendar: Calendar = .current
}

nonisolated enum PlannerError: LocalizedError, Equatable {
    case noAPIKey
    case network(String)
    case http(Int, String)
    case refused(category: String?)
    case incomplete            // the answer was cut off (max_tokens or the context window)
    case emptyResponse
    case unreadable(String)    // text came back, but not a PlanEdit

    var errorDescription: String? {
        switch self {
        case .noAPIKey: "Add your Anthropic API key in Settings (gear icon)."
        case .network(let message): "Couldn't reach Claude: \(message)"
        case .http(401, _): "Anthropic rejected your API key. Make a new one at console.anthropic.com (API Keys) and paste it in Settings, under AI."
        case .http(let code, let message): "Claude API error \(code): \(message.prefix(400))"
        case .refused(let category): "Claude declined to plan this" + (category.map { " (\($0))." } ?? ".")
        case .incomplete: "Claude's plan was cut off before it finished. Try saying less at once."
        case .emptyResponse: "Claude returned no plan."
        case .unreadable(let detail): "Claude's plan couldn't be read: \(detail.prefix(300))"
        }
    }
}

// An Anthropic API key, and the workspace for keys that aren't scoped to one.
nonisolated struct AnthropicCredentials: Sendable {
    var apiKey: String
    var workspaceID: String?

    // The Keychain first (what you entered in Settings), then the environment.
    static func current() -> AnthropicCredentials? {
        let environment = ProcessInfo.processInfo.environment
        guard let key = (Keychain.read("anthropic") ?? environment["ANTHROPIC_API_KEY"])?.trimmedNonEmpty else {
            return nil
        }
        let workspace = (Keychain.read("anthropic-workspace") ?? environment["ANTHROPIC_WORKSPACE_ID"])?.trimmedNonEmpty
        return AnthropicCredentials(apiKey: key, workspaceID: workspace)
    }
}

// One Messages API call per edit, with structured outputs (ClaudeMessages).
nonisolated struct ClaudePlanner: PlannerService {
    static let endpoint = ClaudeMessages.endpoint
    static let model = ClaudeMessages.model

    var credentials: @Sendable () -> AnthropicCredentials? = { AnthropicCredentials.current() }
    var session: URLSession = .shared
    var timeout: TimeInterval = 120

    @concurrent
    func plan(transcript: String, context: PlannerContext) async throws -> PlanEdit {
        guard let credentials = credentials() else { throw PlannerError.noAPIKey }
        let request = try Self.request(transcript: transcript, context: context, credentials: credentials,
                                       timeout: timeout)
        let (data, status) = try await ClaudeMessages.send(request, session: session, log: Log.planner)
        return try Self.edit(from: data, status: status)
    }

    static func request(transcript: String, context: PlannerContext, credentials: AnthropicCredentials,
                        timeout: TimeInterval = 120) throws -> URLRequest {
        try ClaudeMessages.request(system: PlannerPrompt.system,
                                   user: PlannerPrompt.userMessage(transcript: transcript, context: context),
                                   schema: PlannerPrompt.schema, effort: "medium", maxTokens: 16000,
                                   credentials: credentials, timeout: timeout)
    }

    static func edit(from data: Data, status: Int) throws -> PlanEdit {
        let json = try ClaudeMessages.text(from: data, status: status)
        do {
            return try JSONDecoder().decode(PlanEdit.self, from: Data(json.utf8))
        } catch {
            throw PlannerError.unreadable(String(describing: error))
        }
    }
}
