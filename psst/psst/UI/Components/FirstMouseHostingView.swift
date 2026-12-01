//
//  FirstMouseHostingView.swift
//  psst
//

import AppKit
import SwiftUI

// A hosting view whose controls take the first click even though its window never becomes key: the
// floating panels that stay out of the keyboard's way (a nudge, the undo toast, the capture pill).
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
