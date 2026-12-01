//
//  TaskDetailView.swift
//  psst
//

import SwiftUI

// One task, every field editable (DESIGN §6.1): its name and description, sub-items, time so far
// and when it's due, the estimate, a deadline, focus, and Delete. Each change applies at once,
// through the store, with no AI involved. Esc or ‹ goes back to the list.
struct TaskDetailView: View {
    let store: AppStore
    let task: Commitment
    let slot: Timeline.Slot?
    let now: Date
    let onClose: () -> Void

    @Environment(\.calendar) private var calendar

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button(action: onClose) {
                    Label("Back", systemImage: "chevron.left")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.quiet)
                .keyboardShortcut(.cancelAction)
                Spacer()
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.top, 10)
            .padding(.bottom, 4)

            CappedScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    heading
                    StepEditor(store: store, task: task)
                    if let facts {
                        Text(facts)
                            .font(Theme.meta)
                            .foregroundStyle(Theme.quiet)
                            .padding(.leading, Theme.currentIndent)
                    }
                    TaskFields(store: store, task: task, now: now)
                    Button("Delete task", role: .destructive) {
                        store.delete(task.id)
                        onClose()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.danger)
                    .font(Theme.meta)
                    .padding(.leading, Theme.currentIndent)
                }
                .padding(.horizontal, Theme.gutter)
                .padding(.top, 6)
                .padding(.bottom, 16)
            }
        }
    }

    // MARK: - Name and description

    private var heading: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            CheckCircle(isOn: false, size: Theme.currentCheckbox) {
                store.complete(task.id)
                onClose()
            }
            .frame(width: Theme.currentIndent, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                LiveTextField(placeholder: "Task name", value: task.title, axis: .vertical,
                              onChange: { store.rename(task.id, to: $0) })
                    .font(Theme.currentTitle)
                LiveTextField(placeholder: "Description", value: task.details ?? "", axis: .vertical,
                              allowsEmpty: true, onChange: { store.setDetails(task.id, $0) })
                    .font(Theme.meta)
                    .foregroundStyle(Theme.quiet)
            }
        }
    }

    // "Started 12:00 AM · 3 min in · due 12:15 AM": only what's known.
    private var facts: String? {
        var facts: [String] = []
        let minutes = Int(task.activeTime / 60)
        if task.status == .active {
            if let started = task.startedAt { facts.append("Started \(PlanDiff.time(started, calendar: calendar))") }
            facts.append("\(minutes) min in")
        } else {
            if let start = slot?.start { facts.append("Starts \(PlanDiff.time(start, calendar: calendar))") }
            if minutes > 0 { facts.append("\(minutes) min worked") }
        }
        if let due = slot?.due {
            facts.append((due < now ? "was due " : "due ") + PlanDiff.time(due, calendar: calendar))
        }
        return facts.isEmpty ? nil : facts.joined(separator: " · ")
    }
}

// The estimate (a stepper; down from the smallest clears it), a deadline (clearable), and focus:
// Relaxed or Strict, in words what counts as on task, and the sites and apps it allows.
private struct TaskFields: View {
    let store: AppStore
    let task: Commitment
    let now: Date
    @Environment(\.calendar) private var calendar

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
            GridRow {
                label("Estimate")
                HStack(spacing: 8) {
                    Text(task.estimate.map { "\(Int(($0 / 60).rounded())) min" } ?? "None")
                        .foregroundStyle(task.estimate == nil ? Theme.quiet : .primary)
                        .monospacedDigit()
                    Stepper("Estimate") {
                        store.setEstimate(task.id, Commitment.steppedEstimate(task.estimate, up: true))
                    } onDecrement: {
                        store.setEstimate(task.id, Commitment.steppedEstimate(task.estimate, up: false))
                    }
                    .labelsHidden()
                    if task.estimate != nil { clear { store.setEstimate(task.id, nil) } }
                }
            }
            GridRow {
                label("Deadline")
                HStack(spacing: 8) {
                    if let deadline = task.deadline {
                        DatePicker("Deadline", selection: Binding(get: { deadline },
                                                                  set: { store.setDeadline(task.id, $0) }))
                            .labelsHidden()
                            .datePickerStyle(.field)
                        clear { store.setDeadline(task.id, nil) }
                    } else {
                        Button("Add") { store.setDeadline(task.id, defaultDeadline) }
                            .buttonStyle(.plain)
                            .foregroundStyle(Theme.accent)
                    }
                }
            }
            GridRow {
                label("Focus")
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Picker("Focus", selection: Binding(get: { focus.mode }, set: { setFocus(mode: $0) })) {
                            Text("Relaxed").tag(FocusPolicy.Mode.relaxed)
                            Text("Strict").tag(FocusPolicy.Mode.strict)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        if task.focus != nil { clear { store.setFocus(task.id, nil) } }
                    }
                    LiveTextField(placeholder: "What counts as on task", value: focus.scope ?? "",
                                  allowsEmpty: true, onChange: { setFocus(scope: $0) })
                        .font(Theme.meta)
                    FocusListEditor(store: store, task: task, entries: focus.allow, list: .allow)
                    if !focus.block.isEmpty {
                        FocusListEditor(store: store, task: task, entries: focus.block, list: .block)
                    }
                }
            }
        }
        .font(Theme.meta)
        .padding(.leading, Theme.currentIndent)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(Theme.quiet)
            .gridColumnAlignment(.leading)
    }

    private func clear(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(Theme.faint)
        }
        .buttonStyle(.plain)
        .help("Clear")
    }

    // The task's own focus, or the default it follows until you change it.
    private var focus: FocusPolicy {
        .effective(for: task, settings: store.state.settings)
    }

    private func setFocus(mode: FocusPolicy.Mode? = nil, scope: String? = nil) {
        var policy = focus
        if let mode { policy.mode = mode }
        if let scope { policy.scope = scope }
        store.setFocus(task.id, policy)
    }

    // A starting point for the picker: tonight at 11:59 PM, the usual "due tonight".
    private var defaultDeadline: Date {
        calendar.nextDate(after: now, matching: DateComponents(hour: 23, minute: 59), matchingPolicy: .nextTime)
            ?? now.addingTimeInterval(3600)
    }
}

