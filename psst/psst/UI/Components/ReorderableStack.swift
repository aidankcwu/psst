//
//  ReorderableStack.swift
//  psst
//

import SwiftUI

// A vertical stack you reorder by dragging a row. The others make room as it passes them; on release
// `onMove(id, index)` reports its index in the new order, unless it landed where it started.
//
// A plain DragGesture rather than List.onMove or system drag and drop: it behaves the same in the
// menu bar window, leaves clicks, checkboxes and context menus on the rows alone, needs no
// pasteboard, and draws with ordinary SwiftUI, so it restyles (and renders) like everything else.
struct ReorderableStack<Item: Identifiable, Row: View>: View {
    let items: [Item]
    var isEnabled = true
    let onMove: (Item.ID, Int) -> Void
    @ViewBuilder let row: (Item, _ isDragging: Bool) -> Row

    @State private var heights: [Item.ID: CGFloat] = [:]
    @State private var drag: Drag?

    private struct Drag {
        var id: Item.ID
        var translation: CGFloat
    }

    private static var space: String { "ReorderableStack" }

    var body: some View {
        let target = drag.flatMap(target(of:))
        VStack(spacing: 0) {
            ForEach(items) { item in
                let isDragging = drag?.id == item.id
                row(item, isDragging)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[item.id] = $0 }
                    .offset(y: offset(of: item.id, target: target))
                    .zIndex(isDragging ? 1 : 0)
                    .animation(isDragging ? nil : Theme.motion, value: target)
                    .gesture(dragGesture(for: item.id), including: isEnabled ? .all : .subviews)
                    .transition(.opacity)
            }
        }
        .coordinateSpace(.named(Self.space))
        .onDisappear { drag = nil }
    }

    private func dragGesture(for id: Item.ID) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.space))
            .onChanged { value in
                drag = Drag(id: id, translation: value.translation.height)
            }
            .onEnded { value in
                let destination = target(of: Drag(id: id, translation: value.translation.height))
                let origin = items.firstIndex { $0.id == id }
                withAnimation(Theme.motion) {
                    drag = nil
                    if let destination, destination != origin { onMove(id, destination) }
                }
            }
    }

    // Where the dragged row would land: past every other row whose middle its own middle has passed.
    private func target(of drag: Drag) -> Int? {
        guard let from = items.firstIndex(where: { $0.id == drag.id }) else { return nil }
        var tops: [CGFloat] = []
        var top: CGFloat = 0
        for item in items {
            tops.append(top)
            top += heights[item.id] ?? 0
        }
        let middle = tops[from] + (heights[drag.id] ?? 0) / 2 + drag.translation
        return items.indices.filter { index in
            index != from && tops[index] + (heights[items[index].id] ?? 0) / 2 < middle
        }.count
    }

    // The dragged row follows the pointer; the rows between where it was and where it would land
    // shift by its height to make room.
    private func offset(of id: Item.ID, target: Int?) -> CGFloat {
        guard let drag, let target, let from = items.firstIndex(where: { $0.id == drag.id }) else { return 0 }
        if id == drag.id { return drag.translation }
        guard let index = items.firstIndex(where: { $0.id == id }) else { return 0 }
        let room = heights[drag.id] ?? 0
        if from < target, index > from, index <= target { return -room }
        if target < from, index >= target, index < from { return room }
        return 0
    }
}
