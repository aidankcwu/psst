//
//  FloatingButtonTests.swift
//  psstTests
//

import CoreGraphics
import Foundation
import Testing
@testable import psst

// The floating button's geometry: where it snaps, where its list opens, and how the corner panels
// keep clear of it. On a 14" MacBook Pro's usable screen (below the menu bar): 1512 × 950.
struct FloatingButtonTests {
    static let screen = CGRect(x: 0, y: 0, width: 1512, height: 950)
    static let size = FloatingButton.iconSize   // 40 × 40, 12 pt from the edges: origins 12…1460 by 12…898

    func snap(_ x: CGFloat, _ y: CGFloat) -> BubblePlacement {
        BubblePlacement.snapping(center: CGPoint(x: x, y: y), size: Self.size, in: Self.screen)
    }

    func origin(_ placement: BubblePlacement, in area: CGRect = screen) -> CGPoint {
        placement.origin(size: Self.size, in: area)
    }

    // MARK: - Snapping

    @Test func itSnapsToTheNearestEdgeWhereItWasDropped() {
        let right = snap(1490, 475)
        #expect(right == BubblePlacement(edge: .right, position: 0.5))
        #expect(origin(right) == CGPoint(x: 1460, y: 455))

        let top = snap(700, 940)
        #expect(top.edge == .top)
        #expect(abs(origin(top).x - 680) < 0.001)   // the same place along the edge
        #expect(origin(top).y == 898)
    }

    @Test func nearACornerItGoesIntoTheCornerFromEitherEdge() {
        let topRight = CGPoint(x: 1460, y: 898)
        #expect(origin(snap(1480, 930)) == topRight)   // nearer the top
        #expect(origin(snap(1490, 870)) == topRight)   // nearer the right
        #expect(origin(snap(15, 60)) == CGPoint(x: 12, y: 12))
    }

    @Test func droppedOffScreenItComesBackOnIt() {
        #expect(origin(snap(1600, 475)) == CGPoint(x: 1460, y: 455))
        #expect(origin(snap(700, -50)).y == 12)
    }

    @Test func itKeepsItsPlaceWhenTheScreenChanges() {
        let bigger = CGRect(x: 0, y: 0, width: 1728, height: 1080)
        #expect(origin(BubblePlacement(edge: .right, position: 0.5), in: bigger) == CGPoint(x: 1676, y: 520))
        #expect(origin(.standard, in: bigger) == CGPoint(x: 1676, y: 1028))   // still the top-right corner
    }

    @Test func aPlacementIsSavedAndRestored() throws {
        let placement = BubblePlacement(edge: .left, position: 0.25)
        let data = try JSONEncoder().encode(placement)
        #expect(try JSONDecoder().decode(BubblePlacement.self, from: data) == placement)
    }

    // MARK: - The list

