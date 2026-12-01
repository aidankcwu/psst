//
//  CapturePillTests.swift
//  psstTests
//

import Testing
@testable import psst

// When the capture shows outside the popover (CapturePill).
struct CapturePillTests {
    static let outside: [CaptureFlow.Phase] = [.recording(level: 0.5, elapsed: 3), .transcribing,
                                               .planning(transcript: "COMP 215 first"), .failed("No API key")]

    @Test(arguments: outside)
    func aCaptureInProgressShowsWhileTheListIsClosed(_ phase: CaptureFlow.Phase) {
        #expect(CapturePill.isShown(for: phase, listIsOpen: false))
        #expect(!CapturePill.isShown(for: phase, listIsOpen: true))   // the list already shows it
    }

    @Test func nothingShowsWhenIdleOrInThePreview() {
        let preview = PlanPreviewModel(transcript: "", note: nil, snapshot: AppState(),
                                       proposed: makeState(session: [makeTask("Read")]), calendar: newYork)
        for phase: CaptureFlow.Phase in [.idle, .previewing(preview)] {
            #expect(!CapturePill.isShown(for: phase, listIsOpen: false))
            #expect(!CapturePill.isShown(for: phase, listIsOpen: true))
        }
    }
}
