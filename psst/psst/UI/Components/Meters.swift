//
//  Meters.swift
//  psst
//

import SwiftUI

// A thin progress line: filled to `progress` (0…1), or a sliding segment while it's unknown.
// Drawn with shapes, so it follows the Theme and renders anywhere.
struct ProgressLine: View {
    var progress: Double?

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track)
                if let progress {
                    Capsule().fill(Theme.accent)
                        .frame(width: width * progress.clamped(to: 0...1))
                } else {
                    TimelineView(.animation) { context in
                        let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
                        Capsule().fill(Theme.accent)
                            .frame(width: width * 0.3)
                            .offset(x: (width * 1.3) * phase - width * 0.3)
                    }
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 3)
    }
}

// The live input level while recording: a few bars, tallest in the middle.
struct LevelMeter: View {
    let level: Double   // 0…1
    private static let weights: [Double] = [0.5, 0.8, 1, 0.8, 0.5]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Self.weights.indices, id: \.self) { index in
                Capsule()
                    .fill(Theme.recording)
                    .frame(width: 3, height: 3 + 11 * level.clamped(to: 0...1) * Self.weights[index])
            }
        }
        .frame(height: 14)
        .animation(.linear(duration: 0.1), value: level)
        .accessibilityHidden(true)
    }
}
