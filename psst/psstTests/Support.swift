//
//  Support.swift
//  psstTests
//

import Foundation
@testable import psst

// Every test runs on a fixed clock: Wednesday 11 November 2026, 12:00 UTC.
let now = date("2026-11-11T12:00:00Z")

func date(_ iso: String) -> Date {
    try! Date(iso, strategy: .iso8601)
}

func minutes(_ count: Double) -> TimeInterval { count * 60 }

let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()

// Where the acceptance scenario happens, with a fixed locale so formatted times don't depend on the Mac.
let newYork: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/New_York")!
    calendar.locale = Locale(identifier: "en_US_POSIX")
    return calendar
}()

func makeTask(_ title: String, status: Commitment.Status = .open, placement: Placement = .session,
              estimate: TimeInterval? = nil, activeTime: TimeInterval = 0, deadline: Date? = nil,
              followUp: FollowUp = .untilDone, createdAt: Date = now) -> Commitment {
    Commitment(id: UUID(), title: title, status: status, placement: placement, estimate: estimate,
               deadline: deadline, followUp: followUp, activeTime: activeTime,
               startedAt: status == .active ? createdAt : nil, createdAt: createdAt, updatedAt: createdAt)
}

// A state whose session holds `session` in that order, plus `others` placed wherever they say.
func makeState(session: [Commitment] = [], others: [Commitment] = [], endsAt: Date? = nil,
               settings: UserSettings = .defaults) -> AppState {
    var state = AppState(settings: settings)
    let sessionTasks = session.map { task -> Commitment in
        var task = task
        task.placement = .session
        return task
    }
    for task in sessionTasks + others { state.commitments[task.id] = task }
    if !session.isEmpty || endsAt != nil {
        state.session = Session(id: UUID(), startedAt: now.addingTimeInterval(-3600), endsAt: endsAt,
                                taskIDs: sessionTasks.filter { !$0.isFinished }.map(\.id))
    }
    return state
}

enum Fixture {
    // Read straight from the source tree, so it works whatever the bundle's resource layout.
    static func url(_ name: String) -> URL {
        URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/\(name)")
    }

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: url(name))
    }

    // A planner response. Ids Claude would copy from the context are written {{name}} and filled in here.
    static func planEdit(_ name: String, ids: [String: UUID] = [:]) throws -> PlanEdit {
        var json = String(decoding: try data("planner/\(name)"), as: UTF8.self)
        for (key, id) in ids { json = json.replacingOccurrences(of: "{{\(key)}}", with: id.uuidString) }
        return try JSONDecoder().decode(PlanEdit.self, from: Data(json.utf8))
    }
}

extension AppState {
    // The one task whose title contains this, for tests that only know what a task is called.
    func task(_ title: String) -> Commitment? {
        let matches = commitments.values.filter { $0.title.localizedCaseInsensitiveContains(title) }
        return matches.count == 1 ? matches[0] : nil
    }

    func id(_ title: String) -> UUID {
        task(title)!.id
    }
}

extension PlanEdit.Operation {
    static func update(_ id: UUID, title: String? = nil, steps: [String]? = nil,
                       placement: Placement? = nil, when: PlanEdit.When? = nil, estimate: Int? = nil,
                       clear: [Field] = []) -> PlanEdit.Operation {
        PlanEdit.Operation(op: .update, ref: id.uuidString, title: title, steps: steps, placement: placement,
                           when: when, estimateMinutes: estimate, clear: clear)
    }

    static func add(_ ref: String, _ title: String, placement: Placement? = nil, when: PlanEdit.When? = nil,
                    estimate: Int? = nil) -> PlanEdit.Operation {
        PlanEdit.Operation(op: .add, ref: ref, title: title, placement: placement, when: when, estimateMinutes: estimate)
    }
}

extension PlanEdit.When {
    static func day(_ date: String) -> PlanEdit.When {
        PlanEdit.When(kind: .day, time: .local(date: date))
    }
}

extension UUID {
    // Ids from the v1 fixture, by their last hex digits.
    static func fixture(_ suffix: String) -> UUID {
        UUID(uuidString: "11111111-0000-0000-0000-" + String(repeating: "0", count: 12 - suffix.count) + suffix)!
    }
}
