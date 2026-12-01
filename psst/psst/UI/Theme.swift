//
//  Theme.swift
//  psst
//

import AppKit
import SwiftUI

// The popover's look in one place: sizes, spacing, type, color and motion. Views use these instead
// of literals, so the look can change (or stop being native) without touching layout code.
enum Theme {
    // MARK: Layout

    static let popoverWidth: CGFloat = 360
    static let maxListHeight: CGFloat = 460     // the list scrolls past this
    static let gutter: CGFloat = 14             // left and right edges
    static let rowPadding: CGFloat = 5          // above and below a row
    static let indent: CGFloat = 26             // where a title starts, after its circle; sub-items line up here
    static let currentIndent: CGFloat = 30
    static let stepIndent: CGFloat = 20         // a sub-item's circle and gap
    static let recordButton: CGFloat = 64
    static let pillFont: CGFloat = 13           // the floating button's title
    static let corner: CGFloat = 6

    // MARK: Type

    static let currentTitle = Font.title3.weight(.semibold)
    static let title = Font.body
    static let step = Font.callout
    static let meta = Font.callout              // times, facts, labels in the detail
    static let small = Font.caption             // group headers, hints
    static let prompt = Font.title3.weight(.medium)

    // MARK: Symbols

    static let checkbox: CGFloat = 15           // point sizes of the round checkboxes
    static let currentCheckbox: CGFloat = 19
    static let stepCheckbox: CGFloat = 12

    // MARK: Color

    static let quiet = Color.secondary
    static let faint = Color(nsColor: .tertiaryLabelColor)
    static let accent = Color.accentColor
    static let hover = Color.primary.opacity(0.05)
    static let lifted = Color(nsColor: .windowBackgroundColor)   // a row while you drag it
    static let track = Color.primary.opacity(0.08)               // behind progress
    static let danger = Color.red
    static let recording = Color.red
    static let over = Color.orange                               // time past the estimate
    static let hairline = Color.primary.opacity(0.12)            // the edge of a floating control

    // MARK: Motion

    static let motion = Animation.snappy(duration: 0.22)
    static let completionDelay = Duration.milliseconds(320)   // the check shows, then the row leaves
}

extension EnvironmentValues {
    // Set by the render test: scrolling content is drawn flat and text fields as text, since
    // ImageRenderer can't draw AppKit-backed views.
    @Entry var drawsStatically = false
}
