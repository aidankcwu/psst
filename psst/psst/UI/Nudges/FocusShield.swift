//
//  FocusShield.swift
//  psst
//

import AppKit
import SwiftUI

// The strict-mode shield (DESIGN §7.3): a dimmed panel over the whole screen, on every Space and over
// full-screen apps, saying what you're meant to be doing. It never closes or redirects anything.
//
// It takes the keyboard without activating psst: the app you were in stays the front app, so psst
// keeps reading it, and the shield goes away by itself once you're back on task (switch to the work,
// and FocusMonitor sees it). It asks in the pop-ups' shape (NudgePromptView): Return means "Back
// to it", and so does Esc.
final class FocusShield: ShieldPresenting {
    private let panel = FullScreenPanel<FocusShieldView>()

    func show(_ content: ShieldContent, onChoice: @escaping (NudgeChoice) -> Void) {
        panel.show(FocusShieldView(content: content, onChoice: onChoice))
    }

    func hide() {
        panel.hide()
    }
}

struct FocusShieldView: View {
    let content: ShieldContent
    let onChoice: (NudgeChoice) -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            card
        }
        .onExitCommand { onChoice(content.prompt.close) }
    }

    private var card: some View {
        VStack(spacing: 16) {
            NudgePromptView(fact: content.distraction.map { "You're on \($0)" },
                            question: "Back to \(content.taskTitle)?",
                            note: content.scope.map { "On task means: \($0)" },
                            prompt: content.prompt, style: .shield, onChoice: onChoice)
            if let entry = content.allowEntry {
                Text("“It's for this task” allows \(entry) for this task.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 32)
        .frame(maxWidth: 560)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .shadow(color: .black.opacity(0.3), radius: 30, y: 10)
    }
}
