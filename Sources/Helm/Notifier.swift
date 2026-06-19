import Foundation
import UserNotifications

/// Thin wrapper around local notifications. Guards against running outside a
/// proper app bundle (e.g. `swift run`), where `UNUserNotificationCenter` is
/// unavailable and would crash.
enum Notifier {
    private static var isAvailable: Bool { Bundle.main.bundleIdentifier != nil }

    static func requestAuthorization() {
        guard isAvailable else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func notify(title: String, body: String) {
        guard isAvailable else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    static func notifySessionEnded(sessionID: String, exitCode: Int32) {
        guard isAvailable else { return }
        let content = UNMutableNotificationContent()
        content.title = exitCode == 0 ? "Claude session finished" : "Claude session exited"
        content.body = exitCode == 0
            ? "Session \(sessionID.prefix(8)) ended."
            : "Session \(sessionID.prefix(8)) exited with code \(exitCode)."
        content.sound = .default
        let request = UNNotificationRequest(identifier: "session-\(sessionID)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
