//
//  Migration.swift
//  psst
//

import Foundation

// Reads data.json from any schema version into today's AppState. Pure: the caller
// supplies the file's bytes and the v1 settings that lived in UserDefaults.
nonisolated enum Migration {
    // v1 kept nudge and focus settings in UserDefaults. nil = never set, keep the default.
    struct LegacySettings: Equatable, Sendable {
        var graceMinutes: Double?
        var gapMinutes: Double?
        var idleMinutes: Double?
        var driftMinutes: Double?
        var speaks: Bool?
        var offTaskKeywords: String?   // comma-separated
        var fineKeywords: String?
    }

    enum Failure: Error, Equatable {
        case unknownSchemaVersion(Int)   // written by a newer psst
    }

    // `version` is what the bytes were written as. Older than current? Keep a copy before overwriting them.
    static func decode(_ data: Data, legacy: () -> LegacySettings) throws -> (state: AppState, version: Int) {
        let decoder = AppState.jsonDecoder()
        let version = try decoder.decode(VersionProbe.self, from: data).schemaVersion ?? 1
        switch version {
        case 1:
            return (migrate(try decoder.decode(V1.File.self, from: data), legacy: legacy()), version)
        case AppState.currentSchemaVersion:
            return (try decoder.decode(AppState.self, from: data), version)
        default:
            throw Failure.unknownSchemaVersion(version)
        }
    }

    // v1 files have no schemaVersion key.
    private struct VersionProbe: Decodable {
        var schemaVersion: Int?
    }
}

// MARK: - v1 → v2

nonisolated extension Migration {
    // v1 tracked session membership twice (Session.taskIDs and Commitment.sessionID) and let them
    // drift: finished tasks stayed in the order, and a task left active in an old session stayed
    // active. v2 keeps one current session; everything else unfinished lands in Later.
    static func migrate(_ file: V1.File, legacy: LegacySettings) -> AppState {
        let current = file.session
        let v1Order = current.map { unique($0.taskIDs) } ?? []

        // The current session's unfinished tasks: its order first, then any that only point at it.
        let unfinished = file.commitments.filter { [.open, .active].contains($0.status) }
        let members = unfinished.filter { task in
            current.map { v1Order.contains(task.id) || task.sessionID == $0.id } ?? false
        }
        let listed = v1Order.compactMap { id in members.first { $0.id == id } }
        let stragglers = members.filter { !v1Order.contains($0.id) }.sorted { $0.createdAt < $1.createdAt }
        let taskIDs = (listed + stragglers).map(\.id)

        var commitments: [UUID: Commitment] = [:]
        for task in file.commitments {
            commitments[task.id] = commitment(from: task, inCurrentSession: taskIDs.contains(task.id))
        }

        // At most one active task: the first in session order keeps it. v1 only auto-started on a
        // change, never on launch, so a session with nothing active stays that way.
        var hasActive = false
        for id in taskIDs where commitments[id]?.status == .active {
            if hasActive { commitments[id]?.status = .open }
            hasActive = true
        }

        let session = current.map { old in
            var session = Session(id: old.id, startedAt: old.startedAt, endsAt: old.endsAt,
                                  taskIDs: taskIDs, endedAt: old.endedAt)
            // v1 started a fresh session once everything in this one was finished. Ending it keeps that.
            if taskIDs.isEmpty, !v1Order.isEmpty, session.endedAt == nil {
                session.endedAt = v1Order.compactMap { commitments[$0]?.completedAt }.max() ?? old.startedAt
            }
            return session
        }

        return AppState(commitments: commitments, session: session,
                        firedNudges: file.firedNudges ?? [], settings: UserSettings(legacy: legacy))
    }

    private static func commitment(from old: V1.Commitment, inCurrentSession: Bool) -> Commitment {
        let finished = [.done, .dropped, .archived].contains(old.status)
        let placement: Placement
        if old.status == .later {
            placement = .later
        } else if inCurrentSession {
            placement = .session
        } else if old.sessionID != nil {
            // Unfinished: left behind in an old session. Finished: done in a session (history only).
            placement = finished ? .session : .later
        } else {
            switch old.trigger {
            case .at(let date): placement = .scheduled(.at(date))
            case .nextActive(let start, let end): placement = .scheduled(.whenBack(from: start, until: end))
            case .afterDone, nil: placement = .later
            }
        }

        let status: Commitment.Status
        switch old.status {
        case .open, .later: status = .open
        case .active: status = placement == .session ? .active : .open   // only session tasks can be active
        case .done: status = .done
        case .dropped: status = .dropped
        case .archived: status = .archived
        }

        return Commitment(id: old.id, title: old.title, details: old.details, status: status,
                          placement: placement, estimate: old.estimate, deadline: old.deadline,
                          followUp: old.followUp, activeTime: old.activeTime ?? 0,
                          startedAt: old.startedAt, completedAt: old.completedAt,
                          createdAt: old.createdAt, updatedAt: old.lastTouchedAt)
    }

    private static func unique(_ ids: [UUID]) -> [UUID] {
        var seen = Set<UUID>()
        return ids.filter { seen.insert($0).inserted }
    }
}

nonisolated extension UserSettings {
    init(legacy: Migration.LegacySettings) {
        func minutes(_ value: Double?, or fallback: Int) -> Int {
            guard let value, value.isFinite else { return fallback }
            return UserSettings.clampedMinutes(value)
        }
        let defaults = UserSettings.defaults
        self = defaults
        speakReminders = legacy.speaks ?? defaults.speakReminders
        graceMinutes = minutes(legacy.graceMinutes, or: defaults.graceMinutes)
        gapMinutes = minutes(legacy.gapMinutes, or: defaults.gapMinutes)
        idleMinutes = minutes(legacy.idleMinutes, or: defaults.idleMinutes)
        driftMinutes = minutes(legacy.driftMinutes, or: defaults.driftMinutes)
        offTaskKeywords = legacy.offTaskKeywords.map(UserSettings.keywords(from:)) ?? defaults.offTaskKeywords
        fineKeywords = legacy.fineKeywords.map(UserSettings.keywords(from:)) ?? defaults.fineKeywords
    }
}

// MARK: - The v1 file, exactly as v1 wrote it

nonisolated extension Migration {
    enum V1 {
        struct File: Decodable {
            var commitments: [Commitment]
            var session: Session?
            var firedNudges: Set<String>?
        }

        struct Commitment: Decodable {
            var id: UUID
            var title: String
            var details: String?
            var status: Status
            var estimate: TimeInterval?
            var deadline: Date?
            var trigger: Trigger?
            var followUp: FollowUp
            var sessionID: UUID?
            var activeTime: TimeInterval?
            var startedAt: Date?
            var completedAt: Date?
            var createdAt: Date
            var lastTouchedAt: Date
        }

        enum Status: String, Decodable {
            case open, active, done, dropped, later, archived
        }

        // Synthesized coding, as v1 had: {"at": {"_0": date}}, {"nextActive": {"start": …, "end": …}}.
        enum Trigger: Decodable {
            case at(Date)
            case nextActive(start: Date, end: Date)
            case afterDone([UUID])
        }

        struct Session: Decodable {
            var id: UUID
            var endsAt: Date?
            var taskIDs: [UUID]
            var startedAt: Date
            var endedAt: Date?
        }
    }
}
