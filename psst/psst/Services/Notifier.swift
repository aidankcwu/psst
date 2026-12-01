//
//  Notifier.swift
//  psst
//

import Foundation
import UserNotifications

// System notifications for the soft nudges, with their two answers as buttons (NudgeRules.notificationAnswers).
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    var onChoice: ((NudgeChoice, UUID) -> Void)?
    private let center = UNUserNotificationCenter.current()

    func setUp() {
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }

        let kinds: [Nudge.Kind] = [.reminder, .checkIn, .deadlineSoon]
        center.setNotificationCategories(Set(kinds.map { kind in
            UNNotificationCategory(identifier: kind.rawValue,
                                   actions: NudgeRules.notificationAnswers(for: kind).map {
                                       UNNotificationAction(identifier: $0.choice.identifier, title: $0.label)
                                   },
                                   intentIdentifiers: [])
        }))
    }

    func post(_ nudge: Nudge) {
        let content = UNMutableNotificationContent()
        content.title = "psst"
        content.body = nudge.message
        content.sound = .default
        content.categoryIdentifier = nudge.kind.rawValue
        content.userInfo = ["subjectID": nudge.subjectID.uuidString]
        center.add(UNNotificationRequest(identifier: nudge.id, content: content, trigger: nil))
    }

    // A note with nothing to answer ("Break's over"). The same id replaces the last one.
    func post(_ message: String, id: String) {
        let content = UNMutableNotificationContent()
        content.title = "psst"
        content.body = message
        content.sound = .default
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    // Show banners even though psst counts as the "active" app while its popover is open.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let actionID = response.actionIdentifier
        let subject = response.notification.request.content.userInfo["subjectID"] as? String
        await MainActor.run {
            guard let choice = NudgeChoice(identifier: actionID),
                  let subject, let id = UUID(uuidString: subject) else { return }
            self.onChoice?(choice, id)
        }
    }
}
