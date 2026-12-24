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
    /// A `SpeakerRole` raw value: 0 full stereo (unassigned), 1 front left, 2 front right, 3 centre, 4 left
    /// surround, 5 right surround, 6 subwoofer. Older versions saved 0/1/2 with the same meaning.
    public var role = 0
    public var effects = EffectChain()
    /// Step for keys and scrolling, 0…1 (nil = the general setting).
    public var step: Double?
    /// The last volume seen, restored when the device comes back.
    public var lastVolume: Float?
    /// Left and right change places on this speaker (B-23).
    public var swapChannels = false
    /// Physical channels (1-based) for left and right; nil = the device's own stereo pair (B-23).
    public var leftChannel: Int?
    public var rightChannel: Int?
    /// Prepare Audio Processing (D-10): keep this output in the running engine whenever it's connected, so turning
    /// effects on or adding it to the group causes no gap (a little more latency, and the engine keeps running).
    public var prepareProcessing = false
    public init() {}
    public var speakerRole: SpeakerRole { SpeakerRole(rawValue: role) ?? .full }
    /// True when the channel tools changed something "Reset Channels" would undo.
    public var hasChannelChanges: Bool { swapChannels || leftChannel != nil || rightChannel != nil }
}

/// A device seen before, remembered so it stays listed while it's offline (B-21).
public struct KnownDevice: Codable, Equatable, Sendable {
    public var name: String
    public var hasOutput: Bool
    public var hasInput: Bool
    public var transport: Transport
    /// The sample rate it used when last seen.
    public var sampleRate: Double
    public init(name: String, hasOutput: Bool, hasInput: Bool, transport: Transport, sampleRate: Double) {
        self.name = name; self.hasOutput = hasOutput; self.hasInput = hasInput; self.transport = transport; self.sampleRate = sampleRate
    }
    public init(_ d: AudioDevice) {
        self.init(name: d.name, hasOutput: d.hasOutput, hasInput: d.hasInput, transport: d.transport, sampleRate: d.sampleRate)
    }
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
    /// Stereo pair or surround layout for speakers with roles (B-22).
    public var layout = SpeakerLayout.stereo
    /// Where alert sounds play when they don't follow the sound output (B-20); nil = leave macOS's choice.
    public var alertOutput: String?
    /// Devices seen before, so offline ones stay listed (B-21).
    public var knownDevices: [String: KnownDevice] = [:]
    /// List outputs that aren't connected in the Outputs card (B-21).
    public var showOfflineOutputs = true
    public init() {}
}

/// Saves settings as JSON in UserDefaults (a separate suite in tests).
///
/// With `keepUnreadable` (presets and sound settings, which hold the effects, O-05): when saved data exists but can't
/// be read at all, it's left untouched and nothing is saved over it (`isBlocked`) until the user chooses to start
/// fresh. Without it, unreadable data is replaced by the defaults, as before.
public final class SettingsStore<T: Codable> {
    private let defaults: UserDefaults
    private let key: String
    private let keepUnreadable: Bool
    /// The saved data couldn't be read and is being kept: saving does nothing.
    public private(set) var isBlocked = false
    public init(defaults: UserDefaults = .standard, key: String, keepUnreadable: Bool = false) {
        self.defaults = defaults; self.key = key; self.keepUnreadable = keepUnreadable
    }
    public func load(_ fallback: T) -> T {
        guard let obj = defaults.object(forKey: key) else { return fallback }
        guard let d = obj as? Data, let v = try? JSONDecoder().decode(T.self, from: d) else {
            if keepUnreadable { isBlocked = true }
            return fallback
        }
        return v
    }
    public func save(_ value: T) {
        guard !isBlocked else { return }
        if let d = try? JSONEncoder().encode(value) { defaults.set(d, forKey: key) }
    }
    /// The user's choice: replace what couldn't be read with `value` and save from now on.
    public func startFresh(with value: T) {
        isBlocked = false
        save(value)
    }
}

// Settings saved by an older version lack the fields added since. These decoders fill any missing (or unreadable)
// field with its default, so an update never throws the user's settings away.

extension KeyedDecodingContainer {
    func callAsFunction<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? fallback
    }
    /// For items kept whole when they can't be read (presets, O-05): a missing field takes its default, but a field
    /// that is there and can't be read makes the whole item unreadable, so nothing in it is lost by a later save.
    func strict<T: Decodable>(_ key: Key, _ fallback: T) throws -> T {
        guard contains(key), !((try? decodeNil(forKey: key)) ?? false) else { return fallback }
        return try decode(T.self, forKey: key)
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
        swapChannels = c(.swapChannels, swapChannels); leftChannel = c(.leftChannel, nil); rightChannel = c(.rightChannel, nil)
        prepareProcessing = c(.prepareProcessing, prepareProcessing)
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
        layout = c(.layout, layout); alertOutput = c(.alertOutput, nil)
        knownDevices = c(.knownDevices, knownDevices); showOfflineOutputs = c(.showOfflineOutputs, showOfflineOutputs)
    }
}

