//
//  SpeechTests.swift
//  psstTests
//
//  The pure parts of voice (DESIGN §8): the meter's level and throttle, what a recording keeps
//  (the five-minute cap, rate changes, mixing to mono), the conversion to 16 kHz, Parakeet's
//  minimum length and how model progress reads in the popover. No microphone, no model, no network.
//

import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import psst

// A non-interleaved Float32 buffer holding these channels.
func makeBuffer(_ channels: [[Float]], rate: Double) -> AVAudioPCMBuffer {
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                               channels: AVAudioChannelCount(channels.count), interleaved: false)!
    let frames = channels[0].count
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    for (index, samples) in channels.enumerated() {
        samples.withUnsafeBufferPointer { source in
            buffer.floatChannelData![index].update(from: source.baseAddress!, count: frames)
        }
    }
    return buffer
}

// A sine wave: `seconds` of it at `rate`.
func tone(seconds: Double, rate: Double, amplitude: Float = 0.5, frequency: Double = 440) -> [Float] {
    (0..<Int(seconds * rate)).map { amplitude * Float(sin(2 * .pi * frequency * Double($0) / rate)) }
}

struct AudioLevelTests {
    @Test func rmsOfASteadySignal() {
        let half: [Float] = Array(repeating: 0.5, count: 1000)
        #expect(half.withUnsafeBufferPointer(AudioLevel.rms) == 0.5)
        let sine = tone(seconds: 1, rate: 16_000, amplitude: 0.8)
        #expect(abs(sine.withUnsafeBufferPointer(AudioLevel.rms) - 0.8 / Float(2).squareRoot()) < 0.001)
        #expect([Float]().withUnsafeBufferPointer(AudioLevel.rms) == 0)
    }

    // Linear in decibels between silence (−55 dBFS) and full (−15 dBFS).
    @Test func theMeterFollowsLoudnessInDecibels() {
        func rms(dB: Float) -> Float { pow(10, dB / 20) }
        #expect(AudioLevel.meter(rms: 0) == 0)
        #expect(AudioLevel.meter(rms: rms(dB: -70)) == 0)
        #expect(abs(AudioLevel.meter(rms: rms(dB: -55))) < 0.001)
        #expect(abs(AudioLevel.meter(rms: rms(dB: -35)) - 0.5) < 0.001)
        #expect(abs(AudioLevel.meter(rms: rms(dB: -15)) - 1) < 0.001)
        #expect(AudioLevel.meter(rms: 1) == 1)
    }
}

struct MeterThrottleTests {
    @Test func sendsAtMostOneReadingPerInterval() {
        var throttle = MeterThrottle(interval: 0.1)
        #expect(throttle.reading(level: 0.2, elapsed: 0.01) == SpeechMeter(level: 0.2, elapsed: 0.01))   // the first goes out
        #expect(throttle.reading(level: 0.9, elapsed: 0.05) == nil)
        #expect(throttle.reading(level: 0.3, elapsed: 0.08) == nil)
        // The loudest level since the last reading, so a short word still shows.
        #expect(throttle.reading(level: 0.1, elapsed: 0.11) == SpeechMeter(level: 0.9, elapsed: 0.11))
        #expect(throttle.reading(level: 0.4, elapsed: 0.15) == nil)
        // The last reading always goes out, and says it's the last.
        #expect(throttle.reading(level: 0.2, elapsed: 0.16, isFinal: true)
                == SpeechMeter(level: 0.4, elapsed: 0.16, isFinal: true))
    }

    @Test func tapBuffersOfTenMillisecondsGiveAboutTwelveReadingsASecond() {
        var throttle = MeterThrottle()
        let sent = (1...100).compactMap { throttle.reading(level: 0.5, elapsed: Double($0) / 100) }
        #expect((11...13).contains(sent.count))
    }
}

