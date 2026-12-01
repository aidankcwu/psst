//
//  Persistence.swift
//  psst
//

import Foundation
import os

// Where AppState lives between launches. The app uses the file; tests and the test host use memory.
protocol Persistence: AnyObject {
    // Never fails: a missing file is a fresh start, an unreadable one is moved aside.
    func load() -> AppState
    func save(_ state: AppState) throws
}

final class InMemoryPersistence: Persistence {
    private(set) var saved: AppState?
    private let initial: AppState

    init(_ initial: AppState = AppState()) {
        self.initial = initial
    }

    func load() -> AppState { saved ?? initial }
    func save(_ state: AppState) { saved = state }
}

// ~/Library/Application Support/psst/data.json — plain JSON you can open and read.
// Older versions are migrated on load; the original is copied aside before it's first overwritten.
final class FilePersistence: Persistence {
    enum Failure: Error {
        case unreadableFileInTheWay   // couldn't move it aside, so saving would overwrite it
    }

    static var defaultDirectory: URL { .applicationSupportDirectory.appending(path: "psst") }

    let directory: URL
    var fileURL: URL { directory.appending(path: "data.json") }
    private let legacySettings: () -> Migration.LegacySettings
    private var backupName: String?   // set while the file on disk is an older version
    private var blocked = false

    init(directory: URL = FilePersistence.defaultDirectory,
         legacySettings: @escaping () -> Migration.LegacySettings = { .init() }) {
        self.directory = directory
        self.legacySettings = legacySettings
    }

    func load() -> AppState {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return AppState() }
        do {
            let data = try Data(contentsOf: fileURL)
            let (state, version) = try Migration.decode(data, legacy: legacySettings)
            if version < AppState.currentSchemaVersion {
                backupName = "data-v\(version)-backup"
                Log.store.notice("Migrated data.json from schema \(version) to \(AppState.currentSchemaVersion)")
            }
            return state
        } catch {
            // Keep the unreadable file instead of overwriting it on the next save.
            Log.store.error("Couldn't read data.json, moving it aside: \(String(describing: error), privacy: .public)")
            let aside = freeURL(named: "data-unreadable-\(Int(Date.now.timeIntervalSince1970))")
            do {
                try FileManager.default.moveItem(at: fileURL, to: aside)
            } catch {
                Log.store.fault("Couldn't move data.json aside; not saving: \(String(describing: error), privacy: .public)")
                blocked = true
            }
            return AppState()
        }
    }

    func save(_ state: AppState) throws {
        guard !blocked else { throw Failure.unreadableFileInTheWay }
        let data = try AppState.jsonEncoder().encode(state)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let backupName {
            // The first save over an older file: keep the original next to it.
            if FileManager.default.fileExists(atPath: fileURL.path) {
                try FileManager.default.copyItem(at: fileURL, to: freeURL(named: backupName))
            }
            self.backupName = nil
        }
        try data.write(to: fileURL, options: .atomic)
    }

    // `name`.json next to data.json, or `name`-2.json, … if that's taken. Nothing is ever overwritten.
    private func freeURL(named name: String) -> URL {
        var url = directory.appending(path: "\(name).json")
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appending(path: "\(name)-\(counter).json")
            counter += 1
        }
        return url
    }
}
