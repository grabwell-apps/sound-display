import Foundation
import CoreGraphics
import SoundCore

// MARK: A-26 / R-09: is the menu bar icon on screen?

/// What can be known about the app's own menu bar icon. macOS doesn't say whether a menu bar item is hidden by a
/// crowded menu bar or the notch, and on macOS 27 the items are drawn by another process, so the app only
/// says "may be hidden" from what it can measure, and "can't tell" otherwise.
public enum MenuBarIconVisibility: Equatable, Sendable {
    case visible
    case unknown
    case mayBeHidden(Reason)
    public enum Reason: Equatable, Sendable { case offScreen, notch, covered }

    public var mayBeHidden: Bool { if case .mayBeHidden = self { return true } else { return false } }

    public static func hint(appName: String) -> String {
        "If you can't see the \(appName) icon in the menu bar, it may be hidden by other icons or the camera notch. Hold ⌘ and drag it to the right, closer to the clock, or remove icons you don't need (⌘-drag them out of the menu bar)."
    }
    public var detail: String? {
        switch self {
        case .mayBeHidden(.offScreen): return "The icon is placed outside every screen right now."
        case .mayBeHidden(.notch): return "The icon sits behind the camera notch."
        case .mayBeHidden(.covered): return "macOS reports the icon as not visible."
        default: return nil
        }
    }
}

/// One screen as the check sees it (AppKit coordinates: origin bottom-left).
public struct ScreenArea: Equatable, Sendable {
    public var frame: CGRect
    /// The camera housing at the top, if the screen has one.
    public var notch: CGRect?
    public init(frame: CGRect, notch: CGRect? = nil) { self.frame = frame; self.notch = notch }
}

public enum MenuBarIconCheck {
    /// - Parameters:
    ///   - iconFrame: the icon's window frame on screen, if the app has one to measure.
    ///   - occludedVisible: whether macOS says that window is visible (nil when not known).
    public static func evaluate(iconFrame: CGRect?, occludedVisible: Bool?, screens: [ScreenArea]) -> MenuBarIconVisibility {
        guard let f = iconFrame, f.width > 0, f.height > 0 else { return .unknown }
        let onScreens = screens.filter { $0.frame.intersects(f) }
        if onScreens.isEmpty { return screens.isEmpty ? .unknown : .mayBeHidden(.offScreen) }
        // Only a window in a screen's menu bar strip (the top 50 points) is the icon as drawn; anything else is a
        // placeholder this version of macOS gives the app, and says nothing.
        let inMenuBar = onScreens.contains { s in f.minY >= s.frame.maxY - 50 }
        guard inMenuBar else { return .unknown }
        if onScreens.contains(where: { s in s.notch.map { $0.intersection(f).width >= f.width / 2 } ?? false }) { return .mayBeHidden(.notch) }
        if occludedVisible == false { return .mayBeHidden(.covered) }
        return .visible
    }
}

// MARK: Q-25 update checks

/// A release found by an update check.
public struct UpdateInfo: Equatable, Sendable {
    public var version: String
    public var page: String?
    public var notes: String?
    public init(version: String, page: String? = nil, notes: String? = nil) { self.version = version; self.page = page; self.notes = notes }

    /// Reads the update address's answer: our own JSON ({"version", "page", "notes"}) or a GitHub "latest release".
    public static func parse(_ data: Data) -> UpdateInfo? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let tag = (json["tag_name"] as? String).map { $0.hasPrefix("v") ? String($0.dropFirst()) : $0 }
        guard let version = (json["version"] as? String) ?? tag, !version.isEmpty else { return nil }
        return UpdateInfo(version: version, page: (json["page"] as? String) ?? (json["html_url"] as? String),
                          notes: (json["notes"] as? String) ?? (json["body"] as? String))
    }

    public func isNewer(than current: String) -> Bool { version.compare(current, options: .numeric) == .orderedDescending }

    /// Automatic checks: run at launch and then once a day while the app runs.
    public static let automaticInterval: TimeInterval = 24 * 3600
}

// MARK: N-11 features that need a permission

public enum AppPermission: String, CaseIterable, Sendable {
    case systemAudioRecording, accessibility, notifications
    public var title: String {
        switch self {
        case .systemAudioRecording: return "System Audio Recording"
        case .accessibility: return "Accessibility"
        case .notifications: return "Notifications"
        }
    }
}

/// A feature that only works with a permission, and the version that added it.
public struct PermissionFeature: Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var permission: AppPermission
    public var since: String

    /// Features added after the first public version that need a permission.
    public static let catalogue: [PermissionFeature] = [
        PermissionFeature(id: "speaker-layouts", title: "Speaker layouts, test tones and automatic line-up", permission: .systemAudioRecording, since: "0.2.0"),
        PermissionFeature(id: "headphone-corrections", title: "Headphone corrections and plug-in presets", permission: .systemAudioRecording, since: "0.2.0"),
        PermissionFeature(id: "notifications", title: "Notifications when an update is out or a menu bar icon unlocks", permission: .notifications, since: "0.2.0"),
    ]

    /// After an update (not a first launch), the features new since the version that ran before whose permission
    /// isn't granted and that weren't announced yet.
    public static func toAnnounce(previous: String?, current: String, granted: (AppPermission) -> Bool,
                                  announced: Set<String>, catalogue: [PermissionFeature] = catalogue) -> [PermissionFeature] {
        guard let previous, previous.compare(current, options: .numeric) == .orderedAscending else { return [] }
        return catalogue.filter { f in
            f.since.compare(previous, options: .numeric) == .orderedDescending
                && f.since.compare(current, options: .numeric) != .orderedDescending
                && !granted(f.permission) && !announced.contains(f.id)
        }
    }

    /// The notice's text.
    public static func message(_ features: [PermissionFeature]) -> String {
        let byPermission = Dictionary(grouping: features, by: \.permission)
        let parts = AppPermission.allCases.compactMap { p -> String? in
            guard let list = byPermission[p] else { return nil }
            return "\(list.map(\.title).joined(separator: "; ")) (needs \(p.title))"
        }
        return "New in this version: \(parts.joined(separator: ". ")). You can turn \(features.count == 1 ? "it" : "them") on any time in Settings › Permissions."
    }
}
