//
//  PlannerPromptTests.swift
//  psstTests
//

import Foundation
import Testing
@testable import psst

struct PlannerContextTests {
    func message(_ state: AppState, at time: Date = Scenario.secondAt, transcript: String = "Leave UI/UX for tomorrow") -> String {
        PlannerPrompt.userMessage(transcript: transcript, context: PlannerContext(state: state, now: time, calendar: newYork))
    }

    @Test func rendersEveryTaggedSectionInOrder() throws {
        let text = message(try Scenario.afterFirst())
        let tags = ["<now>", "<session ends=", "<today>", "<scheduled>", "<later>", "<settings>", "<transcript>"]
        let positions = try tags.map { tag in try #require(text.range(of: tag)?.lowerBound, "missing \(tag)") }
        #expect(positions == positions.sorted())
        #expect(text.hasSuffix("<transcript>\nLeave UI/UX for tomorrow\n</transcript>"))
    }

    @Test func nowGivesLocalTimeWeekdayZoneAndTheComingDates() {
        let text = message(AppState())
        #expect(text.contains("Tuesday 2026-11-10 23:59 (America/New_York)"))
        #expect(text.contains("Wed 2026-11-11 (tomorrow)"))
        #expect(text.contains("Tue 2026-11-17"))
        #expect(text.contains("<session>none</session>"))
    }

    @Test func theSessionListsEachTaskWithItsIdStatusEstimateStepsAndFocus() throws {
        var state = try Scenario.afterFirst()
        let comp = state.id("COMP 215")
        state.addActiveTime(minutes(3))
        state.edit(comp, now: Scenario.secondAt) {
            $0.steps[0].isDone = true
            $0.focus = FocusPolicy(mode: .strict, scope: "COMP 215", allow: ["github.com"])
        }
        let text = message(state)

        #expect(text.contains("<session ends=\"2026-11-11 00:56\">"))
        #expect(text.contains("1. \"Start COMP 215 HW5\" (id \(comp.uuidString)) · active · estimate 15 min · worked 3 min"))
        #expect(text.contains("   [x] Clone the repository\n   [ ] Save the assignment description in one place"))
        #expect(text.contains("   focus: strict · scope \"COMP 215\" · allow github.com"))
        #expect(text.contains("5. \"Get started on the accountability bot\" (id \(state.id("accountability").uuidString)) · open"))
    }

    @Test func dayItemsScheduledAndLaterEachHaveTheirSection() throws {
        let (_, state) = try Scenario.afterSecond()
        var withMore = state
        withMore.add(makeTask("Call mom", placement: .scheduled(.at(date("2026-11-11T14:00:00Z")))), now: Scenario.secondAt)
        withMore.add(makeTask("Read SICP", placement: .later), now: Scenario.secondAt)

        // Tonight UI/UX is scheduled for tomorrow; tomorrow it's in Today.
        let tonight = message(withMore)
        #expect(tonight.contains("<today>\nnone\n</today>"))
        #expect(tonight.contains("\"Consolidate UI/UX inspiration\" (id \(state.id("UI/UX").uuidString)) · day Wed 2026-11-11"))
        #expect(tonight.contains("\"Call mom\" (id \(withMore.id("Call mom").uuidString)) · at Wed 2026-11-11 09:00"))
        #expect(tonight.contains("<later>\n- \"Read SICP\" (id \(withMore.id("Read SICP").uuidString))\n</later>"))

        let tomorrow = message(withMore, at: date("2026-11-11T13:00:00Z"))
        #expect(tomorrow.contains("<today>\n- \"Consolidate UI/UX inspiration\""))
        #expect(!tomorrow.contains("· day Wed 2026-11-11"))
    }

    @Test func anOverSessionIsMarked() {
        let state = makeState(session: [makeTask("Leftover", status: .active)], endsAt: now - minutes(5))
        #expect(message(state, at: now).contains(" over=\"true\">"))
    }

    @Test func settingsUseTheSchemaKeys() {
        var state = AppState()
        state.settings.fineKeywords = []
        let text = message(state)
        for key in PlanEdit.SettingChange.Key.allCases {
            #expect(text.contains("\n\(key.rawValue): "), "missing \(key.rawValue)")
        }
        #expect(text.contains("fine_keywords: none"))
        #expect(text.contains("off_task_keywords: instagram, tiktok"))
    }
}

struct PlannerSchemaTests {
    func encodedSchema() throws -> [String: Any] {
        let data = try JSONEncoder().encode(PlannerPrompt.schema)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // Structured outputs: every object closed, with every key required; no limits the API rejects.
    @Test func everyObjectIsClosedAndRequiresAllItsKeys() throws {
        var objects = 0
        func walk(_ value: Any, at path: String) {
            if let object = value as? [String: Any] {
                for unsupported in ["minimum", "maximum", "multipleOf", "minLength", "maxLength", "minItems", "maxItems"] {
                    #expect(object[unsupported] == nil, "\(path) uses \(unsupported)")
                }
                if object["type"] as? String == "object" {
                    objects += 1
                    #expect(object["additionalProperties"] as? Bool == false, "\(path) allows other keys")
                    let properties = (object["properties"] as? [String: Any]) ?? [:]
                    let required = Set((object["required"] as? [String]) ?? [])
                    #expect(Set(properties.keys) == required, "\(path) doesn't require all its keys")
                }
                for (key, child) in object { walk(child, at: "\(path)/\(key)") }
            } else if let array = value as? [Any] {
                for (index, child) in array.enumerated() { walk(child, at: "\(path)/\(index)") }
            }
        }
        walk(try encodedSchema(), at: "#")
        #expect(objects == 6)   // the edit itself, time, when, focus, operation and setting
    }

    @Test func everyRefResolves() throws {
        let schema = try encodedSchema()
        let defs = try #require(schema["$defs"] as? [String: Any])
        func refs(in value: Any) -> [String] {
            if let object = value as? [String: Any] {
                let own = (object["$ref"] as? String).map { [$0] } ?? []
                return own + object.values.flatMap(refs)
            }
            return (value as? [Any])?.flatMap(refs) ?? []
        }
        let all = refs(in: schema)
        #expect(!all.isEmpty)
        for ref in all {
            #expect(ref.hasPrefix("#/$defs/") && defs[String(ref.dropFirst("#/$defs/".count))] != nil, "\(ref)")
        }
    }

    @Test func theSchemaMatchesWhatPlanEditDecodes() throws {
        let schema = try encodedSchema()
        let properties = try #require(schema["properties"] as? [String: Any])
        #expect(Set(properties.keys) == ["operations", "session_order", "session_end", "settings", "note"])

        // A fixture with every key, round-tripped through PlanEdit, has exactly the schema's keys.
        let edit = try Fixture.planEdit("1-brain-dump.json")
        let encoded = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(edit)) as? [String: Any])
        #expect(Set(encoded.keys) == Set(properties.keys))
        let operation = try #require((encoded["operations"] as? [[String: Any]])?.first)
        let defs = try #require(schema["$defs"] as? [String: Any])
        let operationSchema = try #require((defs["operation"] as? [String: Any])?["properties"] as? [String: Any])
        #expect(Set(operation.keys) == Set(operationSchema.keys))
    }

    @Test func theSchemaIsTheSameBytesEveryTime() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(try encoder.encode(PlannerPrompt.schema) == encoder.encode(PlannerPrompt.schema))
    }
}
