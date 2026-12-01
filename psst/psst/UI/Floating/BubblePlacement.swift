//
//  BubblePlacement.swift
//  psst
//

import CoreGraphics

// Where the floating button sits: against one edge of the screen, some way along it. Kept as an
// edge and a fraction, not a point, so the button stays put when the usable screen changes size
// (another resolution, the Dock moving or hiding). Positions here are in the area's coordinates,
// as AppKit's: y grows upward.
nonisolated struct BubblePlacement: Codable, Equatable, Sendable {
    enum Edge: String, Codable, Sendable { case top, bottom, left, right }

    var edge: Edge
    var position: Double   // 0…1 along the edge: left to right on top and bottom, bottom to top on the sides

    static let standard = BubblePlacement(edge: .right, position: 1)   // the top-right corner
    static let margin: CGFloat = 12        // between the button and the screen's edge
    static let cornerReach: CGFloat = 80   // dropped this close to a corner, it goes into the corner

    // Where a button of `size`, dropped with its center at `center`, settles: against the edge of
    // `area` it's nearest, at the same place along it, and into the corner when it's near one.
    static func snapping(center: CGPoint, size: CGSize, in area: CGRect) -> BubblePlacement {
        let distances: [(Edge, CGFloat)] = [
            (.left, center.x - area.minX), (.right, area.maxX - center.x),
            (.bottom, center.y - area.minY), (.top, area.maxY - center.y),
        ]
        let edge = distances.min { $0.1 < $1.1 }!.0
        let range = origins(size: size, in: area)
        let along: (offset: CGFloat, span: CGFloat) = switch edge {
        case .top, .bottom: (center.x - size.width / 2 - range.minX, range.width)
        case .left, .right: (center.y - size.height / 2 - range.minY, range.height)
        }
        guard along.span > 0 else { return BubblePlacement(edge: edge, position: 0.5) }
        let offset = along.offset.clamped(to: 0...along.span)
        let position: Double = if offset < cornerReach { 0 }
            else if along.span - offset < cornerReach { 1 }
            else { Double(offset / along.span) }
        return BubblePlacement(edge: edge, position: position)
    }

    // The button's origin (its bottom-left corner) for this placement.
    func origin(size: CGSize, in area: CGRect) -> CGPoint {
        let range = Self.origins(size: size, in: area)
        let fraction = CGFloat(position.clamped(to: 0...1))
        return switch edge {
        case .top: CGPoint(x: range.minX + fraction * range.width, y: range.maxY)
        case .bottom: CGPoint(x: range.minX + fraction * range.width, y: range.minY)
        case .left: CGPoint(x: range.minX, y: range.minY + fraction * range.height)
        case .right: CGPoint(x: range.maxX, y: range.minY + fraction * range.height)
        }
    }

    // Every origin that keeps the button `margin` inside the area (a point, if the area is too small).
    private static func origins(size: CGSize, in area: CGRect) -> CGRect {
        CGRect(x: area.minX + margin, y: area.minY + margin,
               width: max(0, area.width - size.width - 2 * margin),
               height: max(0, area.height - size.height - 2 * margin))
    }
}
