//
//  CaptureFlowTests.swift
//  psstTests
//

import Foundation
import Testing
@testable import psst

// Answers with a fixed edit, or one built from the context it was given.
struct FakePlanner: PlannerService {
    var answer: @Sendable (PlannerContext) throws -> PlanEdit

    init(_ result: Result<PlanEdit, PlannerError>) {
        answer = { _ in try result.get() }
    }

    init(answer: @escaping @Sendable (PlannerContext) throws -> PlanEdit) {
        self.answer = answer
    }

    func plan(transcript: String, context: PlannerContext) async throws -> PlanEdit {
        try answer(context)
    }
}

@MainActor
final class RecordingPresenter: CapturePresenting {
    var previewsShown = 0
    var previewsHidden = 0
    var undosShown: [UndoOffer] = []
    var undosHidden = 0

    func showPreview(for flow: CaptureFlow) { previewsShown += 1 }
    func hidePreview() { previewsHidden += 1 }
    func showUndo(_ offer: UndoOffer, for flow: CaptureFlow) { undosShown.append(offer) }
    func hideUndo() { undosHidden += 1 }
}

@MainActor
struct CaptureFlowTests {
    let first = makeTask("First", status: .active, estimate: minutes(20))
    let second = makeTask("Second")

    func makeFlow(_ planner: FakePlanner, undoFor duration: Duration = .seconds(10))
        -> (flow: CaptureFlow, store: AppStore, presenter: RecordingPresenter) {
        let store = AppStore(persistence: InMemoryPersistence(makeState(session: [first, second], endsAt: now + minutes(60))))
        let presenter = RecordingPresenter()
        let flow = CaptureFlow(store: store, planner: planner, presenter: presenter, calendar: utc,
                               undoDuration: duration, clock: { now })
        return (flow, store, presenter)
    }

    var moveSecondToLater: PlanEdit {
        PlanEdit(operations: [.update(second.id, placement: .later)])
    }

    @Test func aSmallEditAppliesAtOnceWithAnUndo() async throws {
        let (flow, store, presenter) = makeFlow(FakePlanner(.success(moveSecondToLater)))
        await flow.submit("leave Second for later")

        guard case .idle = flow.phase else { Issue.record("expected idle, got \(flow.phase)"); return }
        #expect(store.state.later.map(\.id) == [second.id])
        #expect(flow.undoOffer?.summary == "Moved *Second* to Later")
        #expect(presenter.undosShown.count == 1)
        #expect(store.canUndoPlanEdit)

        store.addActiveTime(minutes(1))
        flow.undo()
        #expect(store.state.sessionTasks.map(\.id) == [first.id, second.id])
        #expect(store.state.commitments[first.id]?.activeTime == minutes(1))
        #expect(flow.undoOffer == nil)
        #expect(presenter.undosHidden == 1)
        #expect(!store.canUndoPlanEdit)
    }

    @Test func theUndoGoesAwayOnItsOwn() async throws {
        let (flow, store, presenter) = makeFlow(FakePlanner(.success(moveSecondToLater)), undoFor: .milliseconds(50))
        await flow.submit("leave Second for later")
        #expect(flow.undoOffer != nil)

        let deadline = ContinuousClock.now + .seconds(5)
        while flow.undoOffer != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(flow.undoOffer == nil)
        #expect(presenter.undosHidden == 1)
        #expect(!store.canUndoPlanEdit)
        #expect(store.state.later.map(\.id) == [second.id])   // the edit stays
    }

    @Test func aBigEditOpensThePreviewAndAppliesOnYes() async throws {
        let (flow, store, presenter) = makeFlow(FakePlanner(.success(PlanEdit(operations: [.add("new-1", "Third")]))))
        let before = store.state
        await flow.submit("also add a third thing")

        guard case .previewing(let preview) = flow.phase else { Issue.record("expected a preview, got \(flow.phase)"); return }
        #expect(store.state == before)   // nothing applies until you say yes
        #expect(presenter.previewsShown == 1)
        #expect(preview.transcript == "also add a third thing")
        let third = try #require(preview.diff.added.first)
        #expect(preview.badge(for: third) == .new)

        preview.setTitle(third, "Third, edited")
        store.addActiveTime(minutes(1))   // the tick keeps going under the preview
        flow.confirmPreview()

        #expect(store.state.sessionTasks.map(\.title) == ["First", "Second", "Third, edited"])
        #expect(store.state.commitments[first.id]?.activeTime == minutes(1))
        #expect(presenter.previewsHidden == 1)
        #expect(!store.canUndoPlanEdit)
        guard case .idle = flow.phase else { Issue.record("expected idle"); return }
    }

