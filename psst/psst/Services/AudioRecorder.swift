//
//  AudioRecorder.swift
//  psst
//

import Accelerate
import AVFoundation
import FluidAudio
import Synchronization
import os

// The microphone (DESIGN §8). An AVAudioEngine tap copies what you say, mixed down to mono, at the
// input's own sample rate, and measures how loud it is for the meter. The conversion to the 16 kHz
// Parakeet listens to happens once, when the recording stops (`RecordedAudio.resampled`), never in
// the tap: FluidAudio's AudioConverter builds a new AVAudioConverter and new buffers on every call,
// which the audio thread shouldn't wait on, and converting buffer by buffer would restart its
// resampling filter every tenth of a second. One pass over the whole clip is also how FluidAudio
// converts a file.
//
// Threads:
// - The engine is driven from the `AudioRecorder` actor, which runs on its own serial queue:
//   starting a device can block for a moment, and that shouldn't hold up the main thread or the
//   shared concurrency pool.
// - The tap runs on an AVAudioEngine thread. It touches only the take (`RecordingTake`), behind a
//   lock it holds just long enough to copy a buffer in, and never the main actor.
// - Meter readings leave the tap at most 12 times a second (`MeterThrottle`), through `onMeter`,
//   which the speech service hops to the main actor.

// Why recording didn't start, or stopped early, in words the popover shows as is.
nonisolated enum RecorderError: LocalizedError, Equatable, Sendable {
    case permissionDenied
    case noMicrophone
    case couldNotStart(String)
    case microphoneLost

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            "psst isn't allowed to use the microphone. Turn it on in System Settings › Privacy & Security › Microphone, or type instead."
        case .noMicrophone:
            "There's no microphone to record from. Connect one, or type instead."
        case .couldNotStart(let reason):
            "The microphone didn't start: \(reason)"
        case .microphoneLost:
            "The microphone went away while recording."
        }
    }
}

nonisolated enum MicrophoneAccess {
    // Whether psst may record, asking the first time (the system prompt shows
    // NSMicrophoneUsageDescription). Once you've said no, only System Settings can change it.
    static func request() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted: false
        @unknown default: false
        }
    }
}

// MARK: - The engine

actor AudioRecorder {
    private let queue = DispatchSerialQueue(label: "io.github.aidankcwu.psst.recorder", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    // Asked for buffers of about this many frames; AVAudioEngine may pick its own size.
    static let bufferFrames: AVAudioFrameCount = 4096

    private let engine = AVAudioEngine()
    private var take: RecordingTake?
    private var onMeter: (@Sendable (SpeechMeter) -> Void)?
    private var inputObserver: (any NSObjectProtocol)?

    // Starts recording from the default input, keeping at most `limit` seconds. Asks for the
    // microphone the first time.
    func start(limit: TimeInterval, onMeter: @escaping @Sendable (SpeechMeter) -> Void) async throws {
        guard await MicrophoneAccess.request() else { throw RecorderError.permissionDenied }
        cancel()   // whatever a recording that never stopped left behind
        let take = RecordingTake(limit: limit)
        try startEngine(into: take, onMeter: onMeter)
        self.take = take
        self.onMeter = onMeter
        inputObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            Task { await self?.inputChanged() }
        }
    }

    // Stops and hands over what was recorded.
    func stop() -> RecordedAudio {
        let audio = take?.finish()
        tearDown()
        return audio ?? RecordedAudio(limit: 0)
    }

    // Stops and throws the recording away.
    func cancel() {
        _ = take?.finish()
        tearDown()
    }

    private func startEngine(into take: RecordingTake, onMeter: @escaping @Sendable (SpeechMeter) -> Void) throws {
        let input = engine.inputNode
        // No input device reads as a zero format, and tapping it would raise an exception.
        let hardware = input.inputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0 else { throw RecorderError.noMicrophone }
        take.reserve(sampleRate: input.outputFormat(forBus: 0).sampleRate)
        input.removeTap(onBus: 0)
        // No format: the tap takes whatever the input delivers, so it can't disagree with the device.
        input.installTap(onBus: 0, bufferSize: Self.bufferFrames, format: nil,
                         block: Self.tap(into: take, onMeter: onMeter))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw RecorderError.couldNotStart(error.localizedDescription)
        }
        Log.speech.info("""
            Recording from \(hardware.channelCount) channels at \(Int(hardware.sampleRate)) Hz
            """)
    }

    private func tearDown() {
        if let inputObserver {
            NotificationCenter.default.removeObserver(inputObserver)
        }
        inputObserver = nil
        if take != nil {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()   // the microphone indicator goes off with it
        }
        take = nil
        onMeter = nil
    }

    // The input device changed (AirPods connected, a mic unplugged): AVAudioEngine has stopped
    // itself, so pick up the new input and carry on. With no input left, the recording ends here
    // and keeps what it has.
    private func inputChanged() {
        guard let take, let onMeter else { return }   // not recording any more
        Log.speech.notice("The audio input changed while recording")
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        do {
            try startEngine(into: take, onMeter: onMeter)
        } catch {
            Log.speech.error("The microphone didn't come back: \(error.localizedDescription, privacy: .public)")
            onMeter(take.interrupt(.microphoneLost))
            self.onMeter = nil
        }
    }

    // Built outside the actor, so the closure belongs to no actor: AVAudioEngine calls it on its own
    // thread.
    private nonisolated static func tap(into take: RecordingTake,
                                        onMeter: @escaping @Sendable (SpeechMeter) -> Void) -> AVAudioNodeTapBlock {
        { buffer, _ in
            if let reading = take.append(buffer) { onMeter(reading) }
        }
    }
}

