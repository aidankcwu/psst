//
//  FloatingButton.swift
//  psst
//

import AppKit
import Observation
import SwiftUI

// The floating button (DESIGN §6.4): what you're working on, above every window, for when the menu
// bar is too full to show psst's icon. The task's title (wrapping when it's long), and under it a
// stopwatch since you started it. With nothing in progress it's psst's round icon; while you record
// it's red with the time. Under the pointer it fades way down so you can read what's beneath it, until
// you click it. Drag it anywhere and it snaps to the nearest edge, or into a corner, and stays there
// across launches. Click it for the list (FloatingList). It steps aside for the plan preview, and
// Settings can turn it off.
final class FloatingButton {
    // What it shows.
    nonisolated enum Face: Equatable, Sendable {
        case icon              // nothing in progress
        case task(String, since: Date)   // the current task's title, and when you started it
        case recording
        case access(String, until: Date)   // time given on a blocked site, counting down
    }

    static let iconSize = CGSize(width: 40, height: 40)
    static let pillHeight: CGFloat = 34
    static let pillPadding: CGFloat = 14
    static let cardPadding: CGFloat = 10        // above the title and below the stopwatch
    static let maxWidth: CGFloat = 300          // a longer title wraps onto more lines
    static let stopwatchFont: CGFloat = 28
    static let dimmedOpacity: CGFloat = 0.2     // under the pointer, until you click it
    static let placementKey = "floatingButtonPlacement"

    private let store: AppStore
    private let capture: CaptureFlow
    private let focus: FocusMonitor?
    private let list: FloatingList
    private let defaults: UserDefaults
    private let look = FloatingButtonLook()
    private var panel: NSPanel?
    private var handle: BubbleHandle?
    private var placement: BubblePlacement
    private var face: Face = .icon
    private var size = FloatingButton.iconSize
    private var isDragging = false
    private var screenObserver: NSObjectProtocol?

    init(store: AppStore, capture: CaptureFlow, focus: FocusMonitor? = nil, list: FloatingList,
         defaults: UserDefaults = .standard) {
        self.store = store
        self.capture = capture
        self.focus = focus
        self.list = list
        self.defaults = defaults
        placement = defaults.data(forKey: Self.placementKey)
            .flatMap { try? JSONDecoder().decode(BubblePlacement.self, from: $0) } ?? .standard
    }

