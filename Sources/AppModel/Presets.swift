import Foundation
import Combine
import SoundCore
import DisplayCore

/// One output's saved state in a preset.
public struct PresetOutput: Codable, Equatable, Sendable {
    public var volume: Float?
    public var muted = false
    public var delayMs: Double = 0
    public var balance: Double = 0
    public var role = 0
    public var effects = EffectChain()
    public init() {}
}

public struct PresetDisplay: Codable, Equatable, Sendable {
    public var level: Double
    public var upscale = false
    public init(level: Double, upscale: Bool = false) { self.level = level; self.upscale = upscale }
}

/// A saved scene (H-01): outputs and their levels, the microphone, apps, and displays. Not resolution or main display.
public struct Preset: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var name: String
    public var emoji = "🎧"
    /// The speaker group, in order.
    public var outputs: [String] = []
    public var outputStates: [String: PresetOutput] = [:]
    /// The default microphone (not its level or mute). nil = leave the microphone alone.
    public var input: String?
    public var apps: [String: AppSettings] = [:]
    public var displayGroup: [String] = []
    public var displays: [String: PresetDisplay] = [:]
    public var extraDim: Bool?
    public init(name: String) { self.name = name }
}

extension PresetOutput {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        volume = c(.volume, volume); muted = c(.muted, muted); delayMs = c(.delayMs, delayMs); balance = c(.balance, balance)
        role = c(.role, role); effects = c(.effects, effects)
    }
}

extension Preset {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: c(.name, "Preset"))
        id = c(.id, id); emoji = c(.emoji, emoji); outputs = c(.outputs, outputs); outputStates = c(.outputStates, outputStates)
        input = c(.input, input); apps = c(.apps, apps); displayGroup = c(.displayGroup, displayGroup); displays = c(.displays, displays)
        extraDim = c(.extraDim, extraDim)
    }
}

public struct PresetList: Codable, Equatable, Sendable {
    public var presets: [Preset] = []
    /// The last one applied; highlighted only while the scene still matches (H-03).
    public var lastApplied: UUID?
    public init() {}
}

extension PresetList {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        presets = c(.presets, presets); lastApplied = c(.lastApplied, lastApplied)
    }
}

/// What applying a preset did, for the notice (H-02).
public struct PresetResult: Equatable, Sendable {
    public var missingOutputs: [String] = []
    public var missingDisplays: [String] = []
    public var missingInput: String?
    public var isPartial: Bool { !missingOutputs.isEmpty || !missingDisplays.isEmpty || missingInput != nil }
}

@MainActor
public final class PresetModel: ObservableObject {
    private let sound: SoundModel
    private let display: DisplayModel
    private let store: SettingsStore<PresetList>
    @Published public var list: PresetList { didSet { if list != oldValue { store.save(list) } } }
    /// Editor undo, for this session only (H-06).
    @Published public private(set) var undoStack: [PresetList] = []

    public init(sound: SoundModel, display: DisplayModel, defaults: UserDefaults = .standard) {
        self.sound = sound
        self.display = display
        store = SettingsStore(defaults: defaults, key: "Presets")
        list = store.load(PresetList())
    }

    public var presets: [Preset] { list.presets }
    public func preset(_ id: UUID) -> Preset? { list.presets.first { $0.id == id } }
    /// Finds a preset by id string or by a unique name (case-insensitive), for the command line and links.
    public func find(_ key: String) -> [Preset] {
        if let id = UUID(uuidString: key), let p = preset(id) { return [p] }
        let exact = list.presets.filter { $0.name.caseInsensitiveCompare(key) == .orderedSame }
        return exact.isEmpty ? list.presets.filter { $0.name.localizedCaseInsensitiveContains(key) } : exact
    }

    // MARK: Saving

    /// The current scene as a preset.
    public func capture(name: String, emoji: String = "🎧") -> Preset {
        var p = Preset(name: name)
        p.emoji = emoji
        p.outputs = sound.activeGroup
        for uid in p.outputs {
            let ds = sound.deviceSettings(uid)
            var o = PresetOutput()
            o.volume = sound.volume(uid); o.muted = sound.isMuted(uid)
            o.delayMs = ds.delayMs; o.balance = ds.balance; o.role = ds.role; o.effects = ds.effects
            p.outputStates[uid] = o
        }
        p.input = sound.defaultInput
        p.apps = sound.settings.apps.filter { !$0.value.ignored && $0.value.isCustom }
        p.displayGroup = display.activeGroup
        for d in display.displays {
            p.displays[d.uuid] = PresetDisplay(level: display.level(d.uuid), upscale: display.settings(d.uuid).upscale)
        }
        p.extraDim = display.prefs.extraDim
        return p
    }

    @discardableResult public func save(name: String, emoji: String = "🎧") -> Preset {
        let p = capture(name: name, emoji: emoji)
        list.presets.append(p)
        list.lastApplied = p.id
        return p
    }

    /// Replaces a preset's contents with the current scene, keeping its name, emoji and place.
    public func update(_ id: UUID) {
        guard let i = list.presets.firstIndex(where: { $0.id == id }) else { return }
        let old = list.presets[i]
        var p = capture(name: old.name, emoji: old.emoji)
        p.id = old.id
        list.presets[i] = p
    }

    // MARK: Editing (with undo)

