//
//  CaptureFlow.swift
//  psst
//

import Foundation
import Observation
import os

// What you said → Claude → a change to your plan (DESIGN §1, §5.4): record (or type), transcribe,
// plan. Small edits apply at once with an undo toast; anything bigger opens the full-screen preview.
@Observable
final class CaptureFlow {
    enum Phase {
        case idle
        case recording(level: Double, elapsed: TimeInterval)   // live, from the speech service
        case transcribing
        case planning(transcript: String)
        case previewing(PlanPreviewModel)
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var undoOffer: UndoOffer?   // the last small edit, while it can still be undone

    let store: AppStore
    @ObservationIgnored private let planner: any PlannerService
    @ObservationIgnored private let speech: (any SpeechCapturing)?
    @ObservationIgnored private let presenter: CapturePresenting?
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let undoDuration: Duration
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var undoExpiry: Task<Void, Never>?
    @ObservationIgnored private var recorderStarting = false   // `speech.start` hasn't returned yet
    @ObservationIgnored private var stopWhenStarted = false    // Stop was pressed meanwhile

    static let undoDuration = Duration.seconds(10)
    nonisolated static let maxRecording: TimeInterval = 5 * 60   // a recording stops itself here (DESIGN §8)

    init(store: AppStore, planner: any PlannerService, speech: (any SpeechCapturing)? = nil,
         presenter: CapturePresenting? = nil, calendar: Calendar = .current,
         undoDuration: Duration = CaptureFlow.undoDuration, clock: @escaping () -> Date = { .now }) {
        self.store = store
        self.planner = planner
        self.speech = speech
        self.presenter = presenter
        self.calendar = calendar
        self.undoDuration = undoDuration
        self.clock = clock
    }

    // One capture at a time: recording through previewing.
    var isBusy: Bool {
        switch phase {
        case .recording, .transcribing, .planning, .previewing: true
        case .idle, .failed: false
        }
    }

    // Whether you can talk to psst. No speech service (as under the tests) reads as unavailable, with
    // no reason.
    var voice: SpeechReadiness {
        speech?.readiness ?? .unavailable(nil)
    }

    // MARK: - Voice

    // Gets voice ready if it isn't: at launch, when the popover opens, and from Retry after a failure.
    func prepareVoice() {
        speech?.prepare()
    }

    // The record button. Returns false when it can't record (voice not ready, or the microphone
    // failed), so the popover can offer typing instead.
    @discardableResult
    func startRecording() async -> Bool {
        guard let speech, voice == .ready, !isBusy else { return false }
        phase = .recording(level: 0, elapsed: 0)
        recorderStarting = true
        stopWhenStarted = false
        do {
            try await speech.start { [weak self] meter in self?.receive(meter) }
        } catch {
            recorderStarting = false
            Log.speech.error("Recording failed to start: \(error.localizedDescription, privacy: .public)")
            phase = .failed(error.localizedDescription)
            return false
        }
        recorderStarting = false
        guard case .recording = phase else {   // cancelled while the microphone was starting
            speech.cancel()
            return false
        }
        if stopWhenStarted { await stopRecording() }
        return true
    }

    // Stop: what you said is transcribed, then planned.
    func stopRecording() async {
        guard let speech, case .recording = phase else { return }
        guard !recorderStarting else {
            stopWhenStarted = true
            return
        }
        phase = .transcribing
        let transcript: String
        do {
            transcript = try await speech.stop().trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            Log.speech.error("Transcription failed: \(error.localizedDescription, privacy: .public)")
            phase = .failed(error.localizedDescription)
            return
        }
        guard !transcript.isEmpty else {
            phase = .failed("Didn't catch anything. Try again, or type it.")
            return
        }
        await plan(transcript)
    }

    func cancelRecording() {
        guard case .recording = phase else { return }
        if !recorderStarting { speech?.cancel() }   // otherwise startRecording cancels once it can
        phase = .idle
    }

    private func receive(_ meter: SpeechMeter) {
        guard case .recording = phase else { return }
        phase = .recording(level: meter.level.clamped(to: 0...1), elapsed: meter.elapsed)
        // At the limit, or when the recording ended on its own (the microphone went away).
        if meter.isFinal || meter.elapsed >= Self.maxRecording {
            Task { await stopRecording() }
        }
    }

