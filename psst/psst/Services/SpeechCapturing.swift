//
//  SpeechCapturing.swift
//  psst
//

import Foundation
import Observation

// Voice in, text out (DESIGN §8): the seam CaptureFlow records through. The app's is SpeechService
// (an AVAudioEngine tap and FluidAudio's Parakeet); tests use a fake. With none, psst is typing-only
// and the record button offers the text field instead.
//
// Conforming types are @Observable, so the popover follows `readiness` (the model loads in the
// background at launch) without polling.
protocol SpeechCapturing: AnyObject, Observable {
    // Whether recording can start now.
    var readiness: SpeechReadiness { get }

    // Gets ready to record if it isn't: called at launch, when the popover opens, and by Retry.
    // Does nothing while ready or already preparing; after a failure it tries again.
    func prepare()

    // Starts recording. Until `stop` or `cancel`, `meter` is called on the main actor with the live
    // input level and the time recorded so far, a few times a second. Throws when it can't record
    // (no microphone, permission denied); the message is shown as is.
    func start(meter: @escaping @MainActor (SpeechMeter) -> Void) async throws

    // Stops recording and returns what was said, or "" when there was nothing usable (a clip under
    // 0.3 s, silence).
    func stop() async throws -> String

    // Stops recording and throws the audio away.
    func cancel()
}

nonisolated enum SpeechReadiness: Equatable, Sendable {
    case unavailable(String?)           // can't record: no service yet (nil), or why not, in words
    case preparing(progress: Double?)   // downloading or loading the model; 0…1 when known
    case ready
}

nonisolated struct SpeechMeter: Equatable, Sendable {
    var level: Double            // 0…1, for the level meter
    var elapsed: TimeInterval    // recorded so far
    // The recording stopped on its own (it reached its length limit, or the microphone went away):
    // `stop` returns what was heard up to here.
    var isFinal = false
}
