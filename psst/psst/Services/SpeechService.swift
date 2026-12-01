//
//  SpeechService.swift
//  psst
//

import Foundation
import Observation
import os

// The app's voice (DESIGN §8): the microphone (AudioRecorder) and a speech model (Parakeet, through
// `SpeechModelSource`) behind the SpeechCapturing seam.
//
// Readiness:
//   preparing(nil) ──prepare()──▶ preparing(0…1 while downloading, nil while loading) ──▶ ready
//                                         │ fails
//                                         ▼
//                              unavailable("why") ──prepare() (Retry, the popover opening)──▶ preparing…
// A model on disk loads without the network; the attempt after a failure is allowed to fetch it
// again (`repairing`, see ParakeetTranscriber.load).
//
// Recording: start asks for the microphone and starts the tap; stop converts the clip to 16 kHz in
// one pass and transcribes it; cancel throws it away.
@Observable
final class SpeechService: SpeechCapturing {
    private(set) var readiness: SpeechReadiness = .preparing(progress: nil)

    @ObservationIgnored private let model: SpeechModelSource
    @ObservationIgnored private let recorder = AudioRecorder()
    @ObservationIgnored private let recordingLimit: TimeInterval
    @ObservationIgnored private var transcriber: (any SpeechTranscribing)?
    @ObservationIgnored private var preparation: Task<Void, Never>?
    @ObservationIgnored private var hasFailed = false        // so the next attempt may repair the cache
    @ObservationIgnored private var meter: (@MainActor (SpeechMeter) -> Void)?
    @ObservationIgnored private var recording = 0            // counts recordings, so a late reading is dropped
    @ObservationIgnored private var cancelling: Task<Void, Never>?

    // `recordingLimit`: how much audio a recording keeps at most (CaptureFlow stops it there too).
    init(recordingLimit: TimeInterval, model: SpeechModelSource = .parakeet) {
        self.recordingLimit = recordingLimit
        self.model = model
    }

    // MARK: - The model

    func prepare() {
        guard transcriber == nil, preparation == nil else { return }
        let repairing = hasFailed
        let model = model
        readiness = .preparing(progress: nil)
        Log.speech.info("Preparing speech\(repairing ? " again" : "", privacy: .public)")
        preparation = Task { [weak self] in
            let started = ContinuousClock.now
            let result: Result<any SpeechTranscribing, any Error>
            do {
                result = .success(try await model.load(repairing) { [weak self] progress in
                    Task { @MainActor [weak self] in self?.receive(progress) }
                })
            } catch {
                result = .failure(error)
            }
            self?.finishPreparing(result, after: ContinuousClock.now - started)
        }
    }

    // Whether `prepare` is still at work, for tests that wait on it.
    var isPreparing: Bool { preparation != nil }

    private func receive(_ progress: SpeechModelProgress) {
        guard preparation != nil, transcriber == nil else { return }   // a straggler after it finished
        readiness = progress.readiness
    }

    private func finishPreparing(_ result: Result<any SpeechTranscribing, any Error>, after duration: Duration) {
        preparation = nil
        switch result {
        case .success(let transcriber):
            self.transcriber = transcriber
            hasFailed = false
            readiness = .ready
            Log.speech.info("Speech is ready after \(duration.seconds, format: .fixed(precision: 1)) s")
        case .failure(let error):
            hasFailed = true
            readiness = .unavailable(Self.reason(for: error, downloaded: model.isOnDisk()))
            Log.speech.error("Speech couldn't get ready: \(error.localizedDescription, privacy: .public)")
        }
    }

    // What the popover says when the model couldn't get ready.
    nonisolated static func reason(for error: any Error, downloaded: Bool) -> String {
        if let known = error as? SpeechModelError { return known.localizedDescription }
        let what = downloaded ? "Speech couldn't load its model" : "Speech couldn't download its model"
        return "\(what): \(error.localizedDescription)"
    }

    // MARK: - Recording

    func start(meter: @escaping @MainActor (SpeechMeter) -> Void) async throws {
        guard transcriber != nil else { throw SpeechServiceError.notReady }
        if let cancelling {   // a cancel still tearing the last recording down
            await cancelling.value
            self.cancelling = nil
        }
        recording += 1
        let take = recording
        self.meter = meter
        do {
            try await recorder.start(limit: recordingLimit) { [weak self] reading in
                Task { @MainActor [weak self] in self?.deliver(reading, take: take) }
            }
        } catch {
            self.meter = nil
            throw error   // CaptureFlow shows it, and logs it
        }
        Log.speech.info("Recording")
    }

    private func deliver(_ reading: SpeechMeter, take: Int) {
        guard take == recording else { return }   // from a recording that has ended
        meter?(reading)
    }

    func stop() async throws -> String {
        meter = nil
        recording += 1
        let audio = await recorder.stop()
        guard let transcriber else { return "" }

        let started = ContinuousClock.now
        let samples = try await audio.resampled(to: ParakeetTranscriber.sampleRate)
        let converted = ContinuousClock.now
        let text = try await transcriber.transcribe(samples)
        Log.speech.info("""
            Transcribed \(audio.duration, format: .fixed(precision: 1)) s of audio: converted in \
            \((converted - started).seconds, format: .fixed(precision: 2)) s, transcribed in \
            \((ContinuousClock.now - converted).seconds, format: .fixed(precision: 2)) s, \(text.count) characters
            """)
        Log.speech.debug("Heard: \(text, privacy: .private)")
        // Nothing heard, and the microphone went away: say that, not "didn't catch anything".
        if text.isEmpty, let interruption = audio.interruption { throw interruption }
        return text
    }

    func cancel() {
        meter = nil
        recording += 1
        let recorder = recorder
        cancelling = Task { await recorder.cancel() }
        Log.speech.info("Recording cancelled")
    }
}

// What SpeechService needs from a model once it's loaded. ParakeetTranscriber in the app.
nonisolated protocol SpeechTranscribing: Sendable {
    // What was said in `samples` (16 kHz mono), trimmed; "" for a clip too short to hold any.
    func transcribe(_ samples: [Float]) async throws -> String
}

extension ParakeetTranscriber: SpeechTranscribing {}

// Where SpeechService gets its model: Parakeet in the app, a stand-in in tests.
nonisolated struct SpeechModelSource: Sendable {
    // Loads it (downloading first if needed). `repairing`: the last attempt failed, so the network
    // may be used even with the files on disk. `onProgress` is called from any thread.
    var load: @Sendable (_ repairing: Bool,
                         _ onProgress: @escaping @Sendable (SpeechModelProgress) -> Void) async throws -> any SpeechTranscribing
    // Whether its files are on this Mac, which tells a failed download from a failed load.
    var isOnDisk: @Sendable () -> Bool

    static let parakeet = SpeechModelSource(
        load: { repairing, onProgress in try await ParakeetTranscriber.load(repairing: repairing, onProgress: onProgress) },
        isOnDisk: { ParakeetTranscriber.isDownloaded })
}

nonisolated enum SpeechServiceError: LocalizedError {
    case notReady

    var errorDescription: String? {
        switch self {
        case .notReady: "Speech isn't ready yet. Type it meanwhile."
        }
    }
}

nonisolated extension Duration {
    var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
