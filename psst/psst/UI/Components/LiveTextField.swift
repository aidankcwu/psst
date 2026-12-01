//
//  LiveTextField.swift
//  psst
//

import SwiftUI

// A borderless field over a stored value. What you type applies as you type, so closing the popover
// mid-edit loses nothing. A blank only applies where `allowsEmpty` (the store ignores blank names).
// Return or leaving the field shows the stored value again, tidied; Esc puts back what was there
// before you started (except where Esc is already a shortcut, like Back in a task's details).
struct LiveTextField: View {
    let placeholder: String
    let value: String
    var axis: Axis = .horizontal
    var allowsEmpty = false
    var startsFocused = false
    let onChange: (String) -> Void
    var onEnd: () -> Void = {}

    @State private var draft = ""
    @State private var original = ""
    @FocusState private var focused: Bool
    @Environment(\.drawsStatically) private var drawsStatically

    var body: some View {
        if drawsStatically {
            Text(value.isEmpty ? placeholder : value)
                .foregroundStyle(value.isEmpty ? Theme.faint : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            field
        }
    }

    private var field: some View {
        TextField(placeholder, text: $draft, axis: axis)
            .textFieldStyle(.plain)
            .focused($focused)
            .onAppear { draft = value }
            .task { if startsFocused { focused = true } }   // a turn later, once the field can take focus
            .onChange(of: value) { if !focused { draft = value } }
            .onChange(of: draft) {
                if focused, allowsEmpty || draft.trimmedNonEmpty != nil { onChange(draft) }
            }
            .onChange(of: focused) {
                if focused {
                    original = value
                } else {
                    draft = value
                    onEnd()
                }
            }
            .onSubmit { focused = false }
            .onExitCommand {
                onChange(original)
                focused = false
            }
    }
}

// "+ Add task", "+ Add sub-item": a quiet line that turns into a field. Return adds what you wrote
// and keeps the field open for the next one; Esc, or leaving it empty, closes it.
struct AddField: View {
    let label: String
    let placeholder: String
    var indent: CGFloat = Theme.indent
    var font: Font = Theme.title
    let onAdd: (String) -> Void

    @State private var adding = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "plus")
                .font(font)
                .foregroundStyle(Theme.accent)
                .frame(width: indent, alignment: .leading)
            if adding {
                TextField(placeholder, text: $draft)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .task { focused = true }
                    .onSubmit(add)
                    .onExitCommand(perform: close)
                    .onChange(of: focused) { if !focused, draft.trimmedNonEmpty == nil { close() } }
            } else {
                Text(label)
                    .foregroundStyle(Theme.quiet)
            }
            Spacer(minLength: 0)
        }
        .font(font)
        .contentShape(Rectangle())
        .onTapGesture { adding = true }
    }

    private func add() {
        guard let title = draft.trimmedNonEmpty else { return close() }
        onAdd(title)
        draft = ""
        focused = true
    }

    private func close() {
        draft = ""
        adding = false
    }
}
