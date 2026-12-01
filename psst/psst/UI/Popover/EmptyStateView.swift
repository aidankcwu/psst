//
//  EmptyStateView.swift
//  psst
//

import SwiftUI

// Nothing in the session (DESIGN §6.1): one big record button, typing as the other way in, and
// what's waiting for today. Tapping a Today item starts a session with it.
struct EmptyStateView: View {
    let store: AppStore
    let capture: CaptureFlow
    let now: Date

    @State private var typing = false
    @State private var showsVoiceHint = false
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 14) {
                RecordButton(phase: capture.phase, size: .large, onRecord: record,
                             onStop: { Task { await capture.stopRecording() } })
                    .padding(.top, 8)
                prompt
                CaptureStatusView(capture: capture, showsVoiceHint: showsVoiceHint, alignment: .center)
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.top, 10)
            .padding(.bottom, 18)

            ScheduledSection(store: store, now: now, initiallyOpen: .today)
                .padding(.bottom, 8)
        }
    }

    // Under the button: the question, the recording's time, or the field you type into.
    @ViewBuilder private var prompt: some View {
        switch capture.phase {
        case .recording(let level, let elapsed):
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    LevelMeter(level: level)
                    Text(RecordButton.elapsed(elapsed))
                        .font(Theme.prompt)
                        .monospacedDigit()
                }
                Button("Cancel", action: capture.cancelRecording)
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.quiet)
            }
        case .idle, .failed:
            VStack(spacing: 8) {
                Text("What's the plan?")
                    .font(Theme.prompt)
                if typing {
                    CaptureField(capture: capture, placeholder: "Type it here, then Return", focus: $fieldFocused)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(Theme.hover, in: RoundedRectangle(cornerRadius: Theme.corner))
                        .task { fieldFocused = true }
                } else {
                    Button("type instead") { typing = true }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.accent)
                }
            }
        case .transcribing, .planning, .previewing:
            EmptyView()   // the status line says what's happening
        }
    }

    private func record() {
        Task {
            if await !capture.startRecording() {
                showsVoiceHint = capture.voice != .ready
                typing = true
            }
        }
    }
}
