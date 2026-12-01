//
//  FullScreenPanel.swift
//  psst
//

import AppKit
import SwiftUI

// A panel over the whole screen (`NSScreen.main`), on every Space and over full-screen apps, at the
// `modalPanel` level: above every app's windows and psst's corner panels, below the menu bar and the
// floating button, so the list is still a click away. It takes the keyboard without activating psst:
// the app you were in stays the front app, so psst keeps reading it. The shield and the block screen.
final class FullScreenPanel<Content: View> {
    private var panel: NSPanel?
    private var hosting: NSHostingView<Content>?

    var isVisible: Bool { panel?.isVisible == true }

    // Shows it, or updates the one that's up in place.
    func show(_ view: Content) {
        if let hosting, isVisible {
            hosting.rootView = view
            return
        }
        hide()
        guard let screen = NSScreen.main else { return }
        let panel = KeyPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.level = .modalPanel
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []   // the panel is the screen; the view never resizes it
        panel.contentView = hosting
        panel.setFrame(screen.frame, display: true)
        panel.orderFrontRegardless()
        panel.makeKey()
        self.panel = panel
        self.hosting = hosting
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
        hosting = nil
    }
}

// Borderless panels can't take the keyboard by default; these need Return, Esc and typing.
private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}