    func start() {
        observe()
        // Another resolution, a display unplugged, the Dock moved: same edge, same place along it.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.settle(animated: false) }
        }
    }

    // MARK: - Rules

    // Whether it's up: with the setting on, and not over the plan preview (which covers the screen
    // and has its own Cancel).
    static func isShown(settings: UserSettings, phase: CaptureFlow.Phase) -> Bool {
        guard settings.showsFloatingButton else { return false }
        if case .previewing = phase { return false }
        return true
    }

    static func face(state: AppState, phase: CaptureFlow.Phase, access: FocusLogEntry? = nil) -> Face {
        if case .recording = phase { return .recording }
        if let access, let site = access.site, let ends = access.ends { return .access(site, until: ends) }
        if let task = state.currentTask { return .task(task.title, since: task.startedAt ?? task.createdAt) }
        return .icon
    }

    // The round icon, a one-line pill, or the task's card: as wide as the title (up to the limit,
    // then it wraps) and tall enough for every line of it and the stopwatch.
    static func size(for face: Face) -> CGSize {
        func pill(_ textWidth: CGFloat) -> CGSize {
            CGSize(width: min(textWidth + 2 * pillPadding + 2, maxWidth), height: pillHeight)
        }
        switch face {
        case .icon:
            return iconSize
        case .task(let title, _):
            let stopwatch = textWidth("00:00:00", font: stopwatchNSFont)
            let inner = min(max(textWidth(title), stopwatch), maxWidth - 2 * pillPadding - 4)
            let titleHeight = ceil((title as NSString).boundingRect(
                with: CGSize(width: inner, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: titleNSFont]).height)
            let stopwatchHeight = ceil(stopwatchNSFont.ascender - stopwatchNSFont.descender + stopwatchNSFont.leading)
            return CGSize(width: ceil(inner + 2 * pillPadding + 4),
                          height: titleHeight + stopwatchHeight + 2 * cardPadding + 6)
        case .recording:   // the mic, "Listening" and the time, which never grows past 5:00
            return pill(14 + textWidth("Listening 0:00", font: .monospacedDigitSystemFont(ofSize: Theme.pillFont, weight: .medium)))
        case .access(let site, _):   // the hourglass, the site and the time left (at most an hour)
            return pill(16 + textWidth("\(site) 00:00", font: .monospacedDigitSystemFont(ofSize: Theme.pillFont, weight: .medium)))
        }
    }

    // The fonts FloatingButtonView draws with, to measure by.
    static var titleNSFont: NSFont { .systemFont(ofSize: Theme.pillFont, weight: .medium) }
    static var stopwatchNSFont: NSFont { .monospacedDigitSystemFont(ofSize: stopwatchFont, weight: .semibold) }

    static func textWidth(_ text: String, font: NSFont = titleNSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    // "4:05", then "1:04:05" past an hour.
    static func stopwatch(_ elapsed: TimeInterval) -> String {
        let seconds = max(0, Int(elapsed))
        let (hours, minutes, rest) = (seconds / 3600, seconds / 60 % 60, seconds % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }

    // MARK: - Following the app

    // Follows the setting, the current task, the capture and the pointer for as long as the app runs.
    private func observe() {
        let (shown, face, dimmed) = withObservationTracking {
            (Self.isShown(settings: store.state.settings, phase: capture.phase),
             Self.face(state: store.state, phase: capture.phase, access: focus?.activeAccess),
             look.isDimmed)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        apply(shown: shown, face: face, dimmed: dimmed)
    }

    private func apply(shown: Bool, face: Face, dimmed: Bool) {
        guard shown else {
            guard let panel else { return }
            list.close()
            panel.orderOut(nil)
            self.panel = nil
            handle = nil
            CornerStack.shared.reserved = nil
            return
        }
        if panel == nil { show() }
        if let panel, panel.alphaValue != (dimmed ? Self.dimmedOpacity : 1) {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                panel.animator().alphaValue = dimmed ? Self.dimmedOpacity : 1
            }
        }
        let size = Self.size(for: face)
        guard face != self.face || size != self.size else { return }
        self.face = face
        self.size = size
        handle?.describe(face)
        if !isDragging { settle(animated: true) }   // a drag settles when it ends
    }

    private func show() {
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: size),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.level = .statusBar   // above other apps' windows, the corner panels and the focus shield
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let handle = BubbleHandle(content: FloatingButtonView(store: store, capture: capture, focus: focus, look: look))
        handle.onHover = { [look] hovering in
            look.isHovering = hovering
            if !hovering { look.wasClicked = false }   // the next time the pointer comes, it fades again
        }
        handle.onDragStart = { [weak self] in
            self?.isDragging = true
            self?.list.close()
        }
        handle.onDrop = { [weak self] in self?.dropped() }
        handle.onClick = { [weak self, look] in
            look.wasClicked = true
            self?.clicked()
        }
        handle.describe(face)
        panel.contentView = handle
        self.panel = panel
        self.handle = handle
        settle(animated: false)
        panel.orderFrontRegardless()
    }

    // MARK: - Moving

    private func clicked() {
        guard let panel, let screen = panel.screen ?? NSScreen.screens.first else { return }
        list.toggle(beside: panel.frame, edge: placement.edge, in: screen.visibleFrame)
    }

    // Let go after a drag: onto the nearest edge of the screen it was dropped on.
    private func dropped() {
        isDragging = false
        guard let panel else { return }
        let center = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? panel.screen
                ?? NSScreen.screens.first else { return }
        placement = BubblePlacement.snapping(center: center, size: size, in: screen.visibleFrame)
        if let data = try? JSONEncoder().encode(placement) { defaults.set(data, forKey: Self.placementKey) }
        settle(on: screen, animated: true)
    }

    // To where the placement says, at its current size, on the screen it's on. Against a side it
    // grows away from that side; in a corner it stays in the corner.
    private func settle(on screen: NSScreen? = nil, animated: Bool) {
        guard let panel, let screen = screen ?? panel.screen ?? NSScreen.screens.first else { return }
        let frame = CGRect(origin: placement.origin(size: size, in: screen.visibleFrame), size: size)
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
        }
        CornerStack.shared.reserved = frame   // nudges and the undo toast stack around it
        list.move(beside: frame, edge: placement.edge, in: screen.visibleFrame)
    }
}

// What the button's look depends on besides the plan and the capture.
@Observable
final class FloatingButtonLook {
    var isHovering = false
    var wasClicked = false   // since the pointer came

    // Faded way down, so you can read what's under it, until you click it.
    var isDimmed: Bool { isHovering && !wasClicked }
}

struct FloatingButtonView: View {
    let store: AppStore
    let capture: CaptureFlow
    var focus: FocusMonitor? = nil
    let look: FloatingButtonLook

