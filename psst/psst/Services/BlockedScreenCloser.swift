//
//  BlockedScreenCloser.swift
//  psst
//

import AppKit
import os

// Gets a blocked page out of the way (DESIGN §7.6). In a browser it closes the tab: by Apple Events
// in the Chromium browsers that take them (the permission psst reads their tabs with), and by sending
// the browser ⌘W everywhere else (Zen, Firefox, Safari: the Accessibility permission psst already has).
// Anything that isn't a browser is hidden.
@MainActor
enum BlockedScreenCloser {
    static func close(_ content: BlockContent) {
        guard let bundleID = content.bundleID,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return }
        guard content.isWebPage else {
            app.hide()
            return
        }
        if let browser = Browser(rawValue: bundleID), closeTab(in: browser) { return }
        pressCommandW(in: app.processIdentifier)
    }

    private static func closeTab(in browser: Browser) -> Bool {
        var error: NSDictionary?
        NSAppleScript(source: """
            tell application "\(browser.name)"
                with timeout of 2 seconds
                    close active tab of front window
                end timeout
            end tell
            """)?.executeAndReturnError(&error)
        if let error {
            Log.focus.debug("Couldn't close the tab in \(browser.name, privacy: .public): \(error, privacy: .public)")
            return false
        }
        return true
    }

    // ⌘W, straight to the browser: it's still the app in front (the block screen never takes that).
    private static func pressCommandW(in pid: pid_t) {
        let w: CGKeyCode = 13   // kVK_ANSI_W
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: w, keyDown: keyDown)
            event?.flags = .maskCommand
            event?.postToPid(pid)
        }
    }
}
