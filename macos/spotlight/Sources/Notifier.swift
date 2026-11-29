// What happened, as a macOS notification: "Killed zeus", or what went wrong.
// The window has no status line; the result is told the way any Mac app
// tells it, and it shows as a banner even while trmrdev is in front.

import UserNotifications

enum Notifier {
    /// Ask once for permission (macOS remembers the answer), and show
    /// banners while the app is active too.
    static func setUp() {
        let center = UNUserNotificationCenter.current()
        center.delegate = Presenter.shared
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(_ title: String, _ body: String = "") {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString,
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// Without this, macOS drops a notification posted by the app in front.
    private final class Presenter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
        static let shared = Presenter()
        func userNotificationCenter(_ center: UNUserNotificationCenter,
                                    willPresent notification: UNNotification,
                                    withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
            completion([.banner, .list])
        }
    }
}
