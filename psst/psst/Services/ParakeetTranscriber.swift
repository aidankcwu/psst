//
//  ParakeetTranscriber.swift
//  psst
//

import Foundation
import FluidAudio
import Synchronization
import os

// Parakeet TDT v2 (English) through FluidAudio 0.17.7 (DESIGN §8): getting the model onto this Mac
// and into memory, then turning 16 kHz mono samples into text. Everything FluidAudio-specific about
// speech is here, so the rest of psst sees only samples in and text out.
//
// The model is ~465 MB, downloaded once from Hugging Face into
// ~/Library/Application Support/FluidAudio/Models/parakeet-tdt-0.6b-v2/. FluidAudio's
// default model is v3, so every call names `.v2`.
nonisolated final class ParakeetTranscriber: Sendable {
    static let version = AsrModelVersion.v2
    static let sampleRate: Double = 16_000   // what Parakeet listens to: mono Float32 at this rate
    // Parakeet refuses clips under 0.3 s (4,800 samples) with an error; psst treats them as nothing said.
    static let minimumSamples = ASRConstants.minimumRequiredSamples(forSampleRate: 16_000)

    private let asr: AsrManager

    private init(asr: AsrManager) {
        self.asr = asr
    }

    static var cacheDirectory: URL { AsrModels.defaultCacheDirectory(for: version) }
    static var isDownloaded: Bool { AsrModels.modelsExist(at: cacheDirectory, version: version) }

    // Free space a download needs: the 464 MB model, Core ML's compiled copy, and headroom. On a nearly
    // full disk, writes start failing while `df` still shows more than a gigabyte free (seen on the
    // dev Mac: the download died at ~1.4 GB "free"), and running out mid-download leaves a half-written
    // cache and an error about a missing ".partial" file. So it's checked first, generously.
    static let spaceNeeded: Int64 = 2_000_000_000

    static func checkRoomToDownload(available: Int64?) throws {
        guard let available, available < spaceNeeded else { return }   // unknown: try anyway
        throw SpeechModelError.notEnoughSpace(available: available)
    }

    // Free space on the volume the model goes to (the home folder's), as `df` counts it.
    static var availableSpace: Int64? {
        let values = try? FileManager.default.homeDirectoryForCurrentUser
            .resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    // Loads the model, downloading it first if it isn't on this Mac.
    // - On disk already: loaded with FluidAudio offline, so a launch never touches the network.
    //   (Online, FluidAudio deletes and re-downloads a model that fails to load.)
    // - Not on disk, or `repairing` after a failed attempt: online. The download reports progress;
    //   loading doesn't, and a cached model that won't load is fetched again.
    // `onProgress` is called on FluidAudio's threads, only when what it says changes.
    @concurrent
    static func load(repairing: Bool = false,
                     onProgress: @escaping @Sendable (SpeechModelProgress) -> Void = { _ in }) async throws
        -> ParakeetTranscriber {
        let directory = cacheDirectory
        let relay = ProgressRelay(onProgress)
        let models: AsrModels
        if !repairing, isDownloaded {
            ModelHub.offlineMode = true
            relay.report(.loading)
            models = try await AsrModels.load(from: directory, version: version)
        } else {
            if !isDownloaded { try checkRoomToDownload(available: availableSpace) }
            ModelHub.offlineMode = false
            let handler: ProgressHandler = { relay.report(SpeechModelProgress($0)) }
            do {
                try await AsrModels.download(to: directory, version: version, progressHandler: handler)
                relay.report(.loading)
                models = try await AsrModels.load(from: directory, version: version, progressHandler: handler)
            } catch {
                throw isOffline(error) ? SpeechModelError.offline : error
            }
            ModelHub.offlineMode = true   // it's on disk now
        }
        return ParakeetTranscriber(asr: AsrManager(config: .default, models: models))
    }

    // Whether a failure was the network not being there, directly or inside FluidAudio's download error.
    static func isOffline(_ error: any Error) -> Bool {
        if case DownloadError.downloadFailed(_, let underlying) = error { return isOffline(underlying) }
        guard let error = error as? URLError else { return false }
        return [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
                .dnsLookupFailed, .timedOut, .dataNotAllowed, .internationalRoamingOff].contains(error.code)
    }

    // Whether Parakeet will listen to a clip this long at all.
    static func canTranscribe(sampleCount: Int) -> Bool {
        sampleCount >= minimumSamples
    }

    // What was said in `samples` (16 kHz mono), trimmed; "" for a clip under 0.3 s.
    @concurrent
    func transcribe(_ samples: [Float]) async throws -> String {
        guard Self.canTranscribe(sampleCount: samples.count) else { return "" }
        // A fresh decoder state per recording, so nothing carries over from the last one.
        var state = try TdtDecoderState(decoderLayers: await asr.decoderLayerCount)
        let result = try await asr.transcribe(samples, decoderState: &state)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// Why the model couldn't get ready, when psst can say it better than the underlying error. Each reads
// as the popover's whole message.
nonisolated enum SpeechModelError: LocalizedError, Equatable {
    case notEnoughSpace(available: Int64)
    case offline

    var errorDescription: String? {
        switch self {
        case .notEnoughSpace(let available):
            "Speech needs about 2 GB free for its one-time 465 MB download, and this Mac has \(ByteCountFormatter.string(fromByteCount: available, countStyle: .file)). Free some space, then retry."
        case .offline:
            "Speech needs the internet once, to download its model (465 MB). Check the connection, then retry."
        }
    }
}

// How getting the model ready is going, as the popover can say it.
nonisolated enum SpeechModelProgress: Equatable, Sendable {
    case downloading(percent: Int)   // the one-time download, 0…100
    case loading                     // listing, compiling, loading into memory: no fraction worth showing

    // FluidAudio reports each step of a load as 0…0.5 for downloading and 0.5…1 for compiling, and a
    // step whose files are already on disk as "downloading 0 of 0 files" at 0.5. Only a real
    // download, with files to fetch, has a fraction worth showing: its 0…0.5, as 0…100%.
    init(reported fraction: Double, filesToDownload: Int?) {
        if let filesToDownload, filesToDownload > 0 {
            self = .downloading(percent: Int((fraction / 0.5 * 100).rounded(.down)).clamped(to: 0...100))
        } else {
            self = .loading
        }
    }

    init(_ progress: DownloadProgress) {
        if case .downloading(_, let totalFiles) = progress.phase {
            self.init(reported: progress.fractionCompleted, filesToDownload: totalFiles)
        } else {
            self.init(reported: progress.fractionCompleted, filesToDownload: nil)
        }
    }

    var readiness: SpeechReadiness {
        switch self {
        case .downloading(let percent): .preparing(progress: Double(percent) / 100)
        case .loading: .preparing(progress: nil)
        }
    }
}

// Passes progress on only when it changes. FluidAudio calls back for every chunk it writes, hundreds
// of times a second on a fast connection; the popover needs at most one update per percent. It
// passes it on under the lock, so updates leave in the order they happened.
nonisolated final class ProgressRelay: Sendable {
    private let last = Mutex<SpeechModelProgress?>(nil)
    private let forward: @Sendable (SpeechModelProgress) -> Void

    init(_ forward: @escaping @Sendable (SpeechModelProgress) -> Void) {
        self.forward = forward
    }

    func report(_ progress: SpeechModelProgress) {
        last.withLock { last in
            guard last != progress else { return }
            last = progress
            forward(progress)
        }
    }
}
