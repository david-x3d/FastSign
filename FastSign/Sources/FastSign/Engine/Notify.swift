import Foundation
import UserNotifications

/// Notifications for when a Get ends while you're somewhere else. Only ever one, the newest. We ask for permission with
/// the first Get, not when you open the app.
enum Notify {
    static let id = "install"

    /// Tapping a notification calls this (AppModel shows the install screen again).
    @MainActor static var opened: (() -> Void)?

    static func askOnce() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    static func post(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    static func clear() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    }
}
