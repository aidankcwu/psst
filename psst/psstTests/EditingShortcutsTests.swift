//
//  EditingShortcutsTests.swift
//  psstTests
//

import AppKit
import Testing
@testable import psst

@MainActor
struct EditingShortcutsTests {
    private func key(_ characters: String, _ flags: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                         windowNumber: 0, context: nil, characters: characters,
                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0)!
    }

    @Test func commandKeysMapToTheStandardEditingActions() {
        #expect(EditingShortcuts.action(for: key("x", .command)) == #selector(NSText.cut(_:)))
        #expect(EditingShortcuts.action(for: key("c", .command)) == #selector(NSText.copy(_:)))
        #expect(EditingShortcuts.action(for: key("v", .command)) == #selector(NSText.paste(_:)))
        #expect(EditingShortcuts.action(for: key("a", .command)) == #selector(NSText.selectAll(_:)))
        #expect(EditingShortcuts.action(for: key("z", .command)) == Selector(("undo:")))
        #expect(EditingShortcuts.action(for: key("Z", [.command, .shift])) == Selector(("redo:")))
    }

    @Test func otherKeysPassThrough() {
        #expect(EditingShortcuts.action(for: key("v", [])) == nil)                    // plain typing
        #expect(EditingShortcuts.action(for: key("v", [.command, .option])) == nil)   // ⌥⌘V
        #expect(EditingShortcuts.action(for: key("V", [.command, .shift])) == nil)    // ⇧⌘V
        #expect(EditingShortcuts.action(for: key(",", .command)) == nil)              // ⌘, (Settings)
        #expect(EditingShortcuts.action(for: key("v", [.command, .capsLock])) == #selector(NSText.paste(_:)))
    }
}
