import Foundation
import Combine
import SoundCore

/// Which virtual inputs Input Mix makes (E-07).
public enum InputMixMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Only "Grabwell Mix Input": everything blended to stereo.
    case stereo
    /// The stereo Mix Input plus "Grabwell Split Input" (microphones, then the apps on their own channels).
    case combinedAndSeparate
    public var id: String { rawValue }
    public var title: String { self == .stereo ? "Stereo" : "Combined and separate" }
}

public struct InputMixPrefs: Codable, Equatable, Sendable {
    /// Apps ticked for the mix (bundle ids).
    public var apps: [String] = []
    public var mics: [String] = []
    public var appGain: Float = 1
    public var appMuted = false
    public var micGains: [String: Float] = [:]
    public var micMuted: [String: Bool] = [:]
    /// Saved source setups (E-04).
    public var presets: [String: InputMixSetup] = [:]
    /// Both inputs by default, as before E-07.
    public var mode: InputMixMode = .combinedAndSeparate
    public init() {}
}

public struct InputMixSetup: Codable, Equatable, Sendable {
    public var apps: [String]
    public var mics: [String]
    public var appGain: Float
    public var micGains: [String: Float]
}

extension InputMixPrefs {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        apps = c(.apps, apps); mics = c(.mics, mics); appGain = c(.appGain, appGain); appMuted = c(.appMuted, appMuted)
        micGains = c(.micGains, micGains); micMuted = c(.micMuted, micMuted); presets = c(.presets, presets)
        mode = c(.mode, mode)
    }
}

/// One Input Mix meter (E-06). Levels are linear peaks: 1 = 0 dBFS.
public struct MixMeter: Equatable, Sendable {
    /// After gain and mute.
    public var level: Float = 0
    /// The incoming signal before gain and mute (sources only; nil for groups).
    public var activity: Float?
    /// The highest level lately: held for `MixMeters.holdSeconds`, then it falls to the level.
    public var heldPeak: Float = 0
    /// Went over 0 dBFS since the clipping history was last cleared.
    public var clipped = false
    public init() {}

    /// Decibels relative to full scale, floored at −60.
    public static func dBFS(_ v: Float) -> Double { v <= 0.001 ? -60 : max(-60, 20 * log10(Double(v))) }
    /// "−12 dB", "+1.5 dB", "−∞".
    public static func text(_ v: Float) -> String {
        let d = dBFS(v)
        if d <= -60 { return "−∞" }
        let s = abs(d) < 10 ? String(format: "%.1f", abs(d)) : String(format: "%.0f", abs(d))
        return (d >= 0.05 ? "+" : d <= -0.05 ? "−" : "") + s + " dB"
    }
    /// Some signal is coming in (above −60 dBFS).
    public var isActive: Bool { (activity ?? level) > 0.001 }
}

/// The meters' keys: each source ("apps", a microphone's uid) and the three groups.
public enum MixMeters {
    public static let appsGroup = "group:apps"
    public static let micsGroup = "group:mics"
    public static let combined = "group:combined"
    public static let groups = [appsGroup, micsGroup, combined]
    public static let holdSeconds: TimeInterval = 2
}

/// Input Mix (E-02…E-05): tick apps and microphones, Start, and record "Grabwell Mix Input" (stereo blend) or
/// "Grabwell Split Input" (microphones, then the apps on their own channels) in any recorder or meeting app.
/// After a restart the ticked list is kept but nothing captures until Start.
@MainActor
public final class InputMixModel: ObservableObject {
    private let sound: SoundModel
    public let engine: InputMixEngine
    private let store: SettingsStore<InputMixPrefs>
    @Published public var prefs: InputMixPrefs { didSet { if prefs != oldValue { store.save(prefs); push() } } }
    @Published public private(set) var running = false
    @Published public private(set) var problem: String?
    @Published public var testTone = false { didSet { push() } }
    private let permission: () -> AudioCapturePermission.State
    /// Meters with held peaks and clip flags (E-06). Not published: the card redraws them on its own clock, and
    /// the clip history keeps recording while the card is hidden.
    public private(set) var meters: [String: MixMeter] = [:]
    private var heldAt: [String: Date] = [:]
    private var meterTimer: Timer?

    public init(sound: SoundModel, engine: InputMixEngine, defaults: UserDefaults = .standard,
                permission: @escaping () -> AudioCapturePermission.State = { AudioCapturePermission.state }) {
        self.sound = sound
        self.engine = engine
        self.permission = permission
        store = SettingsStore(defaults: defaults, key: "InputMix")
        prefs = store.load(InputMixPrefs())
    }

    /// Microphones and inputs that can be mixed (never our own virtual inputs).
    public var availableMics: [AudioDevice] { sound.visibleInputs.filter { !$0.isOurs } }
    /// Apps that can be ticked: the ones making sound now, plus ticked ones that aren't.
    public var availableApps: [(id: String, name: String, running: Bool)] {
        var list = (sound.apps + sound.ignoredApps).map { (id: $0.bundleID, name: $0.name, running: true) }
        for id in prefs.apps where !list.contains(where: { $0.id == id }) { list.append((id: id, name: id, running: false)) }
        return list
    }

