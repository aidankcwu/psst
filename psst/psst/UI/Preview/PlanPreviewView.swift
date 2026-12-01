//
//  PlanPreviewView.swift
//  psst
//

import SwiftUI

// The plan an edit would produce, over a dimmed screen (DESIGN §6.2): the session in order with
// its sub-items and the times psst can know, what changed, what's leaving, and what you said.
// Every field edits the proposal only. Yes / Return commits, Cancel / Esc discards.
struct PlanPreviewView: View {
    let preview: PlanPreviewModel
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()

            // As tall as the plan, up to the screen; longer plans scroll inside the card.
            GeometryReader { geometry in
                card
                    .frame(width: min(620, geometry.size.width - 64))
                    .frame(maxHeight: geometry.size.height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.vertical, 48)
        }
        // Return in any field commits too, and Esc cancels even mid-edit.
        .onSubmit(onConfirm)
        .onExitCommand(perform: onCancel)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 28)
                .padding(.top, 24)
                .padding(.bottom, 16)
            Divider()
            ViewThatFits(in: .vertical) {
                content
                ScrollView { content }
                    .scrollIndicators(.automatic)
            }
            Divider()
            footer
                .padding(.horizontal, 28)
                .padding(.vertical, 18)
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .shadow(color: .black.opacity(0.25), radius: 30, y: 10)
    }

    // MARK: - Header

    private var header: some View {
        let state = preview.proposed
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Your plan")
                    .font(.title2.weight(.semibold))
                Spacer()
                if let end = state.session?.endsAt {
                    Text("Until \(end.formatted(date: .omitted, time: .shortened))")
                        .foregroundStyle(preview.diff.sessionEnd != nil ? Color.accentColor : .secondary)
                }
            }
            if let note = preview.note {
                Label(note, systemImage: "hourglass")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Content

    private var content: some View {
        let state = preview.proposed
        let slots = state.timeline(now: .now).slots
        return VStack(alignment: .leading, spacing: 22) {
            if state.sessionTasks.isEmpty {
                Text("Nothing left in this session.")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(state.sessionTasks) { task in
                        PreviewTaskRow(task: task, preview: preview, trailing: time(task, slot: slots[task.id]))
                    }
                }
            }

            if !preview.addedElsewhere.isEmpty {
                group("Also added") {
                    ForEach(preview.addedElsewhere) { task in
                        PreviewTaskRow(task: task, preview: preview, trailing: destination(task.placement))
                    }
                }
            }

            if !preview.movedOut.isEmpty {
                group("Moved out") {
                    ForEach(preview.movedOut) { task in
                        MovedOutRow(task: task, destination: movedOutLabel(task))
                    }
                }
            }

            if !preview.diff.settings.isEmpty {
                group("Settings") {
                    ForEach(preview.diff.settings, id: \.field) { change in
                        HStack {
                            Text(change.field.label)
                            Spacer()
                            Text("\(change.before) → \(change.after)")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
    }

    private func group(_ title: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            rows()
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(alignment: .bottom, spacing: 20) {
            Text("You said: “\(preview.transcript)”")
                .font(.callout)
                .italic()
                .foregroundStyle(.secondary)
                .lineLimit(4)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Cancel", role: .cancel, action: onCancel)
                .keyboardShortcut(.cancelAction)
            Button("Yes", action: onConfirm)
                .keyboardShortcut(.defaultAction)
        }
        .controlSize(.large)
    }

    // MARK: - Labels

    // Start times only where psst can know them: every task before has an estimate.
    private func time(_ task: Commitment, slot: Timeline.Slot?) -> String? {
        if task.status == .active { return "Now" }
        return slot?.start.map { $0.formatted(date: .omitted, time: .shortened) }
    }

    private func destination(_ placement: Placement) -> String {
        let (calendar, hour) = (preview.calendar, preview.proposed.settings.dayStartHour)
        switch placement {
        case .session: return "This session"
        case .later: return "Later"
        case .scheduled(.day(let day)):
            return PlanDiff.day(day, now: .now, calendar: calendar, dayStartHour: hour).capitalizedFirst
        case .scheduled(.at(let date)):
            return PlanDiff.moment(date, now: .now, calendar: calendar, dayStartHour: hour).capitalizedFirst
        case .scheduled(.whenBack(let from, _)):
            return "When back, " + PlanDiff.moment(from, now: .now, calendar: calendar, dayStartHour: hour)
        }
    }

    private func movedOutLabel(_ task: Commitment) -> String {
        switch task.status {
        case .done: "Done"
        case .dropped, .archived: "Dropped"
        case .open, .active: destination(task.placement)
        }
    }
}

// MARK: - Rows

// A task in the proposal, editable in place: name, details, sub-items, estimate.
private struct PreviewTaskRow: View {
    let task: Commitment
    let preview: PlanPreviewModel
    let trailing: String?
    @State private var hovering = false
    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case details
        case step(UUID)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: task.status == .active ? "circle.inset.filled" : "circle")
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    TextField("Task name", text: Binding(get: { task.title },
                                                         set: { preview.setTitle(task.id, $0) }))
                        .textFieldStyle(.plain)
                        .font(.title3.weight(task.status == .active ? .semibold : .regular))
                    if let badge = preview.badge(for: task.id) {
                        BadgeView(badge: badge)
                    }
                }
                details
                steps
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 4) {
                estimate
                if let trailing {
                    Text(trailing)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            if preview.diff.isAdded(task.id) {
                Button {
                    preview.remove(task.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .opacity(hovering ? 1 : 0)
                .help("Don't add this task")
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    // Visible but quiet; the field itself only appears once there's something in it, or you reach for it.
    @ViewBuilder private var details: some View {
        if task.details != nil || hovering || focus == .details {
            TextField("Add details", text: Binding(get: { task.details ?? "" },
                                                   set: { preview.setDetails(task.id, $0) }),
                      axis: .vertical)
                .textFieldStyle(.plain)
                .font(.callout)
                .foregroundStyle(.secondary)
                .focused($focus, equals: .details)
        }
    }

    @ViewBuilder private var steps: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(task.steps) { step in
                HStack(spacing: 8) {
                    Button {
                        preview.toggleStep(task.id, step: step.id)
                    } label: {
                        Image(systemName: step.isDone ? "checkmark.square" : "square")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)

                    TextField("Sub-item", text: Binding(get: { step.title },
                                                        set: { preview.setStepTitle(task.id, step: step.id, $0) }))
                        .textFieldStyle(.plain)
                        .strikethrough(step.isDone)
                        .foregroundStyle(step.isDone ? .secondary : .primary)
                        .focused($focus, equals: .step(step.id))

                    Button {
                        preview.removeStep(task.id, step: step.id)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tertiary)
                    .opacity(hovering ? 1 : 0)
                    .help("Remove this sub-item")
                }
            }
            if hovering {
                Button {
                    focus = .step(preview.addStep(to: task.id))
                } label: {
                    Label("Sub-item", systemImage: "plus")
                        .font(.callout)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tertiary)
            }
        }
        .padding(.top, task.steps.isEmpty ? 0 : 2)
    }

    // Minutes, or nothing: an estimate is never assumed, so an empty field means "no time limit".
    private var estimate: some View {
        HStack(spacing: 3) {
            TextField("–", text: Binding(get: { task.estimate.map { String(Int(($0 / 60).rounded())) } ?? "" },
                                         set: { preview.setEstimate(task.id, minutes: Int($0.filter(\.isNumber))) }))
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .frame(width: 30)
            Text("min")
        }
        .font(.callout)
        .monospacedDigit()
        .foregroundStyle(preview.isChanged(.estimate, of: task.id) ? Color.accentColor : .secondary)
        .opacity(task.estimate != nil || hovering ? 1 : 0)
    }
}

private struct MovedOutRow: View {
    let task: Commitment
    let destination: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(task.title)
                .strikethrough(task.isFinished)
                .foregroundStyle(task.isFinished ? .secondary : .primary)
            Spacer()
            Text(destination)
                .foregroundStyle(.secondary)
        }
    }
}

private struct BadgeView: View {
    let badge: PlanPreviewModel.Badge

    var body: some View {
        Text(badge.rawValue)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.14), in: Capsule())
    }

    private var color: Color {
        switch badge {
        case .new: .green
        case .moved: .blue
        case .changed: .orange
        }
    }
}