struct RecordedAudioTests {
    @Test func keepsMonoAsItCame() throws {
        var audio = RecordedAudio(limit: 10)
        let samples = tone(seconds: 0.1, rate: 48_000)
        let kept = audio.append(makeBuffer([samples], rate: 48_000))
        let rms = try #require(kept)
        #expect(abs(rms - 0.5 / Float(2).squareRoot()) < 0.001)
        #expect(audio.segments == [RecordedAudio.Segment(sampleRate: 48_000, samples: samples)])
        #expect(abs(audio.duration - 0.1) < 1e-9)
        #expect(!audio.isFull)
    }

    @Test func mixesChannelsToTheirAverage() {
        var audio = RecordedAudio(limit: 10)
        let left: [Float] = [1, 0.5, -1, 0]
        let right: [Float] = [0, 0.5, 1, -0.5]
        #expect(audio.append(makeBuffer([left, right], rate: 44_100)) != nil)
        #expect(audio.segments.first?.samples == [0.5, 0.5, 0, -0.25])
    }

    // Five minutes at most: the rest of a buffer past the limit is dropped, and so is anything after.
    @Test func stopsKeepingAtTheLimit() {
        var audio = RecordedAudio(limit: 1)
        let rate = 16_000.0
        let chunk = tone(seconds: 0.75, rate: rate)
        #expect(audio.append(makeBuffer([chunk], rate: rate)) != nil)
        #expect(!audio.isFull)
        #expect(audio.append(makeBuffer([chunk], rate: rate)) != nil)   // a quarter second of it fits
        #expect(audio.isFull)
        #expect(audio.segments.first?.samples.count == 16_000)
        #expect(audio.duration == 1)
        #expect(audio.append(makeBuffer([chunk], rate: rate)) == nil)
        #expect(audio.segments.first?.samples.count == 16_000)
    }

    @Test func theAppLimitIsFiveMinutes() {
        #expect(CaptureFlow.maxRecording == 300)
        var audio = RecordedAudio(limit: CaptureFlow.maxRecording)
        audio.reserve(sampleRate: 48_000)
        #expect((audio.segments.first?.samples.capacity ?? 0) >= 48_000 * 300)   // the tap never grows it
        #expect(audio.duration == 0)
    }

    // The input switched devices mid-recording: each rate keeps its own segment.
    @Test func aRateChangeStartsANewSegment() async throws {
        var audio = RecordedAudio(limit: 10)
        _ = audio.append(makeBuffer([tone(seconds: 0.5, rate: 48_000)], rate: 48_000))
        _ = audio.append(makeBuffer([tone(seconds: 0.5, rate: 48_000)], rate: 48_000))
        _ = audio.append(makeBuffer([tone(seconds: 0.25, rate: 24_000)], rate: 24_000))
        #expect(audio.segments.map(\.sampleRate) == [48_000, 24_000])
        #expect(abs(audio.duration - 1.25) < 1e-9)

        let speech = try await audio.resampled(to: 16_000)
        #expect(abs(speech.count - 20_000) <= 32)   // 1.25 s at 16 kHz, give or take the filter's edges
    }

    @Test func sixteenKilohertzNeedsNoConversion() async throws {
        var audio = RecordedAudio(limit: 10)
        let samples = tone(seconds: 0.5, rate: 16_000)
        _ = audio.append(makeBuffer([samples], rate: 16_000))
        #expect(try await audio.resampled(to: 16_000) == samples)
    }

    // A 0.29 s clip at 48 kHz comes out under Parakeet's 4,800-sample minimum; 0.31 s doesn't.
    @Test func shortClipsAreTooShortForParakeet() async throws {
        #expect(ParakeetTranscriber.minimumSamples == 4_800)
        #expect(!ParakeetTranscriber.canTranscribe(sampleCount: 4_799))
        #expect(ParakeetTranscriber.canTranscribe(sampleCount: 4_800))

        for (seconds, usable) in [(0.29, false), (0.31, true)] {
            var audio = RecordedAudio(limit: 10)
            _ = audio.append(makeBuffer([tone(seconds: seconds, rate: 48_000)], rate: 48_000))
            let samples = try await audio.resampled(to: ParakeetTranscriber.sampleRate)
            #expect(ParakeetTranscriber.canTranscribe(sampleCount: samples.count) == usable, "\(seconds) s")
        }
        let nothing = try await RecordedAudio(limit: 10).resampled(to: 16_000)
        #expect(nothing.isEmpty)
    }

