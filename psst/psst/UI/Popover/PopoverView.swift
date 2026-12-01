//
//  PopoverView.swift
//  psst
//

import AppKit
import SwiftUI

// The menu bar popover (DESIGN §6.1). It shows one of three things: a task's details, the
// session, or, with nothing in the session, the big record button. Every change goes through the
// store or the capture flow; the views only hold what's on screen (which task is open, what's typed).
struct PopoverView: View {
    let store: AppStore
    let capture: CaptureFlow
    var onOpenChange: (Bool) -> Void = { _ in }   // as the popover opens and closes

    var body: some View {
        // Times, elapsed minutes and "Today" move with the clock even when nothing else changes.
        TimelineView(.everyMinute) { context in
            PopoverContent(store: store, capture: capture, now: context.date)
        }
        .onAppear(perform: capture.prepareVoice)   // if speech failed to get ready, try again
        .background(WindowVisibilityReader { open in
            // An error you've seen goes when you close the popover, so it doesn't follow you out
            // in the CapturePill.
            if !open { capture.dismissError() }
            onOpenChange(open)
        })
    }
}

// The popover for a given moment, so the render test can draw it at a fixed time.
struct PopoverContent: View {
    let store: AppStore
    let capture: CaptureFlow
    let now: Date
    @State private var openTask: UUID?

    init(store: AppStore, capture: CaptureFlow, now: Date, openTask: UUID? = nil) {
        self.store = store
        self.capture = capture
        self.now = now
        _openTask = State(initialValue: openTask)
    }

    var body: some View {
        let state = store.state
        VStack(spacing: 0) {
            if let id = openTask, let task = state.commitments[id], !task.isFinished {
                TaskDetailView(store: store, task: task, slot: state.timeline(now: now).slots[id], now: now,
                               onClose: { openTask = nil })
            } else {
                PopoverHeader(store: store, now: now)
                if state.sessionTasks.isEmpty {
                    EmptyStateView(store: store, capture: capture, now: now)
                } else {
                    SessionListView(store: store, capture: capture, now: now, onOpen: { openTask = $0 })
                }
            }
        }
        .frame(width: Theme.popoverWidth)
        .animation(Theme.motion, value: openTask)
    }
}

// Voice reminders on or off, when the session ends, and Settings.
private struct PopoverHeader: View {
    let store: AppStore
    let now: Date
    @Environment(\.openSettings) private var openSettings
    @Environment(\.calendar) private var calendar

    var body: some View {
        let speaks = store.state.settings.speakReminders
        HStack(spacing: 10) {
            Button {
                store.updateSettings { $0.speakReminders.toggle() }
            } label: {
                Image(systemName: speaks ? "speaker.wave.2.fill" : "speaker.slash")
                    .contentTransition(.symbolEffect(.replace))
            }
            .help(speaks ? "Reminders are spoken. Click to mute them." : "Reminders are silent. Click to speak them.")

            Spacer()

            if let boundary {
                Text(boundary)
                    .font(Theme.small)
                    .monospacedDigit()
            }
            Button {
                openSettings()
                NSApp.activate()
            } label: {
                Image(systemName: "gearshape")
            }
            .help("Settings")
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.quiet)
        .padding(.horizontal, Theme.gutter)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    // "until 12:56 AM", or "ended 12:56 AM" once it has passed with tasks left (adding one then
    // starts a fresh session, and the leftovers go to Later).
    private var boundary: String? {
        guard let session = store.state.session, let end = session.endsAt, !store.state.sessionTasks.isEmpty else {
            return nil
        }
        return (session.isOver(now: now) ? "ended " : "until ") + PlanDiff.time(end, calendar: calendar)
    }
}