    var body: some View {
        let face = FloatingButton.face(state: store.state, phase: capture.phase, access: focus?.activeAccess)
        Group {
            switch face {
            case .icon: icon
            case .task(let title, let since): card(title, since: since)
            case .recording: listening
            case .access(let site, let until): access(site, until: until)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // Time given on a blocked site, ticking down.
    private func access(_ site: String, until: Date) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 5) {
                Image(systemName: "hourglass")
                    .font(.system(size: 11, weight: .semibold))
                Text(site)
                Text(Duration.seconds(max(0, until.timeIntervalSince(context.date).rounded(.up)))
                    .formatted(.time(pattern: .minuteSecond)))
                    .monospacedDigit()
            }
            .font(.system(size: Theme.pillFont, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, FloatingButton.pillPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.regularMaterial)
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(Theme.over, lineWidth: 1))
        }
    }

    private var icon: some View {
        ZStack {
            Circle().fill(.regularMaterial)
            Circle().strokeBorder(Theme.hairline, lineWidth: 0.5)
            Image(systemName: "checklist")
                .font(.system(size: 16, weight: .semibold))
        }
    }

    // The title, all of it, and how long since you started: counted from the clock, so it's right
    // after the Mac slept or you were away.
    private func card(_ title: String, since: Date) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14)
        return VStack(spacing: 2) {
            Text(title)
                .font(.system(size: Theme.pillFont, weight: .medium))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(FloatingButton.stopwatch(context.date.timeIntervalSince(since)))
                    .font(.system(size: FloatingButton.stopwatchFont, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)   // a task left running for days still fits
            }
        }
        .padding(.horizontal, FloatingButton.pillPadding)
        .padding(.vertical, FloatingButton.cardPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        .overlay(alignment: .bottomLeading) { progress }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 0.5))
    }

    // How much of the estimate is used, as a line along the bottom: no numbers to read. Orange once
    // it's over; none without an estimate.
    @ViewBuilder private var progress: some View {
        if let task = store.state.currentTask, let estimate = task.estimate, estimate > 0 {
            GeometryReader { geometry in
                Rectangle()
                    .fill(task.activeTime > estimate ? Theme.over : Theme.accent)
                    .frame(width: geometry.size.width * min(task.activeTime / estimate, 1), height: 2)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
    }

    private var listening: some View {
        HStack(spacing: 4) {
            Image(systemName: "mic.fill")
                .font(.system(size: 11, weight: .semibold))
            Text("Listening")
            if case .recording(_, let elapsed) = capture.phase {
                Text(RecordButton.elapsed(elapsed))
                    .monospacedDigit()
            }
        }
        .font(.system(size: Theme.pillFont, weight: .medium))
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.recording, in: Capsule())
    }
}

// The button's mouse handling, in AppKit, because the panel itself moves under the pointer while
// you drag: screen coordinates stay put where a view's don't. A press that moves less than a few
// points is a click. Shown to VoiceOver (and scripts) as the "psst" button.
private final class BubbleHandle: NSView {
    var onHover: (Bool) -> Void = { _ in }
    var onDragStart: () -> Void = {}
    var onDrop: () -> Void = {}
    var onClick: () -> Void = {}

    private var pressedAt: CGPoint?
    private var startOrigin: CGPoint = .zero
    private var isDragging = false
    private static let dragThreshold: CGFloat = 3

    init(content: some View) {
        super.init(frame: CGRect(origin: .zero, size: FloatingButton.iconSize))
        let hosting = NSHostingView(rootView: content)
        hosting.sizingOptions = []   // the panel's size comes from FloatingButton.size(for:)
        hosting.frame = bounds
        hosting.autoresizingMask = [.width, .height]
        addSubview(hosting)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("Show your list")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func describe(_ face: FloatingButton.Face) {
        switch face {
        case .icon: setAccessibilityLabel("psst")
        case .task(let title, _): setAccessibilityLabel("psst: \(title)")
        case .recording: setAccessibilityLabel("psst: recording")
        case .access(let site, _): setAccessibilityLabel("psst: time on \(site)")
        }
    }

    // Every click lands here, not in the SwiftUI view inside.
    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }

    override func mouseDown(with event: NSEvent) {
        pressedAt = NSEvent.mouseLocation
        startOrigin = window?.frame.origin ?? .zero
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressedAt, let window else { return }
        let now = NSEvent.mouseLocation
        let delta = CGPoint(x: now.x - pressedAt.x, y: now.y - pressedAt.y)
        if !isDragging {
            guard hypot(delta.x, delta.y) >= Self.dragThreshold else { return }
            isDragging = true
            NSCursor.closedHand.push()
            onDragStart()
        }
        window.setFrameOrigin(CGPoint(x: startOrigin.x + delta.x, y: startOrigin.y + delta.y))
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressedAt = nil; isDragging = false }
        guard pressedAt != nil else { return }
        if isDragging {
            NSCursor.pop()
            onDrop()
        } else {
            onClick()
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick()
        return true
    }
}