    @Test func ignoresBuffersItCantRead() {
        var audio = RecordedAudio(limit: 10)
        let empty = makeBuffer([tone(seconds: 0.01, rate: 48_000)], rate: 48_000)
        empty.frameLength = 0
        #expect(audio.append(empty) == nil)
        let interleaved = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                                                    channels: 2, interleaved: true)!,
                                           frameCapacity: 480)!
        interleaved.frameLength = 480
        #expect(audio.append(interleaved) == nil)
        #expect(audio.segments.allSatisfy { $0.samples.isEmpty })
    }
}

struct RecordingTakeTests {
    // What the tap does with each buffer: keep it, and now and then a reading for the meter.
    @Test func throttlesTheMeterAndEndsAtTheLimit() {
        let take = RecordingTake(limit: 1, meterInterval: 0.1)
        let rate = 48_000.0
        var readings: [SpeechMeter] = []
        for _ in 0..<50 {   // 50 × 0.025 s, past the 1 s limit
            if let reading = take.append(makeBuffer([tone(seconds: 0.025, rate: rate, amplitude: 0.1)], rate: rate)) {
                readings.append(reading)
            }
        }
        #expect((8...12).contains(readings.count))
        #expect(readings.allSatisfy { $0.level > 0 && $0.level <= 1 })
        #expect(readings.map(\.elapsed) == readings.map(\.elapsed).sorted())
        let last = readings.last
        #expect(last?.isFinal == true)
        #expect(last?.elapsed == 1)
        #expect(readings.dropLast().allSatisfy { !$0.isFinal })

        let audio = take.finish()
        #expect(audio.duration == 1)
        #expect(audio.interruption == nil)
    }

    @Test func nothingIsKeptAfterFinishing() {
        let take = RecordingTake(limit: 10)
        _ = take.append(makeBuffer([tone(seconds: 0.1, rate: 16_000)], rate: 16_000))
        let audio = take.finish()
        #expect(take.append(makeBuffer([tone(seconds: 0.1, rate: 16_000)], rate: 16_000)) == nil)
        #expect(abs(audio.duration - 0.1) < 1e-9)
        #expect(take.finish().duration == 0)   // it was handed over
    }

    // The microphone went away: the last reading says so, and what came before is kept.
    @Test func anInterruptionEndsTheTakeButKeepsTheAudio() {
        let take = RecordingTake(limit: 10)
        _ = take.append(makeBuffer([tone(seconds: 0.5, rate: 16_000)], rate: 16_000))
        let last = take.interrupt(.microphoneLost)
        #expect(last == SpeechMeter(level: 0, elapsed: 0.5, isFinal: true))
        #expect(take.append(makeBuffer([tone(seconds: 0.5, rate: 16_000)], rate: 16_000)) == nil)
        let audio = take.finish()
        #expect(audio.duration == 0.5)
        #expect(audio.interruption == .microphoneLost)
    }
}

struct SpeechModelProgressTests {
    // FluidAudio: 0…0.5 downloading, then compiling; a step already on disk is "0 of 0 files" at 0.5.
    @Test func onlyARealDownloadHasAPercentage() {
        #expect(SpeechModelProgress(reported: 0, filesToDownload: 9) == .downloading(percent: 0))
        #expect(SpeechModelProgress(reported: 0.2, filesToDownload: 9) == .downloading(percent: 40))
        #expect(SpeechModelProgress(reported: 0.5, filesToDownload: 9) == .downloading(percent: 100))
        #expect(SpeechModelProgress(reported: 0.75, filesToDownload: 9) == .downloading(percent: 100))
        #expect(SpeechModelProgress(reported: 0.5, filesToDownload: 0) == .loading)    // already on disk
        #expect(SpeechModelProgress(reported: 0.75, filesToDownload: nil) == .loading) // compiling
        #expect(SpeechModelProgress(reported: 0, filesToDownload: nil) == .loading)    // listing
    }

