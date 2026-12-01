//
//  CapturePill.swift
//  psst
//

import AppKit
import Observation
import SwiftUI

// The capture, outside the popover (DESIGN §6.1): while the list is closed, a small floating
// panel at the top of the CornerStack shows the recording (level, time, Stop, Cancel), then
// "Transcribing…" and "Planning…", or what went wrong.
//
// The popover can close mid-recording: you click somewhere else, or, on a Mac with a notch, the
// microphone indicator macOS adds to the menu bar pushes psst's icon behind the notch, and macOS
// hides it. Without this you'd have no Stop until the recording ran out (5 min).
final class CapturePill {
    // Where the list can be open: the menu bar popover, or the floating button's panel.
    enum Surface: Hashable { case menuBar, floatingButton }

    private let capture: CaptureFlow
    private var panel: NSPanel?
    private var openLists: Set<Surface> = []

    // Each list's window reports as it opens and closes.
    func list(_ surface: Surface, isOpen: Bool) {
        let wasOpen = !openLists.isEmpty
        if isOpen { openLists.insert(surface) } else { openLists.remove(surface) }
        if wasOpen != !openLists.isEmpty { update() }
    }

    init(capture: CaptureFlow) {
        self.capture = capture
        observe()
    }

    // Whether the pill shows: only with something to show, and never while the list is open, which
    // shows the same thing. Not for the preview, which has its own window.
    static func isShown(for phase: CaptureFlow.Phase, listIsOpen: Bool) -> Bool {
        guard !listIsOpen else { return false }
        switch phase {
        case .recording, .transcribing, .planning, .failed: return true
        case .idle, .previewing: return false
        }
    }

    // Follows the phase for as long as the app runs. The panel's own view redraws the level and the
    // time; this only decides whether the panel is up.
    private func observe() {
        withObservationTracking {
            _ = capture.phase
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.update()
                self?.observe()
            }
        }
    }

    private func update() {
        if Self.isShown(for: capture.phase, listIsOpen: !openLists.isEmpty) {
            if panel == nil { open() }
        } else if let panel {
            CornerStack.shared.remove(panel)
            self.panel = nil
        }
    }

    private func open() {
        let panel = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        // Sizes itself to what it shows; the CornerStack keeps it in the corner as it does.
        let hosting = FirstMouseHostingView(rootView: CapturePillView(capture: capture))
        panel.contentView = hosting
        panel.setContentSize(hosting.fittingSize)
        CornerStack.shared.show(panel, in: .capture)
        self.panel = panel
    }
}

struct CapturePillView: View {
    let capture: CaptureFlow

    var body: some View {
        Group {
            if case .recording(let level, let elapsed) = capture.phase {
                RecordingStrip(level: level, elapsed: elapsed,
                               onCancel: capture.cancelRecording,
                               onStop: { Task { await capture.stopRecording() } })
            } else {
                CaptureStatusView(capture: capture)
            }
        }
        .font(Theme.meta)
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
        .frame(width: 320, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}
