//
//  BlockScreen.swift
//  psst
//

import AppKit
import SwiftUI

// The block screen (DESIGN §7.6): over everything, and there's no dismissing it. It goes when what's
// in front stops being blocked: you close the tab (its button does that for you), switch to the work,
// or are given time. To get past it, say or type why you need it, and Claude decides.
final class BlockScreen: BlockPresenting {
    var flow: BlockFlow?
    var onClosed: () -> Void = {}   // after its button closed the tab: look again at once
    private let panel = FullScreenPanel<BlockScreenView>()
    private var shownSite: String?

    func show(_ content: BlockContent) {
        guard let flow else { return }
        if content.site != shownSite { flow.reset() }   // a different site: a fresh ask
        shownSite = content.site
        panel.show(BlockScreenView(content: content, flow: flow, onClose: { [weak self] in
            BlockedScreenCloser.close(content)
            self?.onClosed()
        }))
    }

    func hide() {
        shownSite = nil
        flow?.reset()
        panel.hide()
    }
}

struct BlockScreenView: View {
    let content: BlockContent
    let flow: BlockFlow
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.8).ignoresSafeArea()
            VStack(spacing: 28) {
                VStack(spacing: 10) {
                    Text(headline)
                        .font(.largeTitle.weight(.semibold))
                        .multilineTextAlignment(.center)
                    Text(subline)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                Button(content.isWebPage ? "Close this tab" : "Hide \(content.app)", action: onClose)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                AccessAskView(flow: flow)
                    .frame(maxWidth: 440)
                    .padding(.top, 12)
            }
            .padding(.horizontal, 48)
            .padding(.vertical, 40)
            .frame(maxWidth: 600)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            .shadow(color: .black.opacity(0.3), radius: 30, y: 10)
        }
        .onExitCommand {}   // Esc does nothing: closing the site is the way out
    }

    private var headline: String {
        switch content.reason {
        case .listed, .similar: "\(content.site) is blocked"
        case .shorts: "No Shorts"
        case .offPurpose: "That's not what \(content.site) is open for"
        }
    }

    private var subline: String {
        switch content.reason {
        case .listed: "You're on \(content.taskTitle). Back to work."
        case .similar: "You blocked it for tasks like \(content.taskTitle). Back to work."
        case .shorts: "YouTube is open for something else. Shorts never count."
        case .offPurpose(let purpose): "It's open for \(purpose)."
        }
    }
}

// "Need it for this task?": a line to type in, or the mic, then Claude's answer.
private struct AccessAskView: View {
    let flow: BlockFlow
    @State private var draft = ""
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 10) {
            switch flow.phase {
            case .listening(let level, let elapsed):
                HStack(spacing: 10) {
                    LevelMeter(level: level)
                    Text(RecordButton.elapsed(elapsed)).monospacedDigit()
                    Spacer(minLength: 0)
                    Button("Cancel") { flow.reset() }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    Button("Done") { Task { await flow.stopListening() } }
                        .buttonStyle(.borderedProminent)
                }
            case .thinking(let said):
                VStack(spacing: 8) {
                    ProgressLine(progress: nil)
                        .frame(maxWidth: 200)
                    if !said.isEmpty {
                        Text("“\(said)”")
                            .italic()
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                }
            case .answered(let message, granted: true):
                Text(message)
                    .font(.title3)
            case .idle, .answered(_, granted: false), .failed:
                ask
            }
        }
        .multilineTextAlignment(.center)
    }

    private var ask: some View {
        VStack(spacing: 10) {
            if case .answered(let message, _) = flow.phase {
                Text(message)
                    .font(.title3)
            } else if case .failed(let message) = flow.phase {
                Text(message)
                    .foregroundStyle(Theme.danger)
            } else {
                Text("Need it for this task?")
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                TextField("Say why", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .focused($typing)
                    .onSubmit(send)
                if flow.canSpeak {
                    Button { Task { await flow.listen() } } label: {
                        Image(systemName: "mic.fill")
                    }
                    .help("Say why")
                }
            }
            .controlSize(.large)
        }
    }

    private func send() {
        let text = draft
        guard text.trimmedNonEmpty != nil else { return }
        draft = ""
        Task { await flow.ask(text) }
    }
}