    @Test func readsAsPreparingInThePopover() {
        #expect(SpeechModelProgress.downloading(percent: 40).readiness == .preparing(progress: 0.4))
        #expect(SpeechModelProgress.loading.readiness == .preparing(progress: nil))
        #expect(SpeechReadiness.preparing(progress: 0.4).hint == "Speech is still getting ready (40%). Type it meanwhile.")
    }

    // FluidAudio calls back for every chunk; the popover hears once per change, in order.
    @Test func theRelayPassesOnChangesOnly() {
        let heard = Mutex<[SpeechModelProgress]>([])
        let relay = ProgressRelay { progress in heard.withLock { $0.append(progress) } }
        for progress: SpeechModelProgress in [.loading, .downloading(percent: 0), .downloading(percent: 0),
                                              .downloading(percent: 1), .downloading(percent: 1),
                                              .downloading(percent: 100), .loading, .loading] {
            relay.report(progress)
        }
        #expect(heard.withLock { $0 } == [.loading, .downloading(percent: 0), .downloading(percent: 1),
                                         .downloading(percent: 100), .loading])
    }

    @Test func aFailureSaysWhichStepFailed() {
        let refused = URLError(.badServerResponse)
        #expect(SpeechService.reason(for: refused, downloaded: false)
                == "Speech couldn't download its model: \(refused.localizedDescription)")
        #expect(SpeechService.reason(for: SpeechModelError.offline, downloaded: false)
                == "Speech needs the internet once, to download its model (465 MB). Check the connection, then retry.")
        #expect(SpeechService.reason(for: RecorderError.noMicrophone, downloaded: true)
                .hasPrefix("Speech couldn't load its model: "))
    }

    // A download that would fill the disk is refused up front, with how much space there is.
    @Test func aDownloadNeedsRoom() throws {
        try ParakeetTranscriber.checkRoomToDownload(available: 5_000_000_000)
        #expect(throws: SpeechModelError.self) { try ParakeetTranscriber.checkRoomToDownload(available: 1_400_000_000) }
        try ParakeetTranscriber.checkRoomToDownload(available: nil)   // unknown: try anyway
        #expect(throws: SpeechModelError.notEnoughSpace(available: 300_000_000)) {
            try ParakeetTranscriber.checkRoomToDownload(available: 300_000_000)
        }
        let message = SpeechService.reason(for: SpeechModelError.notEnoughSpace(available: 300_000_000), downloaded: false)
        #expect(message == "Speech needs about 2 GB free for its one-time 465 MB download, and this Mac has 300 MB. "
                + "Free some space, then retry.")
    }

    // No network, said plainly, whether the error comes straight from URLSession or wrapped by FluidAudio.
    @Test func beingOfflineIsRecognized() {
        #expect(ParakeetTranscriber.isOffline(URLError(.notConnectedToInternet)))
        #expect(ParakeetTranscriber.isOffline(URLError(.timedOut)))
        #expect(!ParakeetTranscriber.isOffline(URLError(.badServerResponse)))
        #expect(!ParakeetTranscriber.isOffline(RecorderError.noMicrophone))
    }

    @Test func recorderErrorsReadAsSentences() {
        for error: RecorderError in [.permissionDenied, .noMicrophone, .couldNotStart("busy"), .microphoneLost] {
            let message = error.localizedDescription
            #expect(message.hasSuffix(".") || message.hasSuffix("busy"), "\(message)")
        }
        #expect(RecorderError.permissionDenied.localizedDescription.contains("System Settings"))
    }
}

// MARK: - Readiness

// A model the test hands out: `load` waits until the test answers, reporting whatever progress it's
// told to meanwhile.
final class FakeModelSource: @unchecked Sendable {
    struct Heard: Sendable, SpeechTranscribing {
        var text: String
        func transcribe(_ samples: [Float]) async throws -> String { samples.isEmpty ? "" : text }
    }

