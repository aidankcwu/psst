//
//  NudgePromptView.swift
//  psst
//

import SwiftUI

// A nudge's question and answers, in the one shape every pop-up and the shield share (DESIGN §6.3):
// the fact in gray, the question in bold, then three weights, never equal: the "yes" (the only filled
// button), the likeliest "no" (plain text) and More… (small, gray). More… swaps the buttons for its
// short list in place; a row with › opens its own list; ‹ goes back.
struct NudgePromptView: View {
    enum Style { case panel, shield }
    enum Step: Hashable { case main, more, list(NudgeRow) }

    let fact: String?
    let question: String
    let note: String?         // under the question: the shield's "On task means: …"
    let prompt: NudgePrompt
    let style: Style
    let onChoice: (NudgeChoice) -> Void
    @State private var step: Step

    init(fact: String?, question: String, note: String? = nil, prompt: NudgePrompt, style: Style = .panel,
         startingAt step: Step = .main, onChoice: @escaping (NudgeChoice) -> Void) {
        self.fact = fact
        self.question = question
        self.note = note
        self.prompt = prompt
        self.style = style
        self.onChoice = onChoice
        _step = State(initialValue: step)
    }

    var body: some View {
        VStack(alignment: alignment, spacing: style == .shield ? 18 : 12) {
            switch step {
            case .main:
                header
                buttons
            case .more:
                back(question) { step = .main }
                rows(prompt.more)
            case .list(let row):
                back(row.label) { step = .more }
                rows(row.list.map { NudgeRow(icon: "", label: $0.label, answer: $0) })
            }
        }
        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .top))
    }

    private var alignment: HorizontalAlignment { style == .shield ? .center : .leading }

    private var header: some View {
        VStack(alignment: alignment, spacing: style == .shield ? 8 : 3) {
            if let fact {
                Text(fact)
                    .font(style == .shield ? .title3 : .callout)
                    .foregroundStyle(.secondary)
            }
            Text(question)
                .font(style == .shield ? .largeTitle.weight(.semibold) : .headline)
                .multilineTextAlignment(style == .shield ? .center : .leading)
                .fixedSize(horizontal: false, vertical: true)
            if let note {
                Text(note)
                    .font(style == .shield ? .body : .callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.trailing, style == .panel ? 14 : 0)   // clear of the panel's ✕
    }

    // Yes, the likeliest no, More…: three weights.
    private var buttons: some View {
        HStack(spacing: 14) {
            Button(prompt.yes.label) { onChoice(prompt.yes.choice) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(style == .shield ? .defaultAction : nil)   // only the shield takes the keyboard
            if let no = prompt.no {
                Button(no.label) { onChoice(no.choice) }
                    .buttonStyle(.plain)
            }
            if style == .panel { Spacer(minLength: 0) }
            if !prompt.more.isEmpty {
                Button("More…") { step = .more }
                    .buttonStyle(.plain)
                    .font(style == .shield ? .body : .callout)
                    .foregroundStyle(.secondary)
            }
        }
        .controlSize(style == .shield ? .large : .regular)
        .padding(.top, style == .shield ? 6 : 2)
    }

    private func back(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left")
                    .font(.caption.weight(.semibold))
                Text(title)
                    .fontWeight(.semibold)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .font(style == .shield ? .title3 : .callout)
    }

    private func rows(_ rows: [NudgeRow]) -> some View {
        VStack(spacing: 0) {
            ForEach(rows, id: \.self) { row in
                NudgeRowView(row: row, style: style, onChoice: onChoice, onOpen: { step = .list(row) })
            }
        }
        .frame(maxWidth: style == .shield ? 380 : .infinity)
    }
}

// One row under More…: one click does its default; the faint ⌄ has the other choices; › opens a list.
private struct NudgeRowView: View {
    let row: NudgeRow
    let style: NudgePromptView.Style
    let onChoice: (NudgeChoice) -> Void
    let onOpen: () -> Void
    @State private var hovering = false
    @Environment(\.drawsStatically) private var drawsStatically

    var body: some View {
        HStack(spacing: 10) {
            if !row.icon.isEmpty {
                Image(systemName: row.icon)
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
            }
            Text(row.label)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let detail = row.detail {
                Text(detail)
                    .foregroundStyle(.secondary)
            }
            if !row.alternatives.isEmpty { alternatives }
            if !row.list.isEmpty {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .font(style == .shield ? .title3 : .body)
        .padding(.vertical, style == .shield ? 8 : 5)
        .padding(.horizontal, 8)
        .background(hovering ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: Theme.corner))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: activate)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { activate() }
    }

    @ViewBuilder private var alternatives: some View {
        let chevron = Image(systemName: "chevron.down").font(.caption.weight(.semibold))
        if drawsStatically {
            chevron.foregroundStyle(.tertiary)
        } else {
            Menu {
                ForEach(row.alternatives, id: \.self) { answer in
                    Button(answer.label) { onChoice(answer.choice) }
                }
            } label: {
                chevron
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(.tertiary)
            .help("Other choices")
        }
    }

    private func activate() {
        if let answer = row.answer {
            onChoice(answer.choice)
        } else if !row.list.isEmpty {
            onOpen()
        }
    }
}
