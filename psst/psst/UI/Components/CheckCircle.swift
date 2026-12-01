//
//  CheckCircle.swift
//  psst
//

import SwiftUI

// The round checkbox for tasks and sub-items: empty, a faint check on hover, filled once done.
struct CheckCircle: View {
    let isOn: Bool
    var size: CGFloat = Theme.checkbox
    var help = "Mark as done"
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: isOn ? "checkmark.circle.fill" : hovering ? "checkmark.circle" : "circle")
                .font(.system(size: size, weight: .light))
                .foregroundStyle(isOn ? Theme.accent : Theme.quiet)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(isOn ? "Done" : help)
    }
}