    // MARK: - Planning

    // Typed text, or anything else that's already words.
    func submit(_ text: String) async {
        let transcript = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !transcript.isEmpty, !isBusy else { return }
        await plan(transcript)
    }

    private func plan(_ transcript: String) async {
        phase = .planning(transcript: transcript)
        let context = PlannerContext(state: store.state, now: clock(), calendar: calendar)
        do {
            let edit = try await planner.plan(transcript: transcript, context: context)
            receive(edit, transcript: transcript)
        } catch {
            Log.planner.error("Planning failed: \(error.localizedDescription, privacy: .public)")
            phase = .failed(error.localizedDescription)
        }
    }

    // Applied to the plan as it is now, not as it was when you spoke: the app kept running meanwhile.
    private func receive(_ edit: PlanEdit, transcript: String) {
        let now = clock()
        let snapshot = store.state
        let (proposed, warnings) = PlanReducer.apply(edit, to: snapshot, now: now, calendar: calendar)
        for warning in warnings {
            Log.planner.notice("Plan edit: \(warning.description, privacy: .public)")
        }
        let diff = PlanDiff(before: snapshot, after: proposed)
        Log.planner.info("""
            Plan edit: \(edit.operations.count) operations, \(diff.added.count) new, \
            \(diff.changeCount) changes, \(diff.isSmall ? "small" : "preview", privacy: .public)
            """)

        if diff.isEmpty {
            phase = .failed(edit.note ?? "Nothing in that changes the plan.")
        } else if diff.isSmall {
            store.commit(proposed: proposed, basedOn: snapshot, undoable: true, now: now)
            phase = .idle
            offerUndo(UndoOffer(summary: diff.summary(now: now, calendar: calendar), note: edit.note))
        } else {
            dismissUndo()   // the preview's edit will be the last one
            phase = .previewing(PlanPreviewModel(transcript: transcript, note: edit.note, warnings: warnings,
                                                 snapshot: snapshot, proposed: proposed, calendar: calendar))
            presenter?.showPreview(for: self)
        }
    }

    // MARK: - Preview

    func confirmPreview() {
        guard case .previewing(let preview) = phase else { return }
        let now = clock()
        store.commit(proposed: preview.committable(now: now), basedOn: preview.snapshot, now: now)
        closePreview()
    }

    func cancelPreview() {
        guard case .previewing = phase else { return }
        closePreview()
    }

    private func closePreview() {
        presenter?.hidePreview()
        phase = .idle
    }

    func dismissError() {
        if case .failed = phase { phase = .idle }
    }

    // MARK: - Undo

    func undo() {
        guard undoOffer != nil else { return }
        store.undoLastPlanEdit(now: clock())
        dismissUndo()
    }

    func dismissUndo() {
        undoExpiry?.cancel()
        undoExpiry = nil
        guard undoOffer != nil else { return }
        undoOffer = nil
        store.discardPlanUndo()
        presenter?.hideUndo()
    }

    private func offerUndo(_ offer: UndoOffer) {
        undoExpiry?.cancel()
        undoOffer = offer
        presenter?.showUndo(offer, for: self)
        undoExpiry = Task { [weak self, undoDuration] in
            try? await Task.sleep(for: undoDuration)
            guard !Task.isCancelled, self?.undoOffer?.id == offer.id else { return }
            self?.dismissUndo()
        }
    }
}

// An edit that already applied, and what it did, for the toast.
struct UndoOffer: Identifiable, Equatable {
    let id = UUID()
    var summary: String   // inline Markdown, from PlanDiff.summary
    var note: String?     // the planner's note, if it had one
}

// What CaptureFlow shows outside the popover. The app uses windows (CaptureWindows); tests use none.
protocol CapturePresenting: AnyObject {
    func showPreview(for flow: CaptureFlow)
    func hidePreview()
    func showUndo(_ offer: UndoOffer, for flow: CaptureFlow)
    func hideUndo()
}
