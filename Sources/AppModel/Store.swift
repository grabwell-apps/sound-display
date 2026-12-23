import Foundation
import SoundCore

/// The user's choices for one speaker or microphone.
public struct DeviceSettings: Codable, Equatable, Sendable {
    public var name: String?
    public var hidden = false
    /// SF Symbol name chosen by the user (nil = automatic from the device type).
    public var icon: String?
    /// Volume used when the device has no volume control of its own (applied in software).
    public var softVolume: Float = 1
    public var softMuted = false
    public var delayMs: Double = 0
    public var balance: Double = 0
    /// 0 stereo, 1 left of a pair, 2 right of a pair.
    public var role = 0
    public var effects = EffectChain()
    /// Step for keys and scrolling, 0…1 (nil = the general setting).
    public var step: Double?
    /// The last volume seen, restored when the device comes back.
    public var lastVolume: Float?
    public init() {}
}

/// The user's choices for one app's sound.
public struct AppSettings: Codable, Equatable, Sendable {
    public var volume: Float = 1
    public var boost = false
    public var muted = false
    /// Output UID, nil = follow the group.
    public var route: String?
    public var effects = EffectChain()
    public var ignored = false
    public init() {}
    public var isCustom: Bool { volume != 1 || boost || muted || route != nil || !effects.isEmpty }
}

public struct GuardSettings: Codable, Equatable, Sendable {
    public var lockOutput = false
    public var lockInput = false
    public var lockVolume = false
    /// Output UIDs, most wanted first.
    public var priority: [String] = []
    public var inputPriority: [String] = []
    public var showNotice = true
    public init() {}
}

public struct SoundSettings: Codable, Equatable, Sendable {
    public var devices: [String: DeviceSettings] = [:]
    public var apps: [String: AppSettings] = [:]
    /// The speakers playing together, in order (members that are unplugged stay and rejoin).
    public var group: [String] = []
    /// The group before headphones took over, restored when they go.
    public var previousGroup: [String] = []
    public var masterMuted = false
    public var guardSettings = GuardSettings()
    public var autoAlign = true
    public var alertsFollowOutput = true
    public var keepIdleApps = false
    public var step = 0.0625
    /// Display names remembered for devices seen before (so offline group members keep their name).
    public var knownNames: [String: String] = [:]
    /// The user's order of devices in the lists (UIDs; others follow by name).
    public var order: [String] = []
    /// Use a non-Bluetooth microphone so Bluetooth headphones keep full-quality stereo.
    public var keepHeadphonesHQ = false
    public init() {}
}

/// Saves settings as JSON in UserDefaults (a separate suite in tests).
public final class SettingsStore<T: Codable> {
    private let defaults: UserDefaults
    private let key: String
    public init(defaults: UserDefaults = .standard, key: String) { self.defaults = defaults; self.key = key }
    public func load(_ fallback: T) -> T {
        guard let d = defaults.data(forKey: key), let v = try? JSONDecoder().decode(T.self, from: d) else { return fallback }
        return v
    }
    public func save(_ value: T) {
        if let d = try? JSONEncoder().encode(value) { defaults.set(d, forKey: key) }
    }
}

// Settings saved by an older version lack the fields added since. These decoders fill any missing (or unreadable)
// field with its default, so an update never throws the user's settings away.

extension KeyedDecodingContainer {
    func callAsFunction<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? fallback
    }
}

extension DeviceSettings {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        name = c(.name, nil); hidden = c(.hidden, hidden); icon = c(.icon, nil)
        softVolume = c(.softVolume, softVolume); softMuted = c(.softMuted, softMuted)
        delayMs = c(.delayMs, delayMs); balance = c(.balance, balance); role = c(.role, role)
        effects = c(.effects, effects); step = c(.step, nil); lastVolume = c(.lastVolume, nil)
    }
}

extension AppSettings {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        volume = c(.volume, volume); boost = c(.boost, boost); muted = c(.muted, muted)
        route = c(.route, nil); effects = c(.effects, effects); ignored = c(.ignored, ignored)
    }
}

extension GuardSettings {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        lockOutput = c(.lockOutput, lockOutput); lockInput = c(.lockInput, lockInput); lockVolume = c(.lockVolume, lockVolume)
        priority = c(.priority, priority); inputPriority = c(.inputPriority, inputPriority); showNotice = c(.showNotice, showNotice)
    }
}

extension SoundSettings {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        devices = c(.devices, devices); apps = c(.apps, apps); group = c(.group, group)
        previousGroup = c(.previousGroup, previousGroup); masterMuted = c(.masterMuted, masterMuted)
        guardSettings = c(.guardSettings, guardSettings); autoAlign = c(.autoAlign, autoAlign)
        alertsFollowOutput = c(.alertsFollowOutput, alertsFollowOutput); keepIdleApps = c(.keepIdleApps, keepIdleApps)
        step = c(.step, step); knownNames = c(.knownNames, knownNames); order = c(.order, order)
        keepHeadphonesHQ = c(.keepHeadphonesHQ, keepHeadphonesHQ)
    }
}

