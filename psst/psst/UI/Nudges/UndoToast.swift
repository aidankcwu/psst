//
//  UndoToast.swift
//  psst
//

import AppKit
import SwiftUI

// "Moved Consolidate UI/UX to tomorrow · Reordered 3 tasks — Undo", after a small edit applied
// on its own (DESIGN §5.4). A non-activating panel in the top-right corner, below any nudge, so
// it shows even after the popover closes. CaptureFlow decides when it goes (10 s).
final class UndoToast {
    private var panel: NSPanel?

    func show(_ offer: UndoOffer, onUndo: @escaping () -> Void, onClose: @escaping () -> Void) {
        close()
        let panel = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let hosting = FirstMouseHostingView(rootView: UndoToastView(offer: offer, onUndo: onUndo, onClose: onClose))
        panel.contentView = hosting
        panel.setContentSize(hosting.fittingSize)
        CornerStack.shared.show(panel, in: .toast)
        self.panel = panel
    }

    func close() {
        if let panel { CornerStack.shared.remove(panel) }
        panel = nil
    }
}

struct UndoToastView: View {
    let offer: UndoOffer
    let onUndo: () -> Void
    let onClose: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(summary)
                    .fixedSize(horizontal: false, vertical: true)
                if let note = offer.note {
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Button("Undo", action: onUndo)
                .buttonStyle(.borderless)
                .fontWeight(.semibold)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .opacity(hovering ? 1 : 0)
            .help("Keep this change")
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
        .frame(width: 320, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .onHover { hovering = $0 }
    }

    // The summary is inline Markdown: task names in italics.
    private var summary: AttributedString {
        (try? AttributedString(markdown: offer.summary,
                               options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(offer.summary)
    }
}
