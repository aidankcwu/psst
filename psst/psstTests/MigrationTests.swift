//
//  MigrationTests.swift
//  psstTests
//

import Foundation
import Testing
@testable import psst

struct MigrationTests {
    let currentSession = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!

    func migrated(legacy: Migration.LegacySettings = .init()) throws -> AppState {
        let (state, version) = try Migration.decode(try Fixture.data("data-v1.json"), legacy: { legacy })
        #expect(version == 1)
        return state
    }

    @Test func keepsEveryTaskAndTheInvariants() throws {
        let state = try migrated()
        #expect(state.schemaVersion == 2)
        #expect(state.commitments.count == 13)
        #expect(state.invariantViolations.isEmpty)
    }

    @Test func currentSessionKeepsItsOrderWithoutFinishedTasks() throws {
        let state = try migrated()
        let session = try #require(state.session)
        #expect(session.id == currentSession)
        #expect(session.taskIDs == [.fixture("4"), .fixture("2"), .fixture("3")])
        #expect(session.endsAt == date("2026-10-20T20:00:00Z"))
        #expect(session.endedAt == nil)

        #expect(state.currentTask?.id == .fixture("2"))
        #expect(state.upNext.map(\.id) == [.fixture("4"), .fixture("3")])
    }

    @Test func carriesTaskFields() throws {
        let state = try migrated()
        let active = try #require(state.commitments[.fixture("2")])
        #expect(active.status == .active)
        #expect(active.placement == .session)
        #expect(active.details == "Has a description.")
        #expect(active.estimate == 1800)
        #expect(active.activeTime == 600.5)
        #expect(active.startedAt == date("2026-10-20T18:25:00Z"))
        #expect(active.updatedAt == date("2026-10-20T18:25:00Z"))   // from lastTouchedAt
        #expect(active.steps.isEmpty)
        #expect(active.focus == nil)
    }

    @Test func oldSessionLeftoversGoToLater() throws {
        let state = try migrated()
        let wasActive = try #require(state.commitments[.fixture("5")])
        #expect(wasActive.status == .open)
        #expect(wasActive.placement == .later)
        #expect(wasActive.startedAt == date("2026-10-19T09:00:00Z"))   // history kept

        let open = try #require(state.commitments[.fixture("6")])
        #expect(open.status == .open)
        #expect(open.placement == .later)

        let done = try #require(state.commitments[.fixture("7")])
        #expect(done.status == .done)
        #expect(done.completedAt == date("2026-10-19T09:30:00Z"))
    }

