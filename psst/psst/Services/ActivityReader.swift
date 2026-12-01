//
//  ActivityReader.swift
//  psst
//

import AppKit
import ApplicationServices
import CoreServices
import os

// What's in front of you, for FocusMonitor. Behind a protocol so the focus pipeline can be tested
// with a fake screen.
protocol ActivityReading: AnyObject {
    // Calls `onSwitch` whenever another app comes to the front.
    func start(onSwitch: @escaping () -> Void)
    func read() -> ActivitySnapshot?
}

// Reads the front app, its window title (Accessibility) and, in Arc and Chrome, the tab's title and
// address (Apple Events). Judging what it reads is FocusEvaluator's job.
final class ActivityReader: ActivityReading {
    private var observer: NSObjectProtocol?
    private var permissions: [Browser: AutomationPermission] = [:]   // what each browser last said
    private var asking: Set<Browser> = []
    private var restingUntil: [Browser: Date] = [:]   // a browser that timed out isn't asked for a while

    // How long to leave a browser alone after it didn't answer in time.
    static let restAfterTimeout: TimeInterval = 30

    // Starting also asks for Accessibility (window titles) if it isn't allowed yet.
    func start(onSwitch: @escaping () -> Void) {
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.forgetUnsettledPermissions()
                onSwitch()
            }
        }
        if !Self.hasAccessibility { Self.requestAccessibility() }
    }

    func read() -> ActivitySnapshot? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        var snapshot = ActivitySnapshot(appName: app.localizedName ?? app.bundleIdentifier ?? "",
                                        bundleID: app.bundleIdentifier)
        // psst itself: its name is enough to ignore it. Asking our own process over Accessibility
        // from the main thread could wait on ourselves.
        guard app.bundleIdentifier != Bundle.main.bundleIdentifier else { return snapshot }

        snapshot.title = Self.windowTitle(of: app.processIdentifier)
        if let browser = app.bundleIdentifier.flatMap(Browser.init(rawValue:)), mayScript(browser),
           let tab = activeTab(in: browser) {
            snapshot.url = tab.url
            snapshot.title = tab.title ?? snapshot.title
        }
        return snapshot
    }

    // MARK: - Accessibility (window titles)

    static var hasAccessibility: Bool { AXIsProcessTrusted() }

    // Shows the system prompt that sends you to System Settings → Privacy → Accessibility.
    static func requestAccessibility() {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    // A hung app can't hold psst up for long: Accessibility waits at most half a second for it.
    private static func windowTitle(of pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        var title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success
        else { return nil }
        return title as? String
    }

    // MARK: - Browser tabs (Apple Events)

    // Only once the browser has said yes. The first time, macOS asks you; that question waits for your
    // answer, so it's asked off the main thread and the tab is read from the next look on.
    private func mayScript(_ browser: Browser) -> Bool {
        let permission = permissions[browser] ?? BrowserAutomation.permission(for: browser)
        permissions[browser] = permission
        // If macOS can't say, try anyway: a failed read costs nothing.
        guard permission == .notAsked else { return permission == .allowed || permission == .unknown }
        if asking.insert(browser).inserted {
            Task { [weak self] in
                let answer = await BrowserAutomation.requestPermission(for: browser)
                self?.permissions[browser] = answer
                self?.asking.remove(browser)
                Log.focus.info("Automation for \(browser.name, privacy: .public): \(String(describing: answer), privacy: .public)")
            }
        }
        return false
    }

    // A browser that said no (or hadn't been asked) is checked again when you next switch apps, so
    // turning it on in System Settings works without a relaunch.
    private func forgetUnsettledPermissions() {
        permissions = permissions.filter { $0.value == .allowed }
    }

    // The script runs on the main thread (NSAppleScript wants it), so a browser that's hung waits out
    // the script's 2-second timeout once, then is left alone for a while.
    private func activeTab(in browser: Browser) -> (url: String?, title: String?)? {
        if let until = restingUntil[browser], Date.now < until { return nil }
        var error: NSDictionary?
        let result = browser.tabScript.executeAndReturnError(&error)
        if let error {
            switch error[NSAppleScript.errorNumber] as? Int {
            case Int(errAEEventNotPermitted)?: permissions[browser] = .denied
            case Int(errAETimeout)?: restingUntil[browser] = Date.now.addingTimeInterval(Self.restAfterTimeout)
            default: break
            }
            Log.focus.debug("Couldn't read the tab in \(browser.name, privacy: .public): \(error, privacy: .public)")
            return nil
        }
        guard result.numberOfItems == 2 else { return nil }
        return (result.atIndex(1)?.stringValue, result.atIndex(2)?.stringValue)
    }
}

// The browsers psst can ask for the current tab.
nonisolated enum Browser: String, CaseIterable, Sendable {
    case arc = "company.thebrowser.Browser"
    case chrome = "com.google.Chrome"

    var name: String {
        switch self {
        case .arc: "Arc"
        case .chrome: "Google Chrome"
        }
    }

    var isInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: rawValue) != nil
    }
}

private extension Browser {
    // The timeout matters: without it a hung browser would freeze psst for up to 2 minutes.
    @MainActor var tabScript: NSAppleScript {
        if let script = Self.scripts[self] { return script }
        let script = NSAppleScript(source: """
            tell application "\(name)"
                with timeout of 2 seconds
                    return {URL, title} of active tab of front window
                end timeout
            end tell
            """)!
        Self.scripts[self] = script
        return script
    }

    @MainActor static var scripts: [Browser: NSAppleScript] = [:]
}

// Whether macOS lets psst send a browser Apple Events (System Settings → Privacy & Security → Automation).
nonisolated enum AutomationPermission: Equatable, Sendable {
    case allowed
    case denied
    case notAsked
    case notRunning   // macOS can only say while the browser is open
    case unknown
}

nonisolated enum BrowserAutomation {
    // What macOS says now, without asking you. Cheap enough for Settings to poll.
    static func permission(for browser: Browser) -> AutomationPermission {
        determine(browser, ask: false)
    }

    // Asks you if you haven't been asked. The answer waits on you, so this runs off the main thread.
    @concurrent
    static func requestPermission(for browser: Browser) async -> AutomationPermission {
        determine(browser, ask: true)
    }

    // The tab script sends "get data" events, so that's what permission is asked for.
    private static func determine(_ browser: Browser, ask: Bool) -> AutomationPermission {
        let target = NSAppleEventDescriptor(bundleIdentifier: browser.rawValue)
        guard let address = target.aeDesc else { return .unknown }
        let status = AEDeterminePermissionToAutomateTarget(address, AEEventClass(kCoreEventClass),
                                                           AEEventID(kAEGetData), ask)
        switch Int(status) {
        case Int(noErr): return .allowed
        case Int(errAEEventNotPermitted): return .denied
        case Int(errAEEventWouldRequireUserConsent): return .notAsked
        case Int(procNotFound): return .notRunning
        default: return .unknown
        }
    }
}