    @Test func theListOpensAwayFromTheButtonsEdge() {
        let list = CGSize(width: 360, height: 300)
        func frame(_ button: CGRect, _ edge: BubblePlacement.Edge, _ size: CGSize = list) -> CGRect {
            FloatingList.frame(size: size, beside: button, edge: edge, in: Self.screen)
        }
        // Top-right corner: to its left, hanging from its top.
        #expect(frame(CGRect(x: 1460, y: 898, width: 40, height: 40), .right).origin == CGPoint(x: 1092, y: 638))
        // Top edge: below it, centered on it.
        #expect(frame(CGRect(x: 700, y: 898, width: 40, height: 40), .top).origin == CGPoint(x: 540, y: 590))
        // Bottom edge: above it.
        #expect(frame(CGRect(x: 700, y: 12, width: 40, height: 40), .bottom).origin == CGPoint(x: 540, y: 60))
        // Low on the left edge, a tall list is pushed up to stay on screen.
        #expect(frame(CGRect(x: 12, y: 12, width: 40, height: 40), .left, CGSize(width: 360, height: 500)).origin
            == CGPoint(x: 60, y: 12))
    }

    // MARK: - The corner panels

    @Test func cornerPanelsStackFromTheTopRight() {
        let frames = CornerStack.frames(for: [CGSize(width: 320, height: 60), CGSize(width: 320, height: 40)],
                                        in: Self.screen, avoiding: nil)
        #expect(frames == [CGRect(x: 1176, y: 874, width: 320, height: 60),
                           CGRect(x: 1176, y: 824, width: 320, height: 40)])
    }

    @Test func cornerPanelsGoBelowTheButtonWhenItsInTheirWay() {
        let sizes = [CGSize(width: 320, height: 60), CGSize(width: 320, height: 40)]
        let inTheCorner = CornerStack.frames(for: sizes, in: Self.screen,
                                             avoiding: CGRect(x: 1460, y: 898, width: 40, height: 40))
        #expect(inTheCorner.map(\.minY) == [828, 778])
        let elsewhere = CornerStack.frames(for: sizes, in: Self.screen,
                                           avoiding: CGRect(x: 12, y: 455, width: 40, height: 40))
        #expect(elsewhere.map(\.minY) == [874, 824])
    }

    // MARK: - What it shows

    @Test func itShowsTheCurrentTaskOrTheRecording() {
        let essay = makeTask("Essay", status: .active)
        let working = makeState(session: [essay, makeTask("Reading")])
        #expect(FloatingButton.face(state: working, phase: .idle) == .task("Essay", since: essay.startedAt ?? essay.createdAt))
        #expect(FloatingButton.face(state: working, phase: .recording(level: 0.2, elapsed: 3)) == .recording)
        #expect(FloatingButton.face(state: makeState(session: [makeTask("Reading")]), phase: .idle) == .icon)
        #expect(FloatingButton.face(state: AppState(), phase: .planning(transcript: "hi")) == .icon)
    }

    // As wide as the title (or the stopwatch) up to the limit; past it the title wraps and the card
    // grows taller instead.
    @Test func theCardWrapsLongTitlesInsteadOfCuttingThem() {
        #expect(FloatingButton.size(for: .icon) == CGSize(width: 40, height: 40))
        let short = FloatingButton.size(for: .task("Essay", since: now))
        #expect(short.width > 80 && short.width < FloatingButton.maxWidth, "as wide as the stopwatch")

        let long = FloatingButton.size(for: .task(String(repeating: "Consolidate UI/UX inspiration ", count: 4), since: now))
        #expect(long.width == FloatingButton.maxWidth)
        #expect(long.height > short.height + 30, "several lines of title")
    }

    @Test func theStopwatchReadsMinutesThenHours() {
        #expect(FloatingButton.stopwatch(0) == "0:00")
        #expect(FloatingButton.stopwatch(245) == "4:05")
        #expect(FloatingButton.stopwatch(3845) == "1:04:05")
        #expect(FloatingButton.stopwatch(-3) == "0:00")
    }

    // Faded under the pointer until you click; the next visit fades again.
    @Test @MainActor func itFadesUnderThePointerUntilClicked() {
        let look = FloatingButtonLook()
        #expect(!look.isDimmed)
        look.isHovering = true
        #expect(look.isDimmed)
        look.wasClicked = true
        #expect(!look.isDimmed)
    }

    @Test func aWiderPillStaysAgainstItsEdge() {
        let pill = CGSize(width: 200, height: FloatingButton.pillHeight)
        // On the right edge it grows to the left; in the top-right corner it stays in the corner.
        let againstTheRight: CGFloat = 1512 - 12 - 200
        #expect(BubblePlacement(edge: .right, position: 0.5).origin(size: pill, in: Self.screen).x == againstTheRight)
        let corner = BubblePlacement.standard.origin(size: pill, in: Self.screen)
        #expect(corner == CGPoint(x: 1300, y: 950 - 12 - FloatingButton.pillHeight))
        // On the left edge it grows to the right.
        #expect(BubblePlacement(edge: .left, position: 0.5).origin(size: pill, in: Self.screen).x == 12)
    }

    // MARK: - When it shows

    @Test func itShowsUnlessTurnedOffOrUnderThePreview() {
        var settings = UserSettings.defaults
        #expect(FloatingButton.isShown(settings: settings, phase: .idle))
        #expect(FloatingButton.isShown(settings: settings, phase: .recording(level: 0.3, elapsed: 2)))
        let preview = PlanPreviewModel(transcript: "", note: nil, snapshot: AppState(),
                                       proposed: makeState(session: [makeTask("Read")]), calendar: newYork)
        #expect(!FloatingButton.isShown(settings: settings, phase: .previewing(preview)))
        settings.showsFloatingButton = false
        #expect(!FloatingButton.isShown(settings: settings, phase: .idle))
    }

    @Test func theSettingIsOnUnlessSavedOff() throws {
        #expect(try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8)).showsFloatingButton)
        var off = UserSettings.defaults
        off.showsFloatingButton = false
        let data = try JSONEncoder().encode(off)
        #expect(try !JSONDecoder().decode(UserSettings.self, from: data).showsFloatingButton)
    }
}
