import Foundation
import Combine
import SoundCore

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
    }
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

    func plan() -> InputMixPlan {
        var p = InputMixPlan()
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
        return running
    }

    public func stop() {
        engine.stop()
        running = false
        sound.rebuildEngine()
    }

    private func restart() { engine.stop(); running = engine.start(plan()); problem = running ? nil : engine.problem }

    private func push() { if running { engine.update(plan()) } }

    public func levels() -> [String: Float] { engine.levels() }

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
