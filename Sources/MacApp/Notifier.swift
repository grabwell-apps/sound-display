import AppKit
import UserNotifications
import AppModel

/// macOS notifications through the system's notification centre (N-10). Clicking one opens its link: a web page,
/// or "settings:<page>" for a page of Settings.
@MainActor
final class SystemNotificationCenter: NSObject, SystemNotifier, UNUserNotificationCenterDelegate {
    /// Opens "settings:<page>" links.
    var openSettings: ((SettingsPage) -> Void)?
    /// The notification centre needs a real app bundle (not a bare executable).
    private var center: UNUserNotificationCenter? { Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current() }

    override init() {
        super.init()
        center?.delegate = self
    }

    func authorization(_ done: @escaping @MainActor (NotificationAuthorization) -> Void) {
        guard let center else { done(.denied); return }
        center.getNotificationSettings { s in
            let status: NotificationAuthorization
            switch s.authorizationStatus {
            case .notDetermined: status = .notDetermined
            case .denied: status = .denied
            default: status = .allowed
            }
            DispatchQueue.main.async { done(status) }
        }
    }

    func requestAuthorization(_ done: @escaping @MainActor (Bool) -> Void) {
        guard let center else { done(false); return }
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in DispatchQueue.main.async { done(granted) } }
    }

    func post(id: String, title: String, body: String, link: String?) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if let link { content.userInfo = ["link": link] }
        center?.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    // Shown even while the app is in front (it's a menu bar app; Settings may be open).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let link = response.notification.request.content.userInfo["link"] as? String
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if let link { self.open(link) }
            }
            completionHandler()
        }
    }

    private func open(_ link: String) {
        if link.hasPrefix("settings:") {
            openSettings?(SettingsPage(rawValue: String(link.dropFirst("settings:".count))) ?? .general)
        } else if let url = URL(string: link), url.scheme == "https" {
            NSWorkspace.shared.open(url)
        }
    }
}