    public func toggleApp(_ id: String) {
        if prefs.apps.contains(id) { prefs.apps.removeAll { $0 == id } } else { prefs.apps.append(id) }
        if running { restart() }
    }

    public func toggleMic(_ uid: String) {
        if prefs.mics.contains(uid) { prefs.mics.removeAll { $0 == uid } } else { prefs.mics.append(uid) }
        if running { restart() }
    }

    public var canStart: Bool { !prefs.apps.isEmpty || !prefs.mics.isEmpty }

    /// Changes which inputs are made (E-07); a running mix restarts with them.
    public func setMode(_ m: InputMixMode) {
        guard m != prefs.mode else { return }
        prefs.mode = m
        if running { restart() }
    }

    func plan() -> InputMixPlan {
        var p = InputMixPlan()
        p.split = prefs.mode == .combinedAndSeparate
        let ticked = Set(prefs.apps)
        p.appPIDs = (sound.apps + sound.ignoredApps).filter { ticked.contains($0.bundleID) }.flatMap(\.pids)
        p.mics = prefs.mics.filter(sound.isConnected)
        p.appGain = prefs.appGain; p.appMuted = prefs.appMuted
        p.micGains = prefs.micGains; p.micMuted = prefs.micMuted
        p.testTone = testTone
        return p
    }

    @discardableResult public func start() -> Bool {
        guard canStart else { problem = "Tick at least one app or microphone."; return false }
        if !prefs.apps.isEmpty && permission() != .granted {
            problem = "Capturing apps needs System Audio Recording (Settings › Permissions)."
            return false
        }
        running = engine.start(plan())
        problem = running ? nil : (engine.problem ?? "Input Mix couldn't start.")
        // The mixing helper's own sound must stay out of the speakers' engine.
        sound.rebuildEngine()
        if running { startMeters() }
        return running
    }

    public func stop() {
        engine.stop()
        running = false
        stopMeters()
        sound.rebuildEngine()
    }

    private func restart() {
        engine.stop(); running = engine.start(plan()); problem = running ? nil : engine.problem
        if running { startMeters() } else { stopMeters() }
    }

    private func push() { if running { engine.update(plan()) } }

    public func levels() -> [String: Float] { engine.levels() }

    // MARK: Meters (E-06)

    /// Reads the engine's levels into the meters: held peaks, and clip flags that stay until cleared.
    @discardableResult public func readMeters(now: Date = Date()) -> [String: MixMeter] {
        let raw = engine.levels()
        var keys = Set(MixMeters.groups)
        if !prefs.apps.isEmpty { keys.insert("apps") }
        keys.formUnion(prefs.mics)
        for k in keys {
            var m = meters[k] ?? MixMeter()
            m.level = raw[k] ?? 0
            m.activity = k.hasPrefix("group:") ? nil : (raw["activity:" + k] ?? m.level)
            if m.level >= m.heldPeak {
                m.heldPeak = m.level; heldAt[k] = now
            } else if now.timeIntervalSince(heldAt[k] ?? .distantPast) > MixMeters.holdSeconds {
                m.heldPeak = m.level; heldAt[k] = now
            }
            if m.level > 1 { m.clipped = true }
            meters[k] = m
        }
        for k in meters.keys where !keys.contains(k) { meters[k] = nil; heldAt[k] = nil }
        return meters
    }

    public func meter(_ key: String) -> MixMeter { meters[key] ?? MixMeter() }
    public var anyClipped: Bool { meters.values.contains(where: \.clipped) }

    /// "Clear all clipping history": resets every clip flag; the sound isn't changed.
    public func clearClipping() {
        for k in meters.keys { meters[k]?.clipped = false }
        objectWillChange.send()
    }

    /// Double-click on a fader: back to 0 dB (unity gain).
    public func resetGain(_ source: String) {
        if source == "apps" { prefs.appGain = 1 } else { prefs.micGains[source] = 1 }
    }

    private func startMeters() {
        meterTimer?.invalidate()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.readMeters() }
        }
    }

    private func stopMeters() {
        meterTimer?.invalidate(); meterTimer = nil
        for k in meters.keys { meters[k]?.level = 0; meters[k]?.activity = 0; meters[k]?.heldPeak = 0 }
    }

    // MARK: Setups (E-04)

    public func saveSetup(_ name: String) {
        prefs.presets[name] = InputMixSetup(apps: prefs.apps, mics: prefs.mics, appGain: prefs.appGain, micGains: prefs.micGains)
    }

    public func loadSetup(_ name: String) {
        guard let s = prefs.presets[name] else { return }
        prefs.apps = s.apps; prefs.mics = s.mics; prefs.appGain = s.appGain; prefs.micGains = s.micGains
        if running { restart() }
    }
}
