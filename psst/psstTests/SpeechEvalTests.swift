//
//  SpeechEvalTests.swift
//  psstTests
//
//  Real speech, end to end (DESIGN §8, §10). macOS `say` speaks §1's sentences to files, and each
//  goes the way a recording goes: tap-sized buffers into a RecordingTake, the one-pass conversion to
//  16 kHz, then Parakeet v2. The transcript has to contain what was said. Opt-in, because the first
//  run downloads the ~465 MB model (into ~/Library/Application Support/FluidAudio/Models/, where the
//  app keeps it too) and takes a while:
//
//    TEST_RUNNER_PSST_SPEECH_EVAL=1 xcodebuild test-without-building -scheme psst \
//      -destination 'platform=macOS,arch=arm64' -parallel-testing-enabled NO \
//      -only-testing:psstTests/SpeechEvalTests
//
//  The audio goes to a temporary folder, or to TEST_RUNNER_PSST_SPEECH_AUDIO=<folder>. It prints each
//  transcript and the timings (download, load, a second load from disk, conversion, transcription).
//

import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import psst

@Suite(.enabled(if: ProcessInfo.processInfo.environment["PSST_SPEECH_EVAL"] == "1"), .serialized)
struct SpeechEvalTests {
    static let homework = "I need to get started on homework five of COMP two fifteen, which should take like fifteen minutes"

    static var folder: URL {
        if let path = ProcessInfo.processInfo.environment["PSST_SPEECH_AUDIO"]?.trimmedNonEmpty {
            return URL(filePath: path, directoryHint: .isDirectory)
        }
        return FileManager.default.temporaryDirectory.appending(path: "psst-speech", directoryHint: .isDirectory)
    }

    // A file `say` writes, and the words the transcript must contain (each entry: any of these).
    struct Clip {
        var name: String
        var text: String
        var sayOptions: [String]
        var mustHear: [[String]]
    }

    static let homeworkWords = [["homework"], ["five", "5"], ["comp"], ["two fifteen", "215"],
                                ["fifteen minutes", "15 minutes"]]

    static let clips = [
        Clip(name: "homework-22k.aiff", text: homework, sayOptions: [],   // say's own format: 22.05 kHz, 16-bit
             mustHear: homeworkWords),
        Clip(name: "homework-48k.wav", text: homework,                    // like a built-in microphone
             sayOptions: ["--file-format=WAVE", "--data-format=LEF32@48000"], mustHear: homeworkWords),
        Clip(name: "homework-44k-stereo.wav", text: homework,             // two channels, mixed to mono
             sayOptions: ["--file-format=WAVE", "--data-format=LEI16@44100", "--channels=2"], mustHear: homeworkWords),
        // §1's whole first recording, ~50 s: past Parakeet's 15 s window, so it's transcribed in chunks.
        // The course code may come out as "COM 215" (seen with the synthetic voice); the planner still
        // reads that as COMP 215, so either spelling passes.
        Clip(name: "scenario-48k.wav", text: PlannerEvalTests.transcripts[0],
             sayOptions: ["--file-format=WAVE", "--data-format=LEF32@48000"],
             mustHear: [["homework"], ["comp", "com 215"], ["215", "two fifteen"], ["repository"], ["video"], ["duolingo"],
                        ["startup"], ["website"], ["accountability"]]),
    ]

    @Test func parakeetHearsWhatWasSaid() async throws {
        let folder = Self.folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        // The model: downloaded if it isn't on this Mac yet, then loaded.
        let wasOnDisk = ParakeetTranscriber.isDownloaded
        let started = ContinuousClock.now
        let lastDownloadReport = Mutex<ContinuousClock.Instant?>(nil)
        let percents = Mutex<[Int]>([])
        let transcriber = try await ParakeetTranscriber.load { progress in
            if case .downloading(let percent) = progress {
                lastDownloadReport.withLock { $0 = .now }
                percents.withLock { $0.append(percent) }
            }
        }
        let loaded = ContinuousClock.now
        let downloadEnded = lastDownloadReport.withLock { $0 }
        #expect(ParakeetTranscriber.isDownloaded)
        var timings = ["model on disk before: \(wasOnDisk)"]
        if let downloadEnded {
            let seen = percents.withLock { $0 }
            timings.append("download: \(Self.seconds(downloadEnded - started)) (\(seen.count) updates, \(seen.first ?? -1)%→\(seen.last ?? -1)%)")
            timings.append("load after download: \(Self.seconds(loaded - downloadEnded))")
            #expect(seen == seen.sorted())   // the percentage never goes backwards
        } else {
            timings.append("load (cold, from disk): \(Self.seconds(loaded - started))")
        }

        // What every later launch costs: loading again from disk, offline.
        let reloadStarted = ContinuousClock.now
        _ = try await ParakeetTranscriber.load()
        timings.append("load (warm, from disk): \(Self.seconds(ContinuousClock.now - reloadStarted))")

        var report: [String] = []
        for clip in Self.clips {
            let url = folder.appending(path: clip.name)
            try Self.speak(clip.text, to: url, options: clip.sayOptions)
            let audio = try Self.record(url)

            let converting = ContinuousClock.now
            let samples = try await audio.resampled(to: ParakeetTranscriber.sampleRate)
            let transcribing = ContinuousClock.now
            let transcript = try await transcriber.transcribe(samples)
            let done = ContinuousClock.now

            let line = """
                \(clip.name): \(String(format: "%.1f", audio.duration)) s at \
                \(audio.segments.map { "\(Int($0.sampleRate)) Hz" }.joined(separator: ", ")); \
                convert \(Self.seconds(transcribing - converting)), transcribe \(Self.seconds(done - transcribing))
                  "\(transcript)"
                """
            report.append(line)

            let heard = Self.normalized(transcript)
            for options in clip.mustHear {
                #expect(options.contains { heard.contains($0) }, "\(clip.name): expected one of \(options) in “\(transcript)”")
            }
            #expect(abs(Double(samples.count) / ParakeetTranscriber.sampleRate - audio.duration) < 0.01)
        }

        let summary = (timings + report).joined(separator: "\n")
        print("Speech eval\n\(summary)")
        Attachment.record(summary, named: "speech-eval.txt")
    }

    // MARK: - Helpers

    static func speak(_ text: String, to url: URL, options: [String]) throws {
        let say = Process()
        say.executableURL = URL(filePath: "/usr/bin/say")
        say.arguments = options + ["-o", url.path, text]
        try say.run()
        say.waitUntilExit()
        try #require(say.terminationStatus == 0, "say failed for \(url.lastPathComponent)")
    }

    // Reads a file the way the microphone delivers audio: buffer by buffer into a take, as the tap does.
    static func record(_ url: URL) throws -> RecordedAudio {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let take = RecordingTake(limit: CaptureFlow.maxRecording)
        take.reserve(sampleRate: format.sampleRate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: 4800)
            guard buffer.frameLength > 0 else { break }
            _ = take.append(buffer)
        }
        return take.finish()
    }

    // Lowercase words separated by single spaces, so "COMP-215," matches "comp 215".
    static func normalized(_ text: String) -> String {
        text.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .joined(separator: " ")
    }

    static func seconds(_ duration: Duration) -> String {
        String(format: "%.2f s", duration.seconds)
    }
}
