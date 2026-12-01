//
//  CappedScrollView.swift
//  psst
//

import SwiftUI

// A scroll view as tall as its content, up to `maxHeight`: the popover grows with the list and only
// scrolls once it would get too tall. Measured rather than left to the window's size proposal,
// which a menu bar window doesn't make reliably.
struct CappedScrollView<Content: View>: View {
    var maxHeight: CGFloat = Theme.maxListHeight
    @ViewBuilder let content: Content

    @State private var contentHeight: CGFloat?
    @Environment(\.drawsStatically) private var drawsStatically

    var body: some View {
        if drawsStatically {
            content
        } else {
            ScrollView {
                content
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: contentHeight.map { min($0, maxHeight) })
            .frame(maxHeight: maxHeight, alignment: .top)   // given more room than it needs, it stays at the top
        }
    }
}