    public func edit(_ id: UUID, _ change: (inout Preset) -> Void) {
        guard let i = list.presets.firstIndex(where: { $0.id == id }) else { return }
        undoStack.append(list)
        if undoStack.count > 50 { undoStack.removeFirst() }
        change(&list.presets[i])
    }

    public func rename(_ id: UUID, _ name: String) { edit(id) { $0.name = name } }
    public func setEmoji(_ id: UUID, _ emoji: String) { edit(id) { $0.emoji = emoji } }

    public func delete(_ id: UUID) {
        undoStack.append(list)
        list.presets.removeAll { $0.id == id }
        if list.lastApplied == id { list.lastApplied = nil }
    }

    public func move(_ id: UUID, up: Bool) {
        guard let i = list.presets.firstIndex(where: { $0.id == id }) else { return }
        let j = up ? i - 1 : i + 1
        guard list.presets.indices.contains(j) else { return }
        undoStack.append(list)
        list.presets.swapAt(i, j)
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public func undo() {
        guard let last = undoStack.popLast() else { return }
        list = last
    }

    /// Adds a connected output to a preset with its current level.
    public func addOutput(_ id: UUID, _ uid: String) {
        edit(id) { p in
            guard !p.outputs.contains(uid) else { return }
            p.outputs.append(uid)
            var o = PresetOutput(); o.volume = sound.volume(uid)
            p.outputStates[uid] = o
        }
    }

    public func removeOutput(_ id: UUID, _ uid: String) {
        edit(id) { p in p.outputs.removeAll { $0 == uid }; p.outputStates[uid] = nil }
    }

    // MARK: Applying

    /// How many of the preset's outputs and displays are connected now.
    public func available(_ p: Preset) -> (connected: Int, total: Int) {
        let outs = p.outputs.filter(sound.isConnected).count
        let disp = p.displayGroup.filter { display.display($0) != nil }.count
        return (outs + disp, p.outputs.count + p.displayGroup.count)
    }

    public func canApply(_ p: Preset) -> Bool {
        let a = available(p)
        return a.total == 0 || a.connected > 0
    }

    @discardableResult public func apply(_ id: UUID) -> PresetResult? {
        guard let p = preset(id), canApply(p) else { return nil }
        var result = PresetResult()
        let connected = p.outputs.filter(sound.isConnected)
        result.missingOutputs = p.outputs.filter { !sound.isConnected($0) }
        for uid in p.outputs {
            guard let o = p.outputStates[uid] else { continue }
            sound.edit(uid) { $0.delayMs = o.delayMs; $0.balance = o.balance; $0.role = o.role; $0.effects = o.effects }
        }
        if !connected.isEmpty {
            // Saving the whole list lets missing members rejoin when they come back (the group keeps offline members).
            sound.setGroup(p.outputs)
            for uid in connected {
                guard let o = p.outputStates[uid] else { continue }
                if let v = o.volume { sound.setVolume(uid, v) }
                sound.setMuted(uid, o.muted)
            }
        }
        if let input = p.input {
            if sound.inputs.contains(where: { $0.uid == input }) { sound.selectInput(input) } else { result.missingInput = input }
        }
        for (bundle, a) in p.apps {
            sound.editApp(bundle) { s in let ign = s.ignored; s = a; s.ignored = ign }
        }
        // Apps the preset doesn't mention go back to normal, so the scene is the same each time.
        for bundle in sound.settings.apps.keys where p.apps[bundle] == nil && sound.settings.apps[bundle]?.isCustom == true {
            sound.resetApp(bundle)
        }
        if let ed = p.extraDim { display.prefs.extraDim = ed }
        if !p.displayGroup.isEmpty {
            display.prefs.group = p.displayGroup
            result.missingDisplays = p.displayGroup.filter { display.display($0) == nil }
        }
        for (uuid, d) in p.displays {
            display.edit(uuid) { $0.upscale = d.upscale; $0.level = d.level }
            if display.display(uuid) != nil { display.setLevel(uuid, d.level) }
        }
        sound.applyRouting()
        list.lastApplied = p.id
        return result
    }

    /// Applies one of two presets: the other one if `a` is the current one (Stream Deck / shortcut toggles).
    @discardableResult public func toggle(_ a: UUID, _ b: UUID) -> PresetResult? {
        apply(currentID == a ? b : a)
    }

    // MARK: Current preset

    /// The applied preset while the scene still matches it (H-03).
    public var currentID: UUID? {
        guard let id = list.lastApplied, let p = preset(id), matches(p) else { return nil }
        return id
    }

    public func matches(_ p: Preset) -> Bool {
        let connected = p.outputs.filter(sound.isConnected)
        guard !connected.isEmpty || p.outputs.isEmpty else { return false }
        if Set(sound.activeGroup) != Set(connected) { return false }
        for uid in connected {
            guard let o = p.outputStates[uid] else { continue }
            if let v = o.volume, let now = sound.volume(uid), abs(v - now) > 0.02 { return false }
            let ds = sound.deviceSettings(uid)
            if abs(ds.delayMs - o.delayMs) > 0.5 || abs(ds.balance - o.balance) > 0.02 || ds.role != o.role { return false }
        }
        for (bundle, a) in p.apps {
            guard let now = sound.settings.apps[bundle] else { return false }
            if abs(now.volume - a.volume) > 0.02 || now.muted != a.muted || now.route != a.route { return false }
        }
        for (uuid, d) in p.displays where display.display(uuid) != nil {
            if abs(display.level(uuid) - d.level) > 0.02 { return false }
        }
        return true
    }
}