    private let lock = Mutex<State>(State())
    private struct State {
        var loads: [Bool] = []   // `repairing`, per call
        var progress: (@Sendable (SpeechModelProgress) -> Void)?
        var pending: CheckedContinuation<any SpeechTranscribing, any Error>?
    }
    let onDisk: Bool

    init(onDisk: Bool = false) {
        self.onDisk = onDisk
    }

    var source: SpeechModelSource {
        SpeechModelSource(
            load: { repairing, onProgress in
                try await withCheckedThrowingContinuation { continuation in
                    self.lock.withLock { state in
                        state.loads.append(repairing)
                        state.progress = onProgress
                        state.pending = continuation
                    }
                }
            },
            isOnDisk: { [onDisk] in onDisk })
    }

    var loads: [Bool] { lock.withLock { $0.loads } }
    var isLoading: Bool { lock.withLock { $0.pending != nil } }
    func report(_ progress: SpeechModelProgress) { lock.withLock { $0.progress }?(progress) }

    func finish(_ result: Result<any SpeechTranscribing, any Error>) {
        let pending = lock.withLock { state in
            defer { state.pending = nil }
            return state.pending
        }
        pending?.resume(with: result)
    }
}

@MainActor
struct SpeechServiceReadinessTests {
    @Test func preparesWithProgressThenIsReady() async {
        let model = FakeModelSource()
        let service = SpeechService(recordingLimit: 300, model: model.source)
        #expect(service.readiness == .preparing(progress: nil))   // until it's asked, it's on its way

        service.prepare()
        await waitUntil { model.isLoading }
        #expect(model.loads == [false])
        model.report(.downloading(percent: 40))
        await waitUntil { service.readiness == .preparing(progress: 0.4) }
        model.report(.loading)
        await waitUntil { service.readiness == .preparing(progress: nil) }

        service.prepare()   // already preparing: nothing new starts
        #expect(model.loads == [false])

        model.finish(.success(FakeModelSource.Heard(text: "hi")))
        await waitUntil { service.readiness == .ready }
        #expect(!service.isPreparing)

        service.prepare()   // ready: nothing to do
        model.report(.downloading(percent: 90))   // a straggler changes nothing
        try? await Task.sleep(for: .milliseconds(20))
        #expect(service.readiness == .ready)
        #expect(model.loads == [false])
    }

    // A failure says why, and the next attempt (Retry, or the popover opening) may repair the cache.
    @Test func aFailureIsShownAndRetried() async {
        let model = FakeModelSource()
        let service = SpeechService(recordingLimit: 300, model: model.source)
        service.prepare()
        await waitUntil { model.isLoading }
        let offline = URLError(.notConnectedToInternet)
        model.finish(.failure(offline))
        await waitUntil { !service.isPreparing }
        #expect(service.readiness == .unavailable("Speech couldn't download its model: \(offline.localizedDescription)"))

        service.prepare()
        #expect(service.readiness == .preparing(progress: nil))
        await waitUntil { model.isLoading }
        #expect(model.loads == [false, true])
        model.finish(.success(FakeModelSource.Heard(text: "hi")))
        await waitUntil { service.readiness == .ready }
    }

    @Test func aModelOnDiskThatWontLoadSaysSo() async {
        let model = FakeModelSource(onDisk: true)
        let service = SpeechService(recordingLimit: 300, model: model.source)
        service.prepare()
        await waitUntil { model.isLoading }
        model.finish(.failure(RecorderError.couldNotStart("test")))
        await waitUntil { !service.isPreparing }
        guard case .unavailable(let reason?) = service.readiness else {
            Issue.record("expected a reason, got \(service.readiness)")
            return
        }
        #expect(reason.hasPrefix("Speech couldn't load its model: "))
    }

    @Test func recordingNeedsTheModel() async {
        let service = SpeechService(recordingLimit: 300, model: FakeModelSource().source)
        await #expect(throws: SpeechServiceError.self) { try await service.start { _ in } }
    }
}