// MARK: - The take

// One recording as the tap fills it: the audio so far and the meter's throttle, behind a lock the
// tap holds only to copy a buffer in. `finish` hands the audio over and closes the take, so a
// buffer that arrives after Stop is dropped.
nonisolated final class RecordingTake: Sendable {
    private struct State: Sendable {
        var audio: RecordedAudio
        var throttle: MeterThrottle
        var isOpen = true
    }

    private let state: Mutex<State>

    init(limit: TimeInterval, meterInterval: TimeInterval = MeterThrottle.defaultInterval) {
        state = Mutex(State(audio: RecordedAudio(limit: limit), throttle: MeterThrottle(interval: meterInterval)))
    }

    // Before the tap starts: room for the rest of the recording at the input's rate.
    func reserve(sampleRate: Double) {
        state.withLock { $0.audio.reserve(sampleRate: sampleRate) }
    }

    // From the tap: keeps the buffer, and returns a meter reading when one is due.
    func append(_ buffer: AVAudioPCMBuffer) -> SpeechMeter? {
        state.withLock { state in
            guard state.isOpen, let rms = state.audio.append(buffer) else { return nil }
            return state.throttle.reading(level: AudioLevel.meter(rms: rms), elapsed: state.audio.duration,
                                          isFinal: state.audio.isFull)
        }
    }

    // Ends the take early: nothing more is kept. Returns the reading that says so.
    func interrupt(_ reason: RecorderError) -> SpeechMeter {
        state.withLock { state in
            state.isOpen = false
            state.audio.interruption = reason
            return SpeechMeter(level: 0, elapsed: state.audio.duration, isFinal: true)
        }
    }

    // Closes the take and hands over its audio.
    func finish() -> RecordedAudio {
        state.withLock { state in
            state.isOpen = false
            var audio = RecordedAudio(limit: state.audio.limit)
            swap(&audio, &state.audio)
            return audio
        }
    }
}

// MARK: - Pure parts

