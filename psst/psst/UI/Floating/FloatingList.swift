//
//  FloatingList.swift
//  psst
//

import AppKit
import SwiftUI

// The list, opened from the floating button (DESIGN §6.4): the popover's content in a panel beside
// the button, opening away from the edge the button sits on. Like the menu bar popover, it takes the
// keyboard without bringing psst forward, so the app you were in stays in front, and it closes when
// you click anywhere else, press Esc, or click the button again.
final class FloatingList: NSObject, NSWindowDelegate {
    private let store: AppStore
    private let capture: CaptureFlow
    private let onOpenChange: (Bool) -> Void
    private var panel: ListPanel?
    private var anchor: (button: CGRect, edge: BubblePlacement.Edge, area: CGRect)?

    static let gap: CGFloat = 8   // between the button and the list

    init(store: AppStore, capture: CaptureFlow, onOpenChange: @escaping (Bool) -> Void) {
        self.store = store
        self.capture = capture
        self.onOpenChange = onOpenChange
    }

    var isOpen: Bool { panel?.isVisible == true }

    func toggle(beside button: CGRect, edge: BubblePlacement.Edge, in area: CGRect) {
        if isOpen { close() } else { open(beside: button, edge: edge, in: area) }
    }

    func open(beside button: CGRect, edge: BubblePlacement.Edge, in area: CGRect) {
        let panel = self.panel ?? makePanel()
        anchor = (button, edge, area)
        place(panel)
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.orderOut(nil)
        anchor = nil
    }

    // The button moved or changed size: if the list is open, it follows.
    func move(beside button: CGRect, edge: BubblePlacement.Edge, in area: CGRect) {
        guard let panel, isOpen else { return }
        anchor = (button, edge, area)
        place(panel)
    }

    // One panel for the app's life, as MenuBarExtra keeps its window: what you had open in it
    // (a task's details) is still there next time.
    private func makePanel() -> ListPanel {
        let panel = ListPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
                              backing: .buffered, defer: false)
        panel.level = .popUpMenu   // above the floating button and the corner panels
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.onCancel = { [weak self] in self?.close() }
        panel.delegate = self

        // Exactly as tall as what it shows, like the menu bar's popover: a window that only grows would
        // leave the list floating in empty space after it shrinks.
        let content = PopoverView(store: store, capture: capture, onOpenChange: onOpenChange)
            .fixedSize(horizontal: false, vertical: true)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        let hosting = NSHostingView(rootView: content)
        panel.contentView = hosting
        panel.setContentSize(hosting.fittingSize)
        self.panel = panel
        return panel
    }

    private func place(_ panel: NSPanel) {
        guard let anchor else { return }
        let frame = Self.frame(size: panel.frame.size, beside: anchor.button, edge: anchor.edge, in: anchor.area)
        if frame != panel.frame { panel.setFrame(frame, display: true) }
    }

    // Where the list goes: beside the button, away from its edge (left of a button on the right edge,
    // below one on the top), lined up with it, and kept on screen. On a side or the top it hangs from
    // the button's top, so it grows downward; on the bottom it stands on the button's top, so it grows up.
    static func frame(size: CGSize, beside button: CGRect, edge: BubblePlacement.Edge, in area: CGRect) -> CGRect {
        var origin: CGPoint = switch edge {
        case .right: CGPoint(x: button.minX - gap - size.width, y: button.maxY - size.height)
        case .left: CGPoint(x: button.maxX + gap, y: button.maxY - size.height)
        case .top: CGPoint(x: button.midX - size.width / 2, y: button.minY - gap - size.height)
        case .bottom: CGPoint(x: button.midX - size.width / 2, y: button.maxY + gap)
        }
        let margin = BubblePlacement.margin
        origin.x = origin.x.clamped(to: area.minX + margin...max(area.minX + margin, area.maxX - margin - size.width))
        origin.y = origin.y.clamped(to: area.minY + margin...max(area.minY + margin, area.maxY - margin - size.height))
        return CGRect(origin: origin, size: size)
    }

    // MARK: - NSWindowDelegate

    // Clicking anywhere else closes it, as it does the popover.
    func windowDidResignKey(_ notification: Notification) {
        close()
    }

    // Its content grew or shrank (a task added, details opened): back beside the button.
    func windowDidResize(_ notification: Notification) {
        guard let panel, isOpen else { return }
        place(panel)
        panel.invalidateShadow()
    }
}

// A borderless panel that can take the keyboard (for the input bar and the details' fields)
// without activating psst, and closes on Esc when nothing inside used it.
private final class ListPanel: NSPanel {
    var onCancel: () -> Void = {}

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onCancel()
    }
}
