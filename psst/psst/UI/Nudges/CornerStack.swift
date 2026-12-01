//
//  CornerStack.swift
//  psst
//

import AppKit

// The floating panels in the top-right corner, stacked so they never cover each other: the
// capture on top (while you record with the popover closed), then a nudge, then the undo toast.
// Panels come and go, and grow and shrink with what they show; the rest close up the gap. They
// keep clear of the floating button when it's in their way.
final class CornerStack {
    static let shared = CornerStack()

    enum Slot: Int, Comparable {
        case capture, nudge, toast

        static func < (a: Slot, b: Slot) -> Bool { a.rawValue < b.rawValue }
    }

    private var panels: [(slot: Slot, panel: NSPanel)] = []
    private static let margin: CGFloat = 16
    private static let spacing: CGFloat = 10
    private var resizing: NSObjectProtocol?

    // Where the floating button is, if it's up: panels that would cover it go below it instead.
    var reserved: CGRect? {
        didSet { if reserved != oldValue { layout() } }
    }

    private init() {
        // A panel that resized itself (its SwiftUI content changed) is put back in its place.
        resizing = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification,
                                                          object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let window = note.object as? NSWindow,
                      self.panels.contains(where: { $0.panel === window }) else { return }
                self.layout()
            }
        }
    }

    func show(_ panel: NSPanel, in slot: Slot) {
        panels.removeAll { $0.panel === panel }
        panels.append((slot, panel))
        panels.sort { $0.slot < $1.slot }
        layout()
        panel.orderFrontRegardless()
    }

    func remove(_ panel: NSPanel) {
        panel.orderOut(nil)
        panels.removeAll { $0.panel === panel }
        layout()
    }

    private func layout() {
        guard let screen = NSScreen.main?.visibleFrame else { return }
        let frames = Self.frames(for: panels.map(\.panel.frame.size), in: screen, avoiding: reserved)
        for ((_, panel), frame) in zip(panels, frames) where panel.frame != frame {
            panel.setFrame(frame, display: true)
        }
    }

    // Top to bottom from the top-right corner, `spacing` apart. A panel that would cover the
    // reserved rect starts below it instead, and the rest follow.
    static func frames(for sizes: [CGSize], in screen: CGRect, avoiding reserved: CGRect?) -> [CGRect] {
        var top = screen.maxY - margin
        return sizes.map { size in
            var frame = CGRect(x: screen.maxX - size.width - margin, y: top - size.height,
                               width: size.width, height: size.height)
            if let reserved, frame.intersects(reserved.insetBy(dx: -spacing / 2, dy: -spacing / 2)) {
                frame.origin.y = reserved.minY - spacing - size.height
            }
            top = frame.minY - spacing
            return frame
        }
    }
}