    @Test func cancellingThePreviewChangesNothing() async {
        let (flow, store, presenter) = makeFlow(FakePlanner(.success(PlanEdit(operations: [.add("new-1", "Third")]))))
        let before = store.state
        await flow.submit("also add a third thing")
        flow.cancelPreview()

        #expect(store.state == before)
        #expect(presenter.previewsHidden == 1)
        guard case .idle = flow.phase else { Issue.record("expected idle"); return }
    }

    @Test func aFailureIsShownUntilDismissed() async {
        let (flow, store, _) = makeFlow(FakePlanner(.failure(.noAPIKey)))
        let before = store.state
        await flow.submit("anything")

        guard case .failed(let message) = flow.phase else { Issue.record("expected failed, got \(flow.phase)"); return }
        #expect(message == PlannerError.noAPIKey.localizedDescription)
        #expect(store.state == before)
        flow.dismissError()
        guard case .idle = flow.phase else { Issue.record("expected idle"); return }
    }

    @Test func anEditThatChangesNothingSaysSo() async {
        var edit = PlanEdit()
        edit.note = "That already fits."
        let (flow, _, presenter) = makeFlow(FakePlanner(.success(edit)))
        await flow.submit("does this fit?")

        guard case .failed(let message) = flow.phase else { Issue.record("expected a message"); return }
        #expect(message == "That already fits.")
        #expect(presenter.previewsShown == 0)
        #expect(presenter.undosShown.isEmpty)
    }

    @Test func thePlannerSeesTheLivePlan() async throws {
        // "I'm done with this one": the planner completes whatever the context says is current.
        let planner = FakePlanner { context in
            let current = try #require(context.state.currentTask)
            #expect(context.now == now)
            return PlanEdit(operations: [PlanEdit.Operation(op: .complete, ref: current.id.uuidString)])
        }
        let (flow, store, _) = makeFlow(planner)
        await flow.submit("done with this one")

        #expect(store.state.commitments[first.id]?.status == .done)
        #expect(store.state.currentTask?.id == second.id)
        #expect(flow.undoOffer?.summary == "Marked *First* done")
    }

    @Test func blankInputIsIgnored() async {
        let (flow, _, _) = makeFlow(FakePlanner(.failure(.emptyResponse)))
        await flow.submit("   \n")
        guard case .idle = flow.phase else { Issue.record("expected idle"); return }
    }
}

@MainActor
struct PlanPreviewModelTests {
    func makePreview() throws -> PlanPreviewModel {
        let (snapshot, proposed) = try Scenario.afterSecond()
        return PlanPreviewModel(transcript: "Leave the UI/UX design stuff for tomorrow…", note: nil,
                                snapshot: snapshot, proposed: proposed, calendar: newYork)
    }

    @Test func badgesFollowTheDiff() throws {
        let preview = try makePreview()
        let state = preview.proposed
        #expect(preview.badge(for: state.id("startup")) == .moved)
        #expect(preview.badge(for: state.id("COMP 215")) == nil)
        #expect(preview.isChanged(.estimate, of: state.id("startup")))
        #expect(preview.movedOut.map(\.title) == ["Consolidate UI/UX inspiration"])
        #expect(preview.addedElsewhere.isEmpty)
    }

    @Test func editsChangeOnlyTheProposal() throws {
        let preview = try makePreview()
        let comp = preview.proposed.id("COMP 215")
        let steps = try #require(preview.proposed.commitments[comp]?.steps)

        preview.toggleStep(comp, step: steps[0].id)
        preview.setStepTitle(comp, step: steps[1].id, "Save the description")
        preview.removeStep(comp, step: steps[3].id)
        let added = preview.addStep(to: comp)
        preview.setEstimate(comp, minutes: 25)
        preview.setDetails(comp, "Due Friday")

        let edited = try #require(preview.proposed.commitments[comp])
        #expect(edited.steps.map(\.title) == ["Clone the repository", "Save the description", "Watch the intro video", ""])
        #expect(edited.steps[0].isDone)
        #expect(edited.steps.last?.id == added)
        #expect(edited.estimate == minutes(25))
        #expect(edited.details == "Due Friday")
        #expect(preview.badge(for: comp) == .changed)
        #expect(preview.snapshot.commitments[comp]?.steps == steps)   // the snapshot never changes

        // Blank sub-items are dropped on the way out.
        #expect(preview.committable().commitments[comp]?.steps.count == 3)
    }

