//
//  NudgePromptTests.swift
//  psstTests
//

import Foundation
import Testing
@testable import psst

// What each nudge asks (DESIGN §6.3): one "yes", one likeliest "no", and at most four rows under
// More…, never repeating a button, each with its default built in.
struct NudgePromptTests {
    let essay = makeTask("Essay", status: .active, estimate: minutes(30), activeTime: minutes(10))
    let reading = makeTask("Reading")

    func prompt(_ kind: Nudge.Kind, _ state: AppState, distraction: String? = nil) -> NudgePrompt {
        NudgeRules.prompt(for: Nudge(kind: kind, subjectID: essay.id, question: ""), in: state, distraction: distraction)
    }

    func labels(_ prompt: NudgePrompt) -> [String] { prompt.more.map(\.label) }

    @Test func offTaskAsksIfYoureBackToIt() {
        let drift = prompt(.drift, makeState(session: [essay, reading]), distraction: "YouTube")
        #expect(drift.yes == .backToIt)
        #expect(drift.no == .forThisTask)
        #expect(labels(drift) == ["Take a break", "I'm on another task", "Block YouTube for tasks like this",
                                  "Done with it", "Move it"])
        #expect(drift.close == .backToIt, "✕ is \"not now\": ask again after another stretch off task")
        #expect(drift.more[1].list == [NudgeAnswer(choice: .switchTo(reading.id), label: "Reading")])
    }

    // Nothing on screen to allow, and nothing else in the session: a break is the likeliest no.
    @Test func withNothingToAllowABreakIsTheOtherAnswer() {
        let drift = prompt(.drift, makeState(session: [essay]))
        #expect(drift.no == .takeABreak)
        #expect(labels(drift) == ["Done with it", "Move it"])
    }

    @Test func overTimeAndOffTaskAsksToMoveOn() {
        let derail = prompt(.derail, makeState(session: [essay, reading]), distraction: "Reddit")
        #expect(derail.yes == NudgeAnswer(choice: .done, label: "Done, start next"))
        #expect(derail.no == .moreTime(15))
        #expect(labels(derail) == ["Back to it", "Take a break", "I'm on another task",
                                   "Block Reddit for tasks like this", "Move it"])
        #expect(derail.close == .backToIt)

        #expect(prompt(.derail, makeState(session: [essay])).yes.label == "Done")
    }

    @Test func overTimeOfferedMoreTimeFirst() {
        let overdue = prompt(.overdue, makeState(session: [essay]))
        #expect(overdue.yes == .moreTime(15))
        #expect(overdue.no == .iAmDone)
        #expect(labels(overdue) == ["Another amount", "Take a break", "Move it"])
        #expect(overdue.close == .dismiss)
    }

    @Test func rowsHaveTheirDefaultsBuiltIn() {
        #expect(NudgeRow.takeABreak.detail == "10 min")
        #expect(NudgeRow.takeABreak.answer?.choice == .takeBreak(minutes: 10))
        #expect(NudgeRow.takeABreak.alternatives.map(\.label) == ["5 min", "15 min"])
        #expect(NudgeRow.moveIt.detail == "Later")
        #expect(NudgeRow.moveIt.alternatives.map(\.choice) == [.tomorrow])
        #expect(NudgeRow.doneWithIt.detail == nil, "its label says it")
    }

    // However it's built, More… never repeats a button and never runs past four rows.
    @Test func moreIsShortAndNeverRepeatsAButton() {
        let crowded = NudgePrompt(yes: .backToIt, no: .takeABreak,
                                  more: [.backToIt, .takeABreak, .doneWithIt, .moveIt, .anotherAmount, nil, .backToIt])
        #expect(labels(crowded) == ["Done with it", "Move it", "Another amount"])
        let long = NudgePrompt(yes: .gotIt, more: [.backToIt, .takeABreak, .doneWithIt, .moveIt, .anotherAmount,
                                                   .blockForSimilar("reddit.com")])
        #expect(long.more.count == NudgePrompt.maxMore)
    }

    @Test func notificationsCarryTheirTwoAnswers() {
        #expect(NudgeRules.notificationAnswers(for: .checkIn) == [.moreTime(15), .iAmDone])
        #expect(prompt(.checkIn, makeState(session: [essay])).yes == .moreTime(15))
        #expect(NudgeRules.notificationAnswers(for: .reminder).map(\.choice) == [.done, .snooze(minutes: 15)])
    }

    @Test func choicesSurviveANotificationButton() {
        let all: [NudgeChoice] = [.backToIt, .allowScreen, .takeBreak(minutes: 10), .switchTo(UUID()), .done,
                                  .moreTime(minutes: 15), .later, .tomorrow, .snooze(minutes: 15), .dismiss,
                                  .blockForSimilar]
        for choice in all {
            #expect(NudgeChoice(identifier: choice.identifier) == choice, "\(choice.identifier)")
        }
        #expect(NudgeChoice(identifier: "moreTime") == nil)
        #expect(NudgeChoice(identifier: "switchTo:nope") == nil)
    }
}