// What a recording kept: your voice, mixed to mono, at the rate the input ran at, up to `limit`
// seconds in all. The input can change rate mid-recording (AirPods connecting, say), so it's kept
// in segments, one per rate, and each is converted on its own.
nonisolated struct RecordedAudio: Sendable {
    struct Segment: Equatable, Sendable {
        let sampleRate: Double
        var samples: [Float] = []
        var duration: TimeInterval { Double(samples.count) / sampleRate }
    }

    let limit: TimeInterval
    private(set) var segments: [Segment] = []
    private(set) var isFull = false             // it reached the limit; nothing after is kept
    var interruption: RecorderError?            // why it ended before Stop, if it did

    init(limit: TimeInterval) {
        self.limit = limit
    }

    var duration: TimeInterval { segments.reduce(0) { $0 + $1.duration } }

    // Opens a segment at this rate (unless the last one already is) with room reserved for the rest
    // of the recording, so the tap copies into memory that's already there instead of growing an
    // array on the audio thread. Reserved memory that's never written isn't touched.
    mutating func reserve(sampleRate: Double) {
        guard sampleRate > 0, !isFull else { return }
        openSegment(at: sampleRate)
        let last = segments.count - 1
        segments[last].samples.reserveCapacity(segments[last].samples.count + framesLeft(at: sampleRate))
    }

    // Mixes a buffer down to mono and keeps as much as fits under the limit. Returns how loud the
    // part it kept is (RMS), or nil when it kept nothing.
    mutating func append(_ buffer: AVAudioPCMBuffer) -> Float? {
        let format = buffer.format
        let frames = Int(buffer.frameLength)
        let channelCount = Int(format.channelCount)
        guard !isFull, frames > 0, channelCount > 0, format.sampleRate > 0,
              !format.isInterleaved || channelCount == 1,
              let channels = buffer.floatChannelData else { return nil }

        openSegment(at: format.sampleRate)
        let room = framesLeft(at: format.sampleRate)
        let kept = min(frames, room)
        if kept == room { isFull = true }
        guard kept > 0 else { return nil }

        let last = segments.count - 1
        let start = segments[last].samples.count
        segments[last].samples.append(contentsOf: UnsafeBufferPointer(start: channels[0], count: kept))
        return segments[last].samples.withUnsafeMutableBufferPointer { samples in
            let mono = samples.baseAddress! + start
            if channelCount > 1 {   // the average of the channels
                for channel in 1..<channelCount {
                    vDSP_vadd(mono, 1, channels[channel], 1, mono, 1, vDSP_Length(kept))
                }
                var scale = 1 / Float(channelCount)
                vDSP_vsmul(mono, 1, &scale, mono, 1, vDSP_Length(kept))
            }
            return AudioLevel.rms(UnsafeBufferPointer(start: mono, count: kept))
        }
    }

    // The whole recording as mono Float32 at `sampleRate`, each segment resampled in one pass by
    // FluidAudio's AudioConverter. Off the main actor: five minutes of audio takes a moment.
    @concurrent
    func resampled(to sampleRate: Double) async throws -> [Float] {
        let converter = AudioConverter(sampleRate: sampleRate)
        var output: [Float] = []
        output.reserveCapacity(Int((duration * sampleRate).rounded(.up)) + 64)
        for segment in segments where !segment.samples.isEmpty {
            output += try converter.resample(segment.samples, from: segment.sampleRate)
        }
        return output
    }

    private mutating func openSegment(at sampleRate: Double) {
        if segments.last?.sampleRate != sampleRate {
            segments.append(Segment(sampleRate: sampleRate))
        }
    }

    // How many more frames at this rate fit under the limit.
    private func framesLeft(at sampleRate: Double) -> Int {
        max(0, Int(((limit - duration) * sampleRate).rounded()))
    }
}

// How loud a stretch of audio is, on the meter's 0…1 scale.
nonisolated enum AudioLevel {
    static let silence: Float = -55   // dBFS at or below which the meter is empty
    static let full: Float = -15      // dBFS at or above which it's full; speech mostly sits between

    static func rms(_ samples: UnsafeBufferPointer<Float>) -> Float {
        guard let base = samples.baseAddress, !samples.isEmpty else { return 0 }
        var rms: Float = 0
        vDSP_rmsqv(base, 1, &rms, vDSP_Length(samples.count))
        return rms
    }

    // Linear in decibels, which is how loudness is heard: a meter linear in amplitude would barely
    // move for normal speech and jump for a cough.
    static func meter(rms: Float) -> Double {
        let decibels = 20 * log10(max(rms, 1e-9))
        return Double((decibels - silence) / (full - silence)).clamped(to: 0...1)
    }
}

// At most one meter reading per `interval` of recorded audio. In between, the loudest level is
// kept, so a short word still moves the meter. A final reading always goes out.
nonisolated struct MeterThrottle: Sendable {
    static let defaultInterval: TimeInterval = 1.0 / 12

    let interval: TimeInterval
    private var lastSent: TimeInterval?
    private var loudest = 0.0

    init(interval: TimeInterval = MeterThrottle.defaultInterval) {
        self.interval = interval
    }

    mutating func reading(level: Double, elapsed: TimeInterval, isFinal: Bool = false) -> SpeechMeter? {
        loudest = max(loudest, level)
        if !isFinal, let lastSent, elapsed - lastSent < interval { return nil }
        defer {
            lastSent = elapsed
            loudest = 0
        }
        return SpeechMeter(level: loudest, elapsed: elapsed, isFinal: isFinal)
    }
}