    @Test func onlyProposedTasksCanBeRemoved() throws {
        let (snapshot, _) = try Scenario.afterSecond()
        let proposed = PlanReducer.apply(PlanEdit(operations: [.add("new-1", "Email Sam")]), to: snapshot,
                                         now: Scenario.secondAt, calendar: newYork).state
        let preview = PlanPreviewModel(transcript: "", note: nil, snapshot: snapshot, proposed: proposed, calendar: newYork)
        let email = proposed.id("Email Sam")

        preview.remove(snapshot.id("COMP 215"))
        #expect(preview.proposed.commitments[snapshot.id("COMP 215")] != nil)
        preview.remove(email)
        #expect(preview.proposed.commitments[email] == nil)
        #expect(preview.diff.isEmpty)
        #expect(preview.proposed.invariantViolations.isEmpty)
    }

    @Test func aClearedNameFallsBackOnCommit() throws {
        let preview = try makePreview()
        let comp = preview.proposed.id("COMP 215")
        preview.setTitle(comp, "  ")
        #expect(preview.committable().commitments[comp]?.title == "Start COMP 215 HW5")
    }
}

// MARK: - Voice

// A microphone the test drives: it sends levels when told, and `stop` waits until the test says
// what was heard, so the flow can be looked at mid-way.
@MainActor @Observable
final class FakeSpeech: SpeechCapturing {
    var readiness: SpeechReadiness = .ready
    var startError: PlannerError?
    var holdsStart = false        // `start` waits for `finishStarting`
    private(set) var prepares = 0
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var cancels = 0
    @ObservationIgnored private var meter: (@MainActor (SpeechMeter) -> Void)?
    @ObservationIgnored private var pendingStart: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var pendingStop: CheckedContinuation<String, Never>?

    func prepare() { prepares += 1 }

    func start(meter: @escaping @MainActor (SpeechMeter) -> Void) async throws {
        starts += 1
        if let startError { throw startError }
        if holdsStart { await withCheckedContinuation { pendingStart = $0 } }
        self.meter = meter
    }

    func stop() async throws -> String {
        stops += 1
        meter = nil
        return await withCheckedContinuation { pendingStop = $0 }
    }

    func cancel() {
        cancels += 1
        meter = nil
    }

    func send(level: Double, elapsed: TimeInterval, isFinal: Bool = false) {
        meter?(SpeechMeter(level: level, elapsed: elapsed, isFinal: isFinal))
    }
    func finishStarting() { pendingStart?.resume(); pendingStart = nil }
    func hear(_ transcript: String) { pendingStop?.resume(returning: transcript); pendingStop = nil }
    var isStarting: Bool { pendingStart != nil }
    var isTranscribing: Bool { pendingStop != nil }
}

// Answers only when the test says so.
final class GatedPlanner: PlannerService, @unchecked Sendable {
    private var pending: CheckedContinuation<PlanEdit, Never>?
    private(set) var transcripts: [String] = []

    func plan(transcript: String, context: PlannerContext) async throws -> PlanEdit {
        transcripts.append(transcript)
        return await withCheckedContinuation { pending = $0 }
    }

    var isWaiting: Bool { pending != nil }
    func answer(_ edit: PlanEdit) { pending?.resume(returning: edit); pending = nil }
}

@MainActor
func waitUntil(_ condition: () -> Bool, timeout: Duration = .seconds(2),
               sourceLocation: SourceLocation = #_sourceLocation) async {
    let deadline = ContinuousClock.now + timeout
    while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(2)) }
    #expect(condition(), "timed out", sourceLocation: sourceLocation)
}

extension CaptureFlow.Phase {
    // The phase without its payload, for comparing.
    var name: String {
        switch self {
        case .idle: "idle"
        case .recording: "recording"
        case .transcribing: "transcribing"
        case .planning: "planning"
        case .previewing: "previewing"
        case .failed: "failed"
        }
    }
}

@MainActor
struct CaptureFlowVoiceTests {
    let first = makeTask("First", status: .active, estimate: minutes(20))
    let second = makeTask("Second")

    func makeFlow(speech: FakeSpeech?, planner: any PlannerService = FakePlanner(.failure(.emptyResponse)))
        -> (flow: CaptureFlow, store: AppStore) {
        let store = AppStore(persistence: InMemoryPersistence(makeState(session: [first, second], endsAt: now + minutes(60))))
        let flow = CaptureFlow(store: store, planner: planner, speech: speech, presenter: RecordingPresenter(),
                               calendar: utc, clock: { now })
        return (flow, store)
    }

