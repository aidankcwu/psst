//
//  TaskRow.swift
//  psst
//

import SwiftUI

// One task in the session: its circle, its name, and its start time when psst can know it. The
// current task is larger and lists its sub-items, checkable. Click for details, right-click for the
// rest; ticking the circle shows the check, then the row leaves.
struct TaskRow: View {
    let store: AppStore
    let task: Commitment
    var isCurrent = false
    var time: Date?            // when it starts; nil when psst can't know (DESIGN §4)
    var isDragging = false
    let onOpen: () -> Void

    @State private var hovering = false
    @State private var completing = false
    @State private var renaming = false
    @Environment(\.calendar) private var calendar

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                CheckCircle(isOn: completing, size: isCurrent ? Theme.currentCheckbox : Theme.checkbox, action: complete)
                    .frame(width: indent, alignment: .leading)
                title
                Spacer(minLength: 8)
                if let time {
                    Text(PlanDiff.time(time, calendar: calendar))
                        .font(Theme.meta)
                        .foregroundStyle(Theme.quiet)
                        .monospacedDigit()
                }
            }
            if isCurrent, !task.steps.isEmpty {
                StepChecklist(store: store, task: task)
                    .padding(.leading, indent)
            }
        }
        .padding(.horizontal, Theme.gutter)
        .padding(.vertical, isCurrent ? 8 : Theme.rowPadding)
        .background(background)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { if !renaming { onOpen() } }
        .contextMenu { menu }
    }

    @ViewBuilder private var title: some View {
        if renaming {
            LiveTextField(placeholder: "Task name", value: task.title, startsFocused: true,
                          onChange: { store.rename(task.id, to: $0) }, onEnd: { renaming = false })
                .font(font)
        } else {
            Text(task.title)
                .font(font)
                .strikethrough(completing)
                .foregroundStyle(completing ? Theme.quiet : .primary)
                .lineLimit(isCurrent ? 3 : 2)
        }
    }

    @ViewBuilder private var background: some View {
        if isDragging {
            RoundedRectangle(cornerRadius: Theme.corner)
                .fill(Theme.lifted)
                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                .padding(.horizontal, 4)
        } else if hovering {
            RoundedRectangle(cornerRadius: Theme.corner)
                .fill(Theme.hover)
                .padding(.horizontal, 4)
        }
    }

    @ViewBuilder private var menu: some View {
        if !isCurrent {
            Button("Start now") { store.start(task.id) }
            Button("Move to top") { store.moveToTop(task.id) }
        }
        Button("Rename") { renaming = true }
        Divider()
        Button("Tomorrow") { store.deferToTomorrow(task.id, calendar: calendar) }
        Button("Later") { store.moveToLater(task.id) }
        Divider()
        Button("Delete", role: .destructive) { store.delete(task.id) }
    }

    private var font: Font { isCurrent ? Theme.currentTitle : Theme.title }
    private var indent: CGFloat { isCurrent ? Theme.currentIndent : Theme.indent }

    // The check shows for a moment, then the task is done and the row animates out.
    private func complete() {
        guard !completing else { return }
        withAnimation(Theme.motion) { completing = true }
        Task {
            try? await Task.sleep(for: Theme.completionDelay)
            withAnimation(Theme.motion) { store.complete(task.id) }
        }
    }
}

// A task's sub-items, each with its own circle.
struct StepChecklist: View {
    let store: AppStore
    let task: Commitment

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(task.steps) { step in
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    CheckCircle(isOn: step.isDone, size: Theme.stepCheckbox, help: "Check off") {
                        withAnimation(Theme.motion) { store.toggleStep(step.id, of: task.id) }
                    }
                    .frame(width: Theme.stepIndent, alignment: .leading)
                    Text(step.title)
                        .strikethrough(step.isDone)
                        .foregroundStyle(step.isDone ? Theme.quiet : .primary)
                }
            }
        }
        .font(Theme.step)
    }
}
