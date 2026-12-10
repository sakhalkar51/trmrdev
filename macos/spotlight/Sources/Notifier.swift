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
        UNUserNotificationCenter.current().add(request(title, body))
    }

    /// post(), awaited to the end: for Spotlight's Workspace action, which
    /// runs with the app in the background and is suspended the moment
    /// perform() returns — a fire-and-forget add never reached the system,
    /// so set up, suspend and kill from Spotlight said nothing. Asks for
    /// permission first too: an app launched only by Spotlight has never
    /// run setUp().
    static func deliver(_ title: String, _ body: String = "") async {
        let center = UNUserNotificationCenter.current()
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        try? await center.add(request(title, body))
    }

    private static func request(_ title: String, _ body: String) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        return UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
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
