//
//  EditingShortcuts.swift
//  psst
//

import AppKit

// ⌘X / ⌘C / ⌘V / ⌘A / ⌘Z / ⌘⇧Z for every text field in the app.
//
// Normally these come from the Edit menu, but a menu-bar-only app has no visible menu bar, and
// SwiftUI rebuilds the main menu without an Edit menu (for example when the Settings window opens),
// so a hand-installed one doesn't survive. Instead, a local key monitor sends the standard editing
// action straight to whatever has focus, and only swallows the key when something handled it.
enum EditingShortcuts {
    // Installs the monitor for the app's lifetime.
    @discardableResult
    static func install() -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let action = action(for: event) else { return event }
            return NSApp.sendAction(action, to: nil, from: nil) ? nil : event
        }
    }

    // The editing action a key press stands for, if any. Matches by character, like menu key
    // equivalents do, so it follows the keyboard layout.
    static func action(for event: NSEvent) -> Selector? {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags == .command || flags == [.command, .shift],
              let key = event.charactersIgnoringModifiers?.lowercased() else { return nil }
        switch (key, flags.contains(.shift)) {
        case ("x", false): return #selector(NSText.cut(_:))
        case ("c", false): return #selector(NSText.copy(_:))
        case ("v", false): return #selector(NSText.paste(_:))
        case ("a", false): return #selector(NSText.selectAll(_:))
        case ("z", false): return Selector(("undo:"))
        case ("z", true): return Selector(("redo:"))
        default: return nil
        }
    }
}
