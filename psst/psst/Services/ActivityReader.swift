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

// Reads the front app, its window title (Accessibility) and, in a browser, the page's address: by
// Apple Events in the Chromium browsers that take them (Arc, Chrome, Brave, Edge, Vivaldi), and by
// Accessibility in the rest (Zen, Firefox, Safari, …). Judging what it reads is FocusEvaluator's job.
final class ActivityReader: ActivityReading {
    private var observer: NSObjectProtocol?
    private var addressBars: [pid_t: (window: AXUIElement, field: AXUIElement)] = [:]   // found once per window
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
        } else if BrowserApps.isBrowser(app.bundleIdentifier) {
            snapshot.url = pageAddress(of: app.processIdentifier)
        }
        return snapshot
    }

    // MARK: - Page addresses (Accessibility)

    // Browsers without Apple Events (Zen, Firefox, Safari): the page's own address when it reports
    // one, otherwise the address bar's, unless you're typing in it. Finding them walks the window's
    // controls (about 90 ms), so the address bar is remembered per window and read directly after that.
    private func pageAddress(of pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let window = Self.element(app, kAXFocusedWindowAttribute) else { return nil }
        if let known = addressBars[pid], CFEqual(known.window, window), Self.exists(known.field) {
            return Self.address(in: known.field)
        }
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var index = 0
        var bar: AXUIElement?
        var pageURL: String?
        while index < queue.count, index < 2000 {
            let (element, depth) = queue[index]
            index += 1
            let role = Self.string(element, kAXRoleAttribute)
            if role == "AXWebArea" {   // the page itself: its address if it says, and nothing inside it is chrome
                if pageURL == nil, let url = Self.url(element) { pageURL = url }
                continue
            }
            if bar == nil, role == "AXComboBox" || role == "AXTextField", Self.address(in: element) != nil {
                bar = element
            }
            if depth < 12, let children = Self.elements(element, kAXChildrenAttribute) {
                queue += children.map { ($0, depth + 1) }
            }
        }
        if let bar { addressBars[pid] = (window, bar) }
        return pageURL ?? bar.flatMap { Self.address(in: $0) }
    }

    // What an address bar shows, as an address: nil while you're typing in it, or when it isn't one.
    private static func address(in field: AXUIElement) -> String? {
        if (Self.attribute(field, kAXFocusedAttribute) as? Bool) == true { return nil }
        guard let value = string(field, kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, !value.contains(" "), value.contains(".") else { return nil }
        return value.contains("://") ? value : "https://" + value
    }

    private static func url(_ element: AXUIElement) -> String? {
        switch attribute(element, "AXURL") {
        case let url as URL: url.absoluteString
        case let text as String: text
        default: nil
        }
    }

    private static func exists(_ element: AXUIElement) -> Bool {
        attribute(element, kAXRoleAttribute) != nil
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String? {
        attribute(element, name) as? String
    }

    private static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func elements(_ element: AXUIElement, _ name: String) -> [AXUIElement]? {
        attribute(element, name) as? [AXUIElement]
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

// The browsers psst can ask for the current tab by Apple Events: the Chromium ones that take
// Chrome's script. Every other browser is read by Accessibility (BrowserApps).
nonisolated enum Browser: String, CaseIterable, Sendable {
    case arc = "company.thebrowser.Browser"
    case chrome = "com.google.Chrome"
    case brave = "com.brave.Browser"
    case edge = "com.microsoft.edgemac"
    case vivaldi = "com.vivaldi.Vivaldi"

    var name: String {
        switch self {
        case .arc: "Arc"
        case .chrome: "Google Chrome"
        case .brave: "Brave Browser"
        case .edge: "Microsoft Edge"
        case .vivaldi: "Vivaldi"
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