// The sites and apps a task allows (or blocks) besides your global lists: "It's for this task" on the shield
// adds to the allow list, and so does typing one here. Hover an entry to remove it.
private struct FocusListEditor: View {
    let store: AppStore
    let task: Commitment
    let entries: [String]
    let list: FocusPolicy.List

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(entries, id: \.self) { entry in
                FocusEntryRow(entry: entry, icon: list == .allow ? "checkmark" : "nosign") {
                    withAnimation(Theme.motion) { store.removeFromFocus(task.id, entry, list: list) }
                }
            }
            if list == .allow {
                AddField(label: entries.isEmpty ? "Allow a site or app" : "Allow another",
                         placeholder: "e.g. arxiv.org or Xcode, then Return", indent: Theme.stepIndent,
                         font: Theme.meta) { entry in
                    withAnimation(Theme.motion) { store.allowForFocus(task.id, entry) }
                }
            }
        }
    }
}

private struct FocusEntryRow: View {
    let entry: String
    let icon: String
    let onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: icon)
                .font(Theme.small)
                .foregroundStyle(Theme.quiet)
                .frame(width: Theme.stepIndent, alignment: .leading)
            Text(entry)
            Spacer(minLength: 0)
            Button(action: onRemove) {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.faint)
            .opacity(hovering ? 1 : 0)
            .help("Remove")
        }
        .font(Theme.meta)
        .onHover { hovering = $0 }
    }
}

// The sub-items in the detail: check, rename in place, remove, and add more.
private struct StepEditor: View {
    let store: AppStore
    let task: Commitment

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(task.steps) { step in
                StepEditorRow(store: store, task: task, step: step)
            }
            AddField(label: "Add sub-item", placeholder: "Sub-item, then Return", indent: Theme.stepIndent,
                     font: Theme.step) { title in
                withAnimation(Theme.motion) { _ = store.addStep(to: task.id, titled: title) }
            }
        }
        .padding(.leading, Theme.currentIndent)
    }
}

private struct StepEditorRow: View {
    let store: AppStore
    let task: Commitment
    let step: Step
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            CheckCircle(isOn: step.isDone, size: Theme.stepCheckbox, help: "Check off") {
                withAnimation(Theme.motion) { store.toggleStep(step.id, of: task.id) }
            }
            .frame(width: Theme.stepIndent, alignment: .leading)
            LiveTextField(placeholder: "Sub-item", value: step.title,
                          onChange: { store.renameStep(step.id, of: task.id, to: $0) })
                .strikethrough(step.isDone)
                .foregroundStyle(step.isDone ? Theme.quiet : .primary)
            Button {
                withAnimation(Theme.motion) { store.removeStep(step.id, of: task.id) }
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.faint)
            .opacity(hovering ? 1 : 0)
            .help("Remove this sub-item")
        }
        .font(Theme.step)
        .onHover { hovering = $0 }
    }
}
