//
//  BlockedScreenCloser.swift
//  psst
//

import AppKit
import os

// Gets a blocked site out of the way (DESIGN §7.6): closes the tab in Arc or Chrome, with the same
// Automation permission psst reads tabs with, or hides the app (any other browser, or an app).
@MainActor
enum BlockedScreenCloser {
    static func close(_ content: BlockContent) {
        if content.isWebPage, let bundleID = content.bundleID, let browser = Browser(rawValue: bundleID) {
            var error: NSDictionary?
            NSAppleScript(source: """
                tell application "\(browser.name)"
                    with timeout of 2 seconds
                        close active tab of front window
                    end timeout
                end tell
                """)?.executeAndReturnError(&error)
            guard let error else { return }
            Log.focus.debug("Couldn't close the tab in \(browser.name, privacy: .public): \(error, privacy: .public)")
        }
        guard let bundleID = content.bundleID else { return }
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.hide()
    }
}
