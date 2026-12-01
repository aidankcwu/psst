//
//  PresenceMonitor.swift
//  psst
//

import AppKit

// Are you at the Mac? Behind a protocol so the flows that only count time while you're here can be
// tested without one.
protocol PresenceSensing: AnyObject {
    func isPresent(idleLimit: TimeInterval) -> Bool
}

// Locked or asleep = away right away; no input for `idleLimit` = away.
final class PresenceMonitor: PresenceSensing {
    private var locked = false
    private var asleep = false
    private var observers: [NSObjectProtocol] = []

    init() {
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, "com.apple.screenIsLocked") { $0.locked = true }
        observe(distributed, "com.apple.screenIsUnlocked") { $0.locked = false }

        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification.rawValue) { $0.asleep = true }
        observe(workspace, NSWorkspace.screensDidSleepNotification.rawValue) { $0.asleep = true }
        observe(workspace, NSWorkspace.didWakeNotification.rawValue) { $0.asleep = false }
        observe(workspace, NSWorkspace.screensDidWakeNotification.rawValue) { $0.asleep = false }
    }

    var idleTime: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    func isPresent(idleLimit: TimeInterval) -> Bool {
        !locked && !asleep && idleTime < idleLimit
    }

    private func observe(_ center: NotificationCenter, _ name: String, _ update: @escaping (PresenceMonitor) -> Void) {
        observers.append(center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { update(self) }
            }
        })
    }
}
