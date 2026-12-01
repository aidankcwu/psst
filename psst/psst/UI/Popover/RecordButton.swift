//
//  RecordButton.swift
//  psst
//

import SwiftUI

// The record button (DESIGN §6.1, §8): large on the empty popover, small in the input bar. It follows
// the capture: a mic to start, a stop square while recording (large, with a halo that moves with
// your voice), dimmed while psst transcribes or plans.
struct RecordButton: View {
    enum Size { case large, compact }

    let phase: CaptureFlow.Phase
    var size: Size = .large
    let onRecord: () -> Void
    let onStop: () -> Void

    var body: some View {
        Button(action: isRecording ? onStop : onRecord) {
            switch size {
            case .large: large
            case .compact: compact
            }
        }
        .buttonStyle(.plain)
        .disabled(isWaiting)
        .help(isRecording ? "Stop and plan" : "Record what you need to do")
        .accessibilityLabel(isRecording ? "Stop recording" : "Record")
    }

    private var large: some View {
        ZStack {
            if case .recording(let level, _) = phase {
                Circle()
                    .fill(Theme.recording.opacity(0.16))
                    .scaleEffect(1.08 + 0.4 * level)
                    .animation(.easeOut(duration: 0.12), value: level)
            }
            Circle()
                .fill(isRecording ? Theme.recording : Theme.accent)
            Image(systemName: isRecording ? "stop.fill" : "mic.fill")
                .font(.system(size: Theme.recordButton * 0.38, weight: .semibold))
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: Theme.recordButton, height: Theme.recordButton)
        .opacity(isWaiting ? 0.4 : 1)
        .contentShape(Circle())
    }

    private var compact: some View {
        Image(systemName: isRecording ? "stop.circle.fill" : "mic")
            .font(.system(size: 15))
            .foregroundStyle(isRecording ? Theme.recording : Theme.quiet)
            .frame(width: 20, height: 20)
            .opacity(isWaiting ? 0.4 : 1)
            .contentShape(Rectangle())
    }

    private var isRecording: Bool {
        if case .recording = phase { true } else { false }
    }

    // Busy with something that isn't the recording itself.
    private var isWaiting: Bool {
        switch phase {
        case .transcribing, .planning, .previewing: true
        case .idle, .recording, .failed: false
        }
    }

    // "0:42": recorded time as a stopwatch reads it.
    static func elapsed(_ elapsed: TimeInterval) -> String {
        Duration.seconds(max(0, elapsed)).formatted(.time(pattern: .minuteSecond))
    }
}
