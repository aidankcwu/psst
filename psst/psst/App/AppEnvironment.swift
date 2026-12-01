//
//  AppEnvironment.swift
//  psst
//

import Foundation

// Wires the services together. Under the unit tests the app is only a host: state stays in
// memory, and nothing that watches you, notifies you, asks for a permission or loads the speech
// model is started.
final class AppEnvironment {
    let isTesting: Bool
    let store: AppStore
    let capture: CaptureFlow
    let typesafeKey: StoredSecret   // Jev's key; Settings edits it, the focus pipeline reads it
    private let speech: SpeechService?   // shared by the capture and the block screen's "Say why"
    private(set) var focus: FocusMonitor?
    private(set) var engine: NudgeEngine?
    private(set) var capturePill: CapturePill?   // the capture while the list is closed
    private(set) var floatingButton: FloatingButton?

    // Xcode sets these in the host process before it loads the test bundle.
    static var isRunningTests: Bool {
        let environment = ProcessInfo.processInfo.environment
        return ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"]
            .contains { environment[$0] != nil }
    }

    init(testing: Bool = AppEnvironment.isRunningTests) {
        isTesting = testing
        let persistence: Persistence = testing
            ? InMemoryPersistence()
            : FilePersistence(directory: Self.dataDirectory(),
                              legacySettings: { Migration.LegacySettings(UserDefaults.standard) })
        store = AppStore(persistence: persistence)
        // No voice under the tests: nothing downloads, loads or asks for the microphone, and the
        // record button offers typing instead.
        let speech = testing ? nil : SpeechService(recordingLimit: CaptureFlow.maxRecording)
        self.speech = speech
        capture = CaptureFlow(store: store, planner: ClaudePlanner(), speech: speech, presenter: CaptureWindows())
        typesafeKey = testing ? StoredSecret(account: "typesafe", value: nil) : StoredSecret(account: "typesafe")
    }

    // Where data.json lives. Debug builds honor PSST_DATA_DIR, so a manual run can use throwaway
    // data instead of yours (DESIGN §9).
    static func dataDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        #if DEBUG
        if let path = environment["PSST_DATA_DIR"]?.trimmedNonEmpty {
            return URL(filePath: (path as NSString).expandingTildeInPath, directoryHint: .isDirectory)
        }
        #endif
        return FilePersistence.defaultDirectory
    }

    // Once the app has finished launching, so panels and notifications are ready. The screen is
    // watched from now on (ActivityReader → FocusMonitor → NudgeEngine), and the speech model starts
    // loading in the background; typing works meanwhile.
    func start() {
        guard !isTesting, engine == nil else { return }
        let presence = PresenceMonitor()
        let blockScreen = BlockScreen()
        let focus = FocusMonitor(store: store, reader: ActivityReader(), presence: presence,
                                 judge: Self.jev(store: store, key: typesafeKey), shield: FocusShield(),
                                 blocker: blockScreen, similarity: ClaudeSimilarityJudge())
        blockScreen.flow = BlockFlow(store: store, focus: focus, judge: ClaudeAccessJudge(), speech: speech)
        blockScreen.onClosed = { [weak focus] in focus?.refresh() }
        let engine = NudgeEngine(store: store, focus: focus, presence: presence)
        focus.start()
        engine.start()
        self.focus = focus
        self.engine = engine
        let pill = CapturePill(capture: capture)
        let list = FloatingList(store: store, capture: capture,
                                onOpenChange: { [weak pill] in pill?.list(.floatingButton, isOpen: $0) })
        let button = FloatingButton(store: store, capture: capture, focus: focus, list: list)
        button.start()
        capturePill = pill
        floatingButton = button
        capture.prepareVoice()
    }

    // Jev judges only with a TypeSafe key and "Use Jev" on. Both are looked at each time a screen is
    // judged, so adding or removing the key, or flipping the setting, applies at once.
    static func jev(store: AppStore, key: StoredSecret) -> () -> (any RelevanceJudge)? {
        { [weak store, weak key] in
            guard let store, store.state.settings.useJev, let apiKey = key?.value else { return nil }
            return JevJudge(apiKey: apiKey)
        }
    }
}

extension Migration.LegacySettings {
    // Where v1 kept them (its @AppStorage keys). Only read when migrating a v1 data.json.
    init(_ defaults: UserDefaults) {
        func number(_ key: String) -> Double? { (defaults.object(forKey: key) as? NSNumber)?.doubleValue }
        self.init(graceMinutes: number("graceMinutes"),
                  gapMinutes: number("gapMinutes"),
                  idleMinutes: number("idleMinutes"),
                  driftMinutes: number("driftMinutes"),
                  speaks: defaults.object(forKey: "speaks") as? Bool,
                  offTaskKeywords: defaults.string(forKey: "offTaskKeywords"),
                  fineKeywords: defaults.string(forKey: "fineKeywords"))
    }
}
