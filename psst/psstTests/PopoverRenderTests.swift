//
//  PopoverRenderTests.swift
//  psstTests
//

import AppKit
import SwiftUI
import Testing
@testable import psst

// Draws the popover in fixture states to PNGs, to judge layout and hierarchy without clicking the
// menu bar. ImageRenderer can't draw AppKit-backed views, so `drawsStatically` flattens the scroll
// views and shows text fields as text; pickers, steppers and date fields still come out as
// placeholders. Opt-in, since it writes files:
//   TEST_RUNNER_PSST_RENDER=/some/folder xcodebuild test-without-building … -only-testing:psstTests/PopoverRenderTests
// (`1` instead of a folder writes to a temporary one.)
@MainActor
struct PopoverRenderTests {
    nonisolated static var folder: URL? {
        guard let value = ProcessInfo.processInfo.environment["PSST_RENDER"]?.trimmedNonEmpty else { return nil }
        return value == "1" ? FileManager.default.temporaryDirectory.appending(path: "psst-renders") : URL(filePath: value)
    }

    // Wednesday 11 November, 3 PM in New York.
    static let afternoon = date("2026-11-11T20:00:00Z")

    @Test(.enabled(if: folder != nil))
    func renderFixtureStates() async throws {
        let folder = try #require(Self.folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func save(_ name: String, _ view: some View) throws {
            for scheme in [ColorScheme.light, .dark] {
                try render(view, scheme: scheme, to: folder.appending(path: "\(name)-\(scheme == .light ? "light" : "dark").png"))
            }
        }

        // Nothing in the session: the record button, with Today open.
        let parked = Self.parked()
        try save("1-empty", popover(flow(parked), at: Self.afternoon))

        // Recording, from the big button.
        let speech = FakeSpeech()
        let recording = flow(parked, speech: speech)
        await recording.flow.startRecording()
        speech.send(level: 0.6, elapsed: 12)
        try save("2-recording", popover(recording, at: Self.afternoon))
        try save("2b-pill-recording", CapturePillView(capture: recording.flow))   // the popover closed

        // Speech still loading.
        let loading = FakeSpeech()
        loading.readiness = .preparing(progress: 0.4)
        try save("3-preparing", popover(flow(parked, speech: loading), at: Self.afternoon))

        // Speech couldn't get ready: why, and Retry.
        let failed = FakeSpeech()
        failed.readiness = .unavailable(SpeechService.reason(for: SpeechModelError.offline, downloaded: false))
        try save("3b-voice-failed", popover(flow(parked, speech: failed), at: Self.afternoon))

        // Planning what you said.
        let planner = GatedPlanner()
        let planning = flow(parked, planner: planner)
        let submitting = Task { await planning.flow.submit("COMP 215 first, then the UI stuff, and remind me to call mom at 9") }
        await waitUntil { planner.isWaiting }
        try save("4-planning", popover(planning, at: Self.afternoon))
        try save("4b-pill-planning", CapturePillView(capture: planning.flow))
        planner.answer(PlanEdit())
        await submitting.value

        // The acceptance plan: COMP 215 with its sub-items, then times where they're known.
        let (_, plan) = try Scenario.afterSecond()
        var session = plan
        session.add(makeTask("Call mom", placement: .scheduled(.at(date("2026-11-11T14:00:00Z")))), now: Scenario.secondAt)
        session.add(makeTask("Read SICP", placement: .later), now: Scenario.secondAt)
        let workingAt = Scenario.secondAt + minutes(2)
        try save("5-session", popover(flow(session), at: workingAt))

        // Its details.
        let comp = session.id("COMP 215")
        try save("6-detail", popover(flow(session), at: workingAt, open: comp))
        try save("7-detail-plain", popover(flow(session), at: workingAt, open: session.id("Duolingo")))

        // A long session, recording a change from the input bar.
        var long = AppState()
        for index in 1...12 {
            long.add(makeTask("Task number \(index)" + (index == 3 ? " with a much longer name that wraps onto a second line" : ""),
                              estimate: index <= 4 ? minutes(15) : nil), now: Self.afternoon)
        }
        long.autoStart(now: Self.afternoon)
        let barSpeech = FakeSpeech()
        let barRecording = flow(long, speech: barSpeech)
        await barRecording.flow.startRecording()
        barSpeech.send(level: 0.4, elapsed: 4)
        try save("8-long-recording", popover(barRecording, at: Self.afternoon))

        // The Scheduled group open: reminders and day items under their days.
        let open = flow(parked)
        try save("10-scheduled", ScheduledSection(store: open.store, now: Self.afternoon, initiallyOpen: .scheduled)
            .frame(width: Theme.popoverWidth))

        // A failure, under the input bar.
        let failing = flow(session, planner: FakePlanner(.failure(.noAPIKey)))
        await failing.flow.submit("anything")
        try save("9-failed", popover(failing, at: workingAt))
        try save("9b-pill-failed", CapturePillView(capture: failing.flow))

