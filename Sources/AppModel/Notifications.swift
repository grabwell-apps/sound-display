import Foundation
import Combine

/// Whether macOS lets the app post notifications (N-10).
public enum NotificationAuthorization: String, Sendable {
    case notDetermined, allowed, denied
}

/// macOS notifications (N-10). The app uses the system's notification centre; tests use `RecordingNotifier`.
@MainActor
public protocol SystemNotifier: AnyObject {
    func authorization(_ done: @escaping @MainActor (NotificationAuthorization) -> Void)
    /// Shows macOS's own question; `done` gets whether notifications are now allowed.
    func requestAuthorization(_ done: @escaping @MainActor (Bool) -> Void)
    /// Posts one notification. `link` opens when it's clicked: a web page, or "settings:<page>" for a Settings page.
    func post(id: String, title: String, body: String, link: String?)
}

/// A stand-in that records what would have been shown; nothing reaches macOS.
@MainActor
public final class RecordingNotifier: SystemNotifier {
    public var status: NotificationAuthorization
    /// What macOS's question would answer.
    public var grantOnRequest: Bool
    public private(set) var requests = 0
    public private(set) var posted: [(id: String, title: String, body: String, link: String?)] = []
    public init(status: NotificationAuthorization = .notDetermined, grantOnRequest: Bool = true) {
        self.status = status; self.grantOnRequest = grantOnRequest
    }
    public func authorization(_ done: @escaping @MainActor (NotificationAuthorization) -> Void) { done(status) }
    public func requestAuthorization(_ done: @escaping @MainActor (Bool) -> Void) {
        requests += 1
        status = grantOnRequest ? .allowed : .denied
        done(grantOnRequest)
    }
    public func post(id: String, title: String, body: String, link: String?) { posted.append((id, title, body, link)) }
}

/// Sends the app's notifications, asking macOS for permission only the first time one is needed.
@MainActor
public final class NotificationModel: ObservableObject {
    public let notifier: SystemNotifier
    /// As last checked.
    @Published public private(set) var authorization: NotificationAuthorization = .notDetermined
    /// A notification couldn't be shown because they're off for the app: Settings says how to turn them on.
    @Published public private(set) var missedOne = false

    public init(notifier: SystemNotifier) {
        self.notifier = notifier
        refresh()
    }

    public func refresh() { notifier.authorization { [weak self] in self?.authorization = $0 } }

    /// Posts a notification; asks for permission first if macOS hasn't asked yet. `done` says whether it was posted
    /// (when it wasn't, the caller may show the news another way).
    public func send(id: String, title: String, body: String, link: String? = nil, done: (@MainActor (Bool) -> Void)? = nil) {
        notifier.authorization { [weak self] status in
            guard let self else { return }
            self.authorization = status
            switch status {
            case .allowed:
                self.notifier.post(id: id, title: title, body: body, link: link); done?(true)
            case .denied:
                self.missedOne = true; done?(false)
            case .notDetermined:
                self.notifier.requestAuthorization { granted in
                    self.authorization = granted ? .allowed : .denied
                    if granted { self.notifier.post(id: id, title: title, body: body, link: link) } else { self.missedOne = true }
                    done?(granted)
                }
            }
        }
    }

    /// "Allow Notifications" in Settings › Permissions (macOS asks only once; after that, System Settings).
    public func ask() {
        notifier.requestAuthorization { [weak self] granted in self?.authorization = granted ? .allowed : .denied }
    }

    /// The hint shown when notifications are off for the app.
    public static func offHint(appName: String) -> String {
        "Notifications are off for \(appName). To get them, open System Settings › Notifications › \(appName) and turn on Allow Notifications."
    }
}

/// Pages of System Settings the app opens (only from buttons the user clicks).
public enum SystemSettingsLinks {
    /// Control Center: where macOS's own Sound icon is shown or hidden in the menu bar (A-26).
    public static let controlCenter = "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension"
    public static func notifications(bundleID: String) -> String {
        "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(bundleID)"
    }
}
