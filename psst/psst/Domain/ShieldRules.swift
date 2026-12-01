//
//  ShieldRules.swift
//  psst
//

import Foundation

// When the strict-mode shield covers the screen, and what it asks (DESIGN §7.3). Pure.
//
// The shield isn't a Nudge: nudges fire once per task and are remembered in `firedNudges`, while the
// shield comes back every time you stay off task. On a strict task it's the only answer to being off
// task: NudgeRules gives drift and derail to relaxed tasks only. Its quiet after an answer is the
// same as the pop-ups' (OffTaskQuiet).
nonisolated enum ShieldRules {
    // Due on a strict task once you've been off it for the grace period, counted from your last
    // answer, and never during a break.
    static func isDue(strict: Bool, streak: TimeInterval, quiet: OffTaskQuiet, grace: TimeInterval, now: Date) -> Bool {
        strict && streak > 0 && !quiet.isOnBreak(now: now) && quiet.offTask(sinceAnswer: streak) >= grace
    }

    // The pop-ups' pattern on a full screen: "Back to it" first; "It's for this task" when there's a
    // screen to allow, otherwise a break; More… for a break or another task.
    static func prompt(allowEntry: String?, otherTasks: [NudgeAnswer]) -> NudgePrompt {
        let others = otherTasks.isEmpty ? nil
            : NudgeRow(icon: "arrow.left.arrow.right", label: "I'm on another task", list: otherTasks)
        return NudgePrompt(yes: .backToIt, no: allowEntry != nil ? .forThisTask : .takeABreak,
                           more: [.takeABreak, others, .blockForSimilar(allowEntry)], close: .backToIt)
    }
}