        // The off-task pop-ups (DESIGN §6.3), with their real wording: off task, its More…, which
        // task, over time and off task, over time.
        let homework = makeTask("COMP 215 HW5", status: .active, estimate: minutes(15), activeTime: minutes(6))
        let nudging = makeState(session: [homework, makeTask("Plan startup product"), makeTask("Duolingo")])
        func nudge(_ kind: Nudge.Kind, _ state: AppState, offTask: TimeInterval, on distraction: String?) throws -> (Nudge, NudgePrompt) {
            let nudge = try #require(NudgeRules.due(in: state, now: Self.afternoon, offTaskFor: offTask, distraction: distraction)
                .first { $0.kind == kind })
            let prompt = NudgeRules.prompt(for: nudge, in: state, distraction: distraction)
            return (nudge, prompt)
        }
        let (drift, driftPrompt) = try nudge(.drift, nudging, offTask: minutes(6), on: "YouTube")
        try save("11-nudge-off-task", NudgePanelView(nudge: drift, prompt: driftPrompt, onChoice: { _ in }))
        try save("11b-nudge-more", NudgePanelView(nudge: drift, prompt: driftPrompt, startingAt: .more, onChoice: { _ in }))
        let tasksRow = try #require(driftPrompt.more.first { !$0.list.isEmpty })
        try save("11c-nudge-which-task", NudgePanelView(nudge: drift, prompt: driftPrompt, startingAt: .list(tasksRow),
                                                        onChoice: { _ in }))
        var late = nudging
        late.commitments[homework.id]?.activeTime = minutes(25)
        let (derail, derailPrompt) = try nudge(.derail, late, offTask: minutes(6), on: "Reddit")
        try save("12-nudge-derail", NudgePanelView(nudge: derail, prompt: derailPrompt, onChoice: { _ in }))
        let (overdue, overduePrompt) = try nudge(.overdue, late, offTask: 0, on: nil)
        try save("13-nudge-overdue", NudgePanelView(nudge: overdue, prompt: overduePrompt, onChoice: { _ in }))

        // The shield's card, in the same shape.
        let shield = ShieldContent(taskTitle: "Research personal AI", scope: "personal AI", distraction: "youtube.com",
                                   allowEntry: "youtube.com", otherTasks: [NudgeAnswer(choice: .switchTo(UUID()), label: "Duolingo")])
        try save("14-shield", NudgePromptView(fact: "You're on youtube.com", question: "Back to Research personal AI?",
                                              note: "On task means: personal AI", prompt: shield.prompt, style: .shield,
                                              onChoice: { _ in })
            .padding(40).frame(width: 560))

        // The floating button: the current task with its progress, over time, nothing in progress, recording.
        let look = FloatingButtonLook()
        func button(_ parts: (store: AppStore, flow: CaptureFlow)) -> some View {
            let size = FloatingButton.size(for: FloatingButton.face(state: parts.store.state, phase: parts.flow.phase))
            return FloatingButtonView(store: parts.store, capture: parts.flow, look: look)
                .frame(width: size.width, height: size.height).padding(8)
        }
        try save("15-button-task", button(flow(nudging)))
        try save("15b-button-over", button(flow(late)))
        let wordy = makeState(session: [makeTask("Plan hardware stuff for my startup and figure out what to order for a first prototype",
                                                 status: .active)])
        try save("15e-button-long-title", button(flow(wordy)))
        try save("15c-button-idle", button(flow(parked)))
        try save("15d-button-recording", button(recording))
    }

    // MARK: - Fixtures

    // No session: two day items for today, one tomorrow, a reminder tonight, and something for Later.
    static func parked() -> AppState {
        let today = newYork.startOfDay(for: afternoon)
        return makeState(others: [
            makeTask("Consolidate UI/UX inspiration", placement: .scheduled(.day(today))),
            makeTask("Do Duolingo", placement: .scheduled(.day(today - 86_400))),
            makeTask("Plan new startup product", placement: .scheduled(.day(newYork.day(byAdding: 1, to: today)))),
            makeTask("Call mom", placement: .scheduled(.at(afternoon + minutes(360)))),
            makeTask("Look into running shoes", placement: .later),
        ])
    }

    func flow(_ state: AppState, speech: FakeSpeech? = nil, planner: any PlannerService = FakePlanner(.failure(.emptyResponse)))
        -> (store: AppStore, flow: CaptureFlow) {
        let store = AppStore(persistence: InMemoryPersistence(state))
        return (store, CaptureFlow(store: store, planner: planner, speech: speech, calendar: newYork))
    }

    func popover(_ parts: (store: AppStore, flow: CaptureFlow), at time: Date, open: UUID? = nil) -> some View {
        PopoverContent(store: parts.store, capture: parts.flow, now: time, openTask: open)
    }

    func render(_ view: some View, scheme: ColorScheme, to url: URL) throws {
        let content = view
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.drawsStatically, true)
            .environment(\.calendar, newYork)
            .environment(\.timeZone, newYork.timeZone)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        renderer.proposedSize = ProposedViewSize(width: Theme.popoverWidth, height: nil)
        let image = try #require(renderer.cgImage, "nothing rendered for \(url.lastPathComponent)")
        let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try png.write(to: url)
    }
}
