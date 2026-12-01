//
//  CaptureStatusView.swift
//  psst
//

import SwiftUI

// What the capture is doing, under the record button or the input bar: transcribing, planning
// (with what you said), an error to read and dismiss, speech still getting ready, or why it
// couldn't (with Retry).
struct CaptureStatusView: View {
    let capture: CaptureFlow
    var showsVoiceHint = false   // you reached for the mic and it can't record
    var alignment: HorizontalAlignment = .leading

    private enum Status {
        case progress(String, Double?)   // a label over a progress line; nil progress slides
        case planning(transcript: String)
        case note(String)
        case error(String)
        case voiceFailed(String)         // the speech model couldn't get ready
    }

    // Nothing at all when there's nothing to say, so the stack around it adds no space.
    var body: some View {
        if let status {
            view(for: status)
                .font(Theme.meta)
                .multilineTextAlignment(alignment == .center ? .center : .leading)
                .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
        }
    }

    private var status: Status? {
        switch capture.phase {
        case .idle:
            switch capture.voice {
            case .preparing(let progress):
                return .progress("Preparing speech…" + (progress.map { " \(Int(($0 * 100).rounded()))%" } ?? ""), progress)
            case .unavailable(let reason?):
                return .voiceFailed(reason)
            case .unavailable(nil), .ready:
                return showsVoiceHint ? capture.voice.hint.map(Status.note) : nil
            }
        case .recording: return nil   // the record button and its strip show it
        case .transcribing: return .progress("Transcribing…", nil)
        case .planning(let transcript): return .planning(transcript: transcript)
        case .previewing: return .note("Reviewing the plan…")
        case .failed(let message): return .error(message)
        }
    }

    @ViewBuilder private func view(for status: Status) -> some View {
        switch status {
        case .progress(let label, let progress):
            line(label, progress: progress)
        case .planning(let transcript):
            VStack(alignment: alignment, spacing: 6) {
                line("Planning…", progress: nil)
                Text("“\(transcript)”")
                    .italic()
                    .foregroundStyle(Theme.quiet)
                    .lineLimit(4)
                    .textSelection(.enabled)
            }
        case .note(let text):
            Text(text)
                .foregroundStyle(Theme.quiet)
        case .error(let message):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(message)
                    .foregroundStyle(Theme.danger)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Dismiss", action: capture.dismissError)
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.quiet)
            }
        case .voiceFailed(let reason):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(reason)
                    .foregroundStyle(Theme.quiet)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Retry", action: capture.prepareVoice)
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.accent)
            }
        }
    }

    private func line(_ label: String, progress: Double?) -> some View {
        VStack(alignment: alignment, spacing: 6) {
            Text(label)
                .foregroundStyle(Theme.quiet)
            ProgressLine(progress: progress)
                .frame(maxWidth: alignment == .center ? 180 : .infinity)
        }
    }
}

// Typing to the planner: Return sends what you wrote to CaptureFlow, as a recording would.
struct CaptureField: View {
    let capture: CaptureFlow
    let placeholder: String
    var focus: FocusState<Bool>.Binding

    @State private var draft = ""
    @Environment(\.drawsStatically) private var drawsStatically

    var body: some View {
        if drawsStatically {
            Text(placeholder)
                .foregroundStyle(Theme.faint)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            TextField(placeholder, text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...5)
                .focused(focus)
                .disabled(capture.isBusy)
                .onSubmit(submit)
        }
    }

    private func submit() {
        guard draft.trimmedNonEmpty != nil, !capture.isBusy else { return }
        let text = draft
        draft = ""
        Task { await capture.submit(text) }
    }
}

// While recording, in place of the text field: the level, the time so far, and Cancel. Outside the
// popover (the CapturePill) there's no record button to press again, so it has its own Stop.
struct RecordingStrip: View {
    let level: Double
    let elapsed: TimeInterval
    let onCancel: () -> Void
    var onStop: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            LevelMeter(level: level)
            Text(RecordButton.elapsed(elapsed))
                .monospacedDigit()
            Spacer(minLength: 0)
            Button("Cancel", action: onCancel)
                .buttonStyle(.plain)
                .foregroundStyle(Theme.quiet)
            if let onStop {
                Button(action: onStop) {
                    Label("Stop", systemImage: "stop.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.recording)
                .fontWeight(.semibold)
                .padding(.leading, 4)
                .help("Stop and plan")
            }
        }
    }
}

extension SpeechReadiness {
    // What the popover says when you reach for the mic and it can't record.
    var hint: String? {
        switch self {
        case .ready:
            nil
        case .unavailable(let reason):
            reason ?? "Voice isn't set up yet, so type it for now."
        case .preparing(let progress):
            "Speech is still getting ready" + (progress.map { " (\(Int(($0 * 100).rounded()))%)" } ?? "")
                + ". Type it meanwhile."
        }
    }
}
