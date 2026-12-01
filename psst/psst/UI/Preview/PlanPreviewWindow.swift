//
//  PlanPreviewWindow.swift
//  psst
//

import AppKit
import SwiftUI

// A borderless window covering the whole screen, above other apps, that can take the keyboard
// so every field in the preview is editable and Return / Esc work.
final class PlanPreviewWindow {
    private var window: NSWindow?

    func show(_ preview: PlanPreviewModel, onConfirm: @escaping () -> Void, onCancel: @escaping () -> Void) {
        close()
        guard let screen = NSScreen.main else { return }
        let window = KeyableWindow(contentRect: screen.frame, styleMask: .borderless,
                                   backing: .buffered, defer: false)
        window.level = .floating
        window.isOpaque = false
        window.backgroundColor = .clear
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false

        let hosting = NSHostingView(rootView: PlanPreviewView(preview: preview, onConfirm: onConfirm, onCancel: onCancel))
        hosting.sizingOptions = []   // the window is the screen; the view never resizes it
        window.contentView = hosting
        window.setFrame(screen.frame, display: true)

        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }

    func close() {
        window?.orderOut(nil)
        window = nil
    }
}

// Borderless windows can't take keyboard focus by default; the preview needs it for editing.
private final class KeyableWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// CaptureFlow's windows: the full-screen preview and the undo toast.
final class CaptureWindows: CapturePresenting {
    private let preview = PlanPreviewWindow()
    private let toast = UndoToast()

    func showPreview(for flow: CaptureFlow) {
        guard case .previewing(let model) = flow.phase else { return }
        preview.show(model,
                     onConfirm: { [weak flow] in flow?.confirmPreview() },
                     onCancel: { [weak flow] in flow?.cancelPreview() })
    }

    func hidePreview() {
        preview.close()
    }

    func showUndo(_ offer: UndoOffer, for flow: CaptureFlow) {
        toast.show(offer,
                   onUndo: { [weak flow] in flow?.undo() },
                   onClose: { [weak flow] in flow?.dismissUndo() })
    }

    func hideUndo() {
        toast.close()
    }
}