    @Test func recordStopTranscribePlan() async throws {
        let speech = FakeSpeech()
        let planner = GatedPlanner()
        let (flow, store) = makeFlow(speech: speech, planner: planner)
        #expect(flow.voice == .ready)

        #expect(await flow.startRecording())
        guard case .recording(0, 0) = flow.phase else { Issue.record("expected recording, got \(flow.phase)"); return }
        #expect(flow.isBusy)

        speech.send(level: 0.6, elapsed: 3)
        guard case .recording(let level, let elapsed) = flow.phase else { Issue.record("expected recording"); return }
        #expect(level == 0.6)
        #expect(elapsed == 3)
        speech.send(level: 7, elapsed: 4)   // levels are clamped to 0…1
        guard case .recording(1, 4) = flow.phase else { Issue.record("expected a clamped level, got \(flow.phase)"); return }

        let stopping = Task { await flow.stopRecording() }
        await waitUntil { speech.isTranscribing }
        #expect(flow.phase.name == "transcribing")

        speech.hear("  leave Second for later ")
        await waitUntil { planner.isWaiting }
        guard case .planning(let transcript) = flow.phase else { Issue.record("expected planning, got \(flow.phase)"); return }
        #expect(transcript == "leave Second for later")
        #expect(planner.transcripts == ["leave Second for later"])

        planner.answer(PlanEdit(operations: [.update(second.id, placement: .later)]))
        await stopping.value
        #expect(flow.phase.name == "idle")
        #expect(store.state.later.map(\.id) == [second.id])
        #expect(flow.undoOffer != nil)
        #expect(speech.starts == 1 && speech.stops == 1 && speech.cancels == 0)
    }

    // What you said by voice is what the preview shows as "You said".
    @Test func aBigVoiceEditPreviewsWithWhatWasSaid() async throws {
        let speech = FakeSpeech()
        let planner = GatedPlanner()
        let (flow, _) = makeFlow(speech: speech, planner: planner)
        await flow.startRecording()
        let stopping = Task { await flow.stopRecording() }
        await waitUntil { speech.isTranscribing }
        speech.hear("Also add a third thing. ")
        await waitUntil { planner.isWaiting }
        planner.answer(PlanEdit(operations: [.add("new-1", "Third")]))
        await stopping.value
        guard case .previewing(let preview) = flow.phase else { Issue.record("expected a preview, got \(flow.phase)"); return }
        #expect(preview.transcript == "Also add a third thing.")
    }

    @Test func cancelThrowsTheRecordingAway() async {
        let speech = FakeSpeech()
        let planner = GatedPlanner()
        let (flow, store) = makeFlow(speech: speech, planner: planner)
        let before = store.state

        await flow.startRecording()
        speech.send(level: 0.3, elapsed: 1)
        flow.cancelRecording()
        #expect(flow.phase.name == "idle")
        #expect(speech.cancels == 1)
        #expect(speech.stops == 0)
        speech.send(level: 0.9, elapsed: 2)   // a late level changes nothing
        #expect(flow.phase.name == "idle")
        #expect(planner.transcripts.isEmpty)
        #expect(store.state == before)
    }

    // No speech service (the tests' host): the record button can't record, so the popover offers typing.
    @Test func withoutSpeechTheButtonFallsBackToTyping() async {
        let (flow, _) = makeFlow(speech: nil)
        #expect(flow.voice == .unavailable(nil))
        #expect(flow.voice.hint == "Voice isn't set up yet, so type it for now.")
        #expect(await flow.startRecording() == false)
        #expect(flow.phase.name == "idle")
        await flow.stopRecording()
        flow.cancelRecording()
        #expect(flow.phase.name == "idle")
    }

    @Test func speechStillPreparingDoesNotRecord() async {
        let speech = FakeSpeech()
        speech.readiness = .preparing(progress: 0.4)
        let (flow, _) = makeFlow(speech: speech)
        #expect(await flow.startRecording() == false)
        #expect(speech.starts == 0)
        #expect(flow.phase.name == "idle")
        #expect(flow.voice.hint == "Speech is still getting ready (40%). Type it meanwhile.")

        speech.readiness = .ready
        #expect(await flow.startRecording())
    }

