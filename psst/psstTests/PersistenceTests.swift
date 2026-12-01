//
//  PersistenceTests.swift
//  psstTests
//

import Foundation
import Testing
@testable import psst

// FilePersistence against a throwaway directory. Never the real data.json.
@MainActor
struct PersistenceTests {
    let directory = FileManager.default.temporaryDirectory.appending(path: "psst-tests-\(UUID().uuidString)")

    func files() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    }

    func write(_ data: Data) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appending(path: "data.json"))
    }

    @Test func missingFileIsAFreshStart() {
        let persistence = FilePersistence(directory: directory)
        #expect(persistence.load() == AppState())
    }

    @Test func v1FileIsBackedUpBeforeTheFirstSave() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = try Fixture.data("data-v1.json")
        try write(original)

        let persistence = FilePersistence(directory: directory, legacySettings: { .init(graceMinutes: 8) })
        let state = persistence.load()
        #expect(state.settings.graceMinutes == 8)
        #expect(try files() == ["data.json"])   // nothing written just by reading

        try persistence.save(state)
        #expect(try files() == ["data-v1-backup.json", "data.json"])
        #expect(try Data(contentsOf: directory.appending(path: "data-v1-backup.json")) == original)

        // The new file is v2 and loads as is, with no second backup.
        let reloaded = FilePersistence(directory: directory, legacySettings: {
            Issue.record("a v2 file needs no legacy settings")
            return .init()
        })
        #expect(reloaded.load() == state)
        try reloaded.save(state)
        #expect(try files() == ["data-v1-backup.json", "data.json"])
    }

    @Test func unreadableFileIsMovedAsideNeverOverwritten() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let garbage = Data("{ not json".utf8)
        try write(garbage)

        let persistence = FilePersistence(directory: directory)
        #expect(persistence.load() == AppState())
        let aside = try #require(try files().first { $0.hasPrefix("data-unreadable-") })
        #expect(try Data(contentsOf: directory.appending(path: aside)) == garbage)

        try persistence.save(makeState(session: [makeTask("New", status: .active)]))
        #expect(try files().count == 2)
        #expect(try Data(contentsOf: directory.appending(path: aside)) == garbage)
    }

    @Test func newerSchemaIsMovedAside() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try write(Data(#"{"schemaVersion": 99, "commitments": []}"#.utf8))
        #expect(FilePersistence(directory: directory).load() == AppState())
        #expect(try files().contains { $0.hasPrefix("data-unreadable-") })
    }

    @Test func savedFileRoundTrips() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let state = makeState(session: [makeTask("A", status: .active, estimate: minutes(5))],
                              others: [makeTask("B", placement: .scheduled(.at(now)))])
        try FilePersistence(directory: directory).save(state)
        #expect(FilePersistence(directory: directory).load() == state)
    }
}

@MainActor
struct DataDirectoryTests {
    // Debug builds (the tests are one) keep data.json wherever PSST_DATA_DIR says.
    @Test func aDebugBuildHonorsPSSTDataDir() {
        #expect(AppEnvironment.dataDirectory(environment: [:]) == FilePersistence.defaultDirectory)
        #expect(AppEnvironment.dataDirectory(environment: ["PSST_DATA_DIR": "  "]) == FilePersistence.defaultDirectory)
        #expect(AppEnvironment.dataDirectory(environment: ["PSST_DATA_DIR": "/tmp/psst-dev"]).path(percentEncoded: false)
                == "/tmp/psst-dev/")
    }
}
