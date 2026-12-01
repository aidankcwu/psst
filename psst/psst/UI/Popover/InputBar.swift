//
//  InputBar.swift
//  psst
//

import SwiftUI

// The bottom of the session (DESIGN §6.1): say or type a change, and the planner works it in.
// Unlike "+ Add task", this goes through Claude. While recording, the field gives way to the level,
// the time so far and Cancel.
struct InputBar: View {
    let capture: CaptureFlow
    @State private var showsVoiceHint = false
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                RecordButton(phase: capture.phase, size: .compact, onRecord: record,
                             onStop: { Task { await capture.stopRecording() } })
                if case .recording(let level, let elapsed) = capture.phase {
                    RecordingStrip(level: level, elapsed: elapsed, onCancel: capture.cancelRecording)
                } else {
                    CaptureField(capture: capture, placeholder: "Say or type a change…", focus: $fieldFocused)
                }
            }
            CaptureStatusView(capture: capture, showsVoiceHint: showsVoiceHint)
        }
        .padding(.horizontal, Theme.gutter)
        .padding(.vertical, 10)
    }

    // Without voice, the mic points you at the field instead.
    private func record() {
        Task {
            if await !capture.startRecording() {
                showsVoiceHint = capture.voice != .ready
                fieldFocused = true
            }
        }
    }
}