    @Test func aMicrophoneThatWontStartIsShown() async {
        let speech = FakeSpeech()
        speech.startError = .network("No microphone")
        let (flow, _) = makeFlow(speech: speech)
        #expect(await flow.startRecording() == false)
        guard case .failed(let message) = flow.phase else { Issue.record("expected failed, got \(flow.phase)"); return }
        #expect(message.contains("No microphone"))
        flow.dismissError()
        #expect(flow.phase.name == "idle")
    }

    @Test func hearingNothingSaysSo() async {
        let speech = FakeSpeech()
        let planner = GatedPlanner()
        let (flow, _) = makeFlow(speech: speech, planner: planner)
        await flow.startRecording()
        let stopping = Task { await flow.stopRecording() }
        await waitUntil { speech.isTranscribing }
        speech.hear("   ")
        await stopping.value
        guard case .failed(let message) = flow.phase else { Issue.record("expected failed, got \(flow.phase)"); return }
        #expect(message == "Didn't catch anything. Try again, or type it.")
        #expect(planner.transcripts.isEmpty)
    }

    @Test func aLongRecordingStopsItself() async {
        let speech = FakeSpeech()
        let (flow, _) = makeFlow(speech: speech, planner: GatedPlanner())
        await flow.startRecording()
        speech.send(level: 0.2, elapsed: CaptureFlow.maxRecording)
        await waitUntil { speech.isTranscribing }
        #expect(flow.phase.name == "transcribing")
        speech.hear("")
        await waitUntil { flow.phase.name == "failed" }
    }

    // The microphone went away (or the recording reached its limit): the flow stops as if you had,
    // and what was heard up to there is planned.
    @Test func aRecordingThatEndsOnItsOwnStops() async {
        let speech = FakeSpeech()
        let planner = GatedPlanner()
        let (flow, _) = makeFlow(speech: speech, planner: planner)
        await flow.startRecording()
        speech.send(level: 0.4, elapsed: 12)
        #expect(flow.phase.name == "recording")
        speech.send(level: 0, elapsed: 12.5, isFinal: true)
        await waitUntil { speech.isTranscribing }
        #expect(flow.phase.name == "transcribing")
        speech.hear("leave Second for later")
        await waitUntil { planner.isWaiting }
        #expect(planner.transcripts == ["leave Second for later"])
        #expect(speech.stops == 1)
    }

    // Launch, the popover opening and Retry all ask the service to get ready; it decides whether
    // there's anything to do.
    @Test func preparingVoiceGoesToTheService() {
        let speech = FakeSpeech()
        speech.readiness = .unavailable("Speech couldn't download its model: offline")
        let (flow, _) = makeFlow(speech: speech)
        flow.prepareVoice()
        #expect(speech.prepares == 1)
        #expect(flow.voice.hint == "Speech couldn't download its model: offline")

        let (silent, _) = makeFlow(speech: nil)
        silent.prepareVoice()   // nothing to prepare
        #expect(silent.voice == .unavailable(nil))
    }

    // The microphone can take a moment to start; Stop pressed meanwhile waits for it.
    @Test func stopWhileTheMicrophoneStartsWaitsForIt() async {
        let speech = FakeSpeech()
        speech.holdsStart = true
        let (flow, _) = makeFlow(speech: speech, planner: GatedPlanner())

        let starting = Task { await flow.startRecording() }
        await waitUntil { speech.isStarting }
        #expect(flow.phase.name == "recording")
        await flow.stopRecording()
        #expect(speech.stops == 0)   // not before it started

        speech.finishStarting()
        await waitUntil { speech.isTranscribing }
        #expect(flow.phase.name == "transcribing")
        speech.hear("")
        #expect(await starting.value)
    }

    @Test func cancelWhileTheMicrophoneStartsCancelsOnceItHas() async {
        let speech = FakeSpeech()
        speech.holdsStart = true
        let (flow, _) = makeFlow(speech: speech)

        let starting = Task { await flow.startRecording() }
        await waitUntil { speech.isStarting }
        flow.cancelRecording()
        #expect(flow.phase.name == "idle")
        #expect(speech.cancels == 0)
        speech.finishStarting()
        #expect(await starting.value == false)
        #expect(speech.cancels == 1)
    }

    @Test func typingWaitsWhileRecording() async {
        let speech = FakeSpeech()
        let planner = GatedPlanner()
        let (flow, _) = makeFlow(speech: speech, planner: planner)
        await flow.startRecording()
        await flow.submit("typed meanwhile")
        #expect(planner.transcripts.isEmpty)
        #expect(flow.phase.name == "recording")
    }
}
