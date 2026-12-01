//
//  AppDelegate.swift
//  psst
//

import AppKit

// Owns the app's services for its whole lifetime, and handles launch and quit.
final class AppDelegate: NSObject, NSApplicationDelegate {
    let environment = AppEnvironment()

    func applicationDidFinishLaunching(_ notification: Notification) {
        EditingShortcuts.install()   // ⌘C/⌘V etc.; this app has no Edit menu (see EditingShortcuts)
        environment.start()
    }

    // Saves are debounced, so write whatever is pending before the process goes away.
    func applicationWillTerminate(_ notification: Notification) {
        environment.store.flush()
    }
}
