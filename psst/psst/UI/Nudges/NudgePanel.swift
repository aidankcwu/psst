//
//  NudgePanel.swift
//  psst
//

import AppKit
import SwiftUI

// A small floating panel in the top-right corner (the CornerStack). Non-activating: it never steals
// focus or the keyboard from what you're doing. It stays until you answer it, close it (✕, "not
// now"), or it has nothing left to ask (you're back on task).
final class NudgePanel {
    private var panel: NSPanel?

    func show(_ nudge: Nudge, prompt: NudgePrompt, onChoice: @escaping (NudgeChoice) -> Void) {
        close()
        let panel = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        // Sizes itself to what it shows (More… is taller); the CornerStack keeps it in the corner.
        let hosting = FirstMouseHostingView(rootView: NudgePanelView(nudge: nudge, prompt: prompt, onChoice: onChoice))
        panel.contentView = hosting
        panel.setContentSize(hosting.fittingSize)
        CornerStack.shared.show(panel, in: .nudge)
        self.panel = panel
    }

    func close() {
        if let panel { CornerStack.shared.remove(panel) }
        panel = nil
    }
}

struct NudgePanelView: View {
    let nudge: Nudge
    let prompt: NudgePrompt
    var startingAt: NudgePromptView.Step = .main
    let onChoice: (NudgeChoice) -> Void
    @State private var hovering = false

    var body: some View {
        NudgePromptView(fact: nudge.fact, question: nudge.question, prompt: prompt, startingAt: startingAt,
                        onChoice: onChoice)
            .padding(16)
            .frame(width: 320, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(alignment: .topTrailing) {
                // The faintest thing on it, and only under the pointer: "not now".
                Button { onChoice(prompt.close) } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .padding(10)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tertiary)
                .opacity(hovering ? 1 : 0)
                .help("Not now")
                .accessibilityLabel("Not now")
            }
            .onHover { hovering = $0 }
    }
}
