//
//  BlockFlow.swift
//  psst
//

import Foundation
import Observation
import os

// Asking to get past a block (DESIGN §7.6): you say or type why, Claude decides (AccessJudging), and
// the answer is applied. Time on the site goes in the log, and the block lifts at the next look; a
// break starts at once; a no stays on the screen with its reason, and goes in the log too, so asking
// again the same way gets the same answer.
@Observable
final class BlockFlow {
    enum Phase: Equatable {
        case idle
        case listening(level: Double, elapsed: TimeInterval)
        case thinking(said: String)
        case answered(String, granted: Bool)
        case failed(String)
    }

    private(set) var phase: Phase = .idle

    @ObservationIgnored private let store: AppStore
    @ObservationIgnored private let focus: FocusMonitor
    @ObservationIgnored private let judge: any AccessJudging
    @ObservationIgnored private let speech: (any SpeechCapturing)?
    @ObservationIgnored private let clock: () -> Date

    static let recentHours: TimeInterval = 4   // how far back Claude reads what you've been given

    init(store: AppStore, focus: FocusMonitor, judge: any AccessJudging, speech: (any SpeechCapturing)?,
         clock: @escaping () -> Date = { .now }) {
        self.store = store
        self.focus = focus
        self.judge = judge
        self.speech = speech
        self.clock = clock
    }

    var canSpeak: Bool { speech?.readiness == .ready }

    var isBusy: Bool {
        switch phase {
        case .listening, .thinking: true
        case .idle, .answered, .failed: false
        }
    }

    // A different block (or none): start fresh.
    func reset() {
        if case .listening = phase { speech?.cancel() }
        phase = .idle
    }

    // MARK: - Speaking

    func listen() async {
        guard let speech, canSpeak, !isBusy else { return }
        phase = .listening(level: 0, elapsed: 0)
        do {
            try await speech.start { [weak self] meter in
                guard let self, case .listening = phase else { return }
                phase = .listening(level: meter.level.clamped(to: 0...1), elapsed: meter.elapsed)
                if meter.isFinal { Task { await self.stopListening() } }
            }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func stopListening() async {
        guard let speech, case .listening = phase else { return }
        phase = .thinking(said: "")
        do {
            let said = try await speech.stop()
            await ask(said)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    // MARK: - Asking

    func ask(_ text: String) async {
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty else {
            phase = .failed("Didn't catch that. Say why you need it, or type it.")
            return
        }
        guard let block = focus.block, let task = store.state.commitments[block.taskID] else {
            phase = .idle
            return
        }
        phase = .thinking(said: said)
        let now = clock()
        let state = store.state
        let request = AccessRequest(task: task, site: block.site, pageTitle: block.pageTitle, reason: block.reason,
                                    said: said, now: now,
                                    log: state.focusLog(since: now.addingTimeInterval(-Self.recentHours * 3600)),
                                    taskTitles: state.commitments.mapValues(\.title))
        do {
            let decision = try await judge.decide(request)
            apply(decision, to: block, said: said, now: clock())
        } catch {
            Log.focus.error("Asking for access failed: \(error.localizedDescription, privacy: .public)")
            phase = .failed("Couldn't reach Claude: \(error.localizedDescription)")
        }
    }

    private func apply(_ decision: AccessDecision, to block: BlockContent, said: String, now: Date) {
        Log.focus.info("Access: \(decision.decision.rawValue, privacy: .public), \(decision.minutes ?? 0) min")
        switch decision.decision {
        case .access:
            store.logFocus(FocusLogEntry(kind: .access, at: now, taskID: block.taskID, site: block.site,
                                         minutes: decision.minutes, purpose: decision.purpose, said: said))
            phase = .answered(decision.message, granted: true)
            focus.refresh()
        case .rest:
            phase = .answered(decision.message, granted: true)
            focus.takeBreak(minutes: decision.minutes ?? 10, said: said, now: now)
        case .no:
            store.logFocus(FocusLogEntry(kind: .denied, at: now, taskID: block.taskID, site: block.site, said: said))
            phase = .answered(decision.message, granted: false)
        }
    }
}
