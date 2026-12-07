import Foundation
import UserNotifications

/// Notifications with a Start or Stop button right on them.
@MainActor
final class NotificationHandler: NSObject, UNUserNotificationCenterDelegate {
    static let start = "START_TIMER"
    static let stop = "STOP_TIMER"
    weak var model: AppModel?

    init(model: AppModel) {
        self.model = model
        super.init()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.start, actions: [UNNotificationAction(identifier: Self.start, title: "Start Timer")],
                                   intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.stop, actions: [UNNotificationAction(identifier: Self.stop, title: "Stop Timer")],
                                   intentIdentifiers: []),
        ])
    }

    func ask(_ title: String, _ body: String, action: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = action
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier
        Task { @MainActor in
            if action == Self.start { await self.model?.startTimer() }
            if action == Self.stop { await self.model?.stopTimer() }
            completionHandler()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