    @Test func triggersBecomeSchedules() throws {
        let state = try migrated()
        #expect(state.commitments[.fixture("8")]?.placement == .scheduled(.at(date("2026-10-21T09:00:00Z"))))
        #expect(state.commitments[.fixture("8")]?.followUp == FollowUp.none)
        #expect(state.commitments[.fixture("9")]?.placement
                == .scheduled(.whenBack(from: date("2026-10-21T01:00:00Z"), until: date("2026-10-21T05:00:00Z"))))
        #expect(state.commitments[.fixture("B")]?.placement == .later)   // afterDone has no v2 equivalent
        #expect(state.scheduled.map(\.id) == [.fixture("9"), .fixture("8")])
    }

    @Test func laterStatusBecomesLaterPlacement() throws {
        let state = try migrated()
        let someday = try #require(state.commitments[.fixture("A")])
        #expect(someday.status == .open)
        #expect(someday.placement == .later)

        let deadlineOnly = try #require(state.commitments[.fixture("D")])
        #expect(deadlineOnly.placement == .later)
        #expect(deadlineOnly.deadline == date("2026-10-23T23:59:00Z"))

        #expect(state.commitments[.fixture("C")]?.status == .dropped)
        #expect(state.later.map(\.id) == [.fixture("5"), .fixture("6"), .fixture("A"), .fixture("B"), .fixture("D")])
    }

    @Test func carriesFiredNudges() throws {
        let state = try migrated()
        #expect(state.firedNudges == ["checkIn:11111111-0000-0000-0000-000000000001",
                                      "overdue:11111111-0000-0000-0000-000000000001"])
    }

    @Test func settingsComeFromLegacyDefaults() throws {
        let legacy = Migration.LegacySettings(graceMinutes: 10, gapMinutes: 3, idleMinutes: 0, driftMinutes: 90,
                                              speaks: true, offTaskKeywords: "YouTube, reddit ,, x.com",
                                              fineKeywords: "Xcode")
        let settings = try migrated(legacy: legacy).settings
        #expect(settings.graceMinutes == 10)
        #expect(settings.gapMinutes == 3)
        #expect(settings.idleMinutes == 1)     // clamped to the Settings range
        #expect(settings.driftMinutes == 60)
        #expect(settings.speakReminders)
        #expect(settings.offTaskKeywords == ["youtube", "reddit", "x.com"])
        #expect(settings.fineKeywords == ["xcode"])
        #expect(settings.strictGraceSeconds == 20)
        #expect(settings.useJev)
    }

    @Test func unsetLegacySettingsKeepDefaults() throws {
        #expect(try migrated().settings == .defaults)
        #expect(UserSettings.defaults.offTaskKeywords
                == ["instagram", "tiktok", "reddit", "x.com", "twitter", "facebook", "netflix", "youtube.com"])
    }

    @Test func onlyOneTaskStaysActive() {
        let session = UUID()
        let file = Migration.V1.File(commitments: [
            v1Task("1", status: .active, session: session),
            v1Task("2", status: .active, session: session),
        ], session: v1Session(session, order: ["2", "1"]), firedNudges: nil)
        let state = Migration.migrate(file, legacy: .init())
        #expect(state.currentTask?.id == .fixture("2"))
        #expect(state.commitments[.fixture("1")]?.status == .open)
        #expect(state.invariantViolations.isEmpty)
    }

    // v1 never auto-started on launch, so neither does the migration.
    @Test func doesNotStartATaskOnItsOwn() {
        let session = UUID()
        let file = Migration.V1.File(commitments: [v1Task("1", status: .open, session: session)],
                                     session: v1Session(session, order: ["1"]), firedNudges: nil)
        let state = Migration.migrate(file, legacy: .init())
        #expect(state.currentTask == nil)
        #expect(state.upNext.map(\.id) == [.fixture("1")])
    }

    // v1 began a fresh session once everything in the current one was finished.
    @Test func finishedSessionEnds() {
        let session = UUID()
        var done = v1Task("1", status: .done, session: session)
        done.completedAt = date("2026-10-20T19:00:00Z")
        let file = Migration.V1.File(commitments: [done], session: v1Session(session, order: ["1"]), firedNudges: nil)
        let state = Migration.migrate(file, legacy: .init())
        #expect(state.session?.taskIDs == [])
        #expect(state.session?.endedAt == date("2026-10-20T19:00:00Z"))
        #expect(state.session?.isOver(now: now) == true)
    }

    @Test func tasksPointingAtTheSessionButNotListedGoLast() {
        let session = UUID()
        let file = Migration.V1.File(commitments: [
            v1Task("1", status: .open, session: session),
            v1Task("2", status: .active, session: session),
        ], session: v1Session(session, order: ["2"]), firedNudges: nil)
        let state = Migration.migrate(file, legacy: .init())
        #expect(state.session?.taskIDs == [.fixture("2"), .fixture("1")])
        #expect(state.invariantViolations.isEmpty)
    }

    @Test func noSessionMeansNothingActive() {
        let file = Migration.V1.File(commitments: [v1Task("1", status: .active, session: nil)],
                                     session: nil, firedNudges: nil)
        let state = Migration.migrate(file, legacy: .init())
        #expect(state.session == nil)
        #expect(state.commitments[.fixture("1")]?.status == .open)
        #expect(state.commitments[.fixture("1")]?.placement == .later)
        #expect(state.invariantViolations.isEmpty)
    }

    // MARK: - Versions

    @Test func currentVersionDecodesAsIs() throws {
        let original = makeState(session: [makeTask("A", status: .active, estimate: minutes(10))])
        let data = try AppState.jsonEncoder().encode(original)
        let (state, version) = try Migration.decode(data, legacy: { Issue.record("v2 needs no legacy settings"); return .init() })
        #expect(version == 2)
        #expect(state == original)
    }

    @Test func newerVersionIsRefused() {
        let data = Data(#"{"schemaVersion": 3, "commitments": []}"#.utf8)
        #expect(throws: Migration.Failure.unknownSchemaVersion(3)) {
            try Migration.decode(data, legacy: { .init() })
        }
    }

    @Test func garbageIsRefused() {
        #expect(throws: (any Error).self) { try Migration.decode(Data("not json".utf8), legacy: { .init() }) }
        #expect(throws: (any Error).self) { try Migration.decode(Data("[]".utf8), legacy: { .init() }) }
    }

    // MARK: - The owner's real v1 file (never copied into the repo)

    static let realFile = URL(filePath: "/private/tmp/claude-501/-Users-aidanwu-accountability-ai-/33480e52-f01c-4a39-884f-c9d2d261e816/scratchpad/backup-pre-v2/data-v1.json")

    @Test(.enabled(if: FileManager.default.fileExists(atPath: MigrationTests.realFile.path), "real v1 backup not present"))
    func realV1FileMigratesCleanly() throws {
        let data = try Data(contentsOf: Self.realFile)
        let (state, version) = try Migration.decode(data, legacy: { .init() })
        #expect(version == 1)
        #expect(state.invariantViolations.isEmpty)

        let raw = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let v1Tasks = try #require(raw["commitments"] as? [[String: Any]])
        #expect(state.commitments.count == v1Tasks.count)
        #expect(state.commitments.values.filter { $0.status == .active }.count <= 1)
        #expect(state.firedNudges.count == (raw["firedNudges"] as? [String])?.count ?? 0)

        // Every unfinished v1 task is still somewhere you can find it.
        let unfinishedV1 = v1Tasks.filter { ["open", "active", "later"].contains($0["status"] as? String) }
        #expect(state.unfinished.count == unfinishedV1.count)

        // And it round-trips through the v2 format.
        let reencoded = try AppState.jsonEncoder().encode(state)
        #expect(try Migration.decode(reencoded, legacy: { .init() }).state == state)
    }

    // MARK: - Helpers

    private func v1Task(_ suffix: String, status: Migration.V1.Status, session: UUID?) -> Migration.V1.Commitment {
        Migration.V1.Commitment(id: .fixture(suffix), title: "Task \(suffix)", status: status,
                                followUp: .untilDone, sessionID: session, activeTime: 0,
                                createdAt: now, lastTouchedAt: now)
    }

    private func v1Session(_ id: UUID, order: [String]) -> Migration.V1.Session {
        Migration.V1.Session(id: id, taskIDs: order.map { .fixture($0) }, startedAt: now)
    }
}
