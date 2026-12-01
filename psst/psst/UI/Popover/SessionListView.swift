//
//  SessionListView.swift
//  psst
//

import SwiftUI

// The session (DESIGN §6.1): the current task, large, with its sub-items; what comes next, in order,
// with start times only where psst can know them; "+ Add task"; what's parked outside the session;
// and, at the bottom, the input bar for changes that go through the planner.
//
// The current task stays on top. Dragging reorders what comes next; order is priority (§5.3).
struct SessionListView: View {
    let store: AppStore
    let capture: CaptureFlow
    let now: Date
    let onOpen: (UUID) -> Void

    var body: some View {
        let state = store.state
        let slots = state.timeline(now: now).slots
        VStack(spacing: 0) {
            CappedScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let current = state.currentTask {
                        TaskRow(store: store, task: current, isCurrent: true, time: slots[current.id]?.start,
                                onOpen: { onOpen(current.id) })
                            .id(current.id)   // a new current task arrives as a new row
                            .transition(.opacity)
                        if !state.upNext.isEmpty {
                            Divider()
                                .padding(.horizontal, Theme.gutter)
                                .padding(.vertical, 4)
                        }
                    }
                    ReorderableStack(items: state.upNext, onMove: { store.moveUpNext($0, to: $1) }) { task, isDragging in
                        TaskRow(store: store, task: task, time: slots[task.id]?.start, isDragging: isDragging,
                                onOpen: { onOpen(task.id) })
                    }
                    AddField(label: "Add task", placeholder: "Task name, then Return") { title in
                        withAnimation(Theme.motion) { _ = store.addTask(titled: title) }
                    }
                    .padding(.horizontal, Theme.gutter)
                    .padding(.vertical, Theme.rowPadding + 2)

                    ScheduledSection(store: store, now: now)
                }
                .padding(.vertical, 4)
            }
            Divider()
            InputBar(capture: capture)
        }
    }
}
