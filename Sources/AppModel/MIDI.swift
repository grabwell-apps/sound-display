import Foundation
import Combine
import SoundCore

/// One physical control on a MIDI controller: a CC (knob, fader) or a note (pad, button) on a channel.
public struct MIDIControlKey: Hashable, Codable, Sendable, Identifiable, Comparable {
    public enum Kind: String, Codable, Sendable { case cc, note }
    public var kind: Kind
    public var channel: UInt8   // 0…15
    public var number: UInt8    // 0…127
    public init(_ kind: Kind, channel: UInt8, number: UInt8) { self.kind = kind; self.channel = channel; self.number = number }
    public var id: String { "\(kind.rawValue):\(channel):\(number)" }   // storage key, channel 0-based
    /// How the command line writes it: channels 1…16, as on the controller.
    public var cliID: String { "\(kind.rawValue):\(channel + 1):\(number)" }
    public init?(storageID: String) {
        let p = storageID.split(separator: ":")
        guard p.count == 3, let k = Kind(rawValue: String(p[0])), let c = UInt8(p[1]), let n = UInt8(p[2]) else { return nil }
        self.init(k, channel: c, number: n)
    }
    public var label: String { "\(kind == .cc ? "CC" : "Note") \(number) · ch \(channel + 1)" }
    public static func < (a: Self, b: Self) -> Bool { (a.kind.rawValue, a.channel, a.number) < (b.kind.rawValue, b.channel, b.number) }
}

/// What a MIDI control does (K-05).
public enum MIDITarget: Hashable, Codable, Sendable {
    /// Continuous (knob or fader): a level.
    case masterVolume
    case appVolume([String])      // one app, or several kept in step (summary HUD)
    case focusApp                 // follows the front app: level = its volume, button = its mute
    case deviceVolume(String)
    case brightness
    case displayBrightness(String)
    case micVolume
    /// Button-style: a press.
    case action(ControlAction)
    case muteApps([String])

    public var isContinuous: Bool {
        switch self {
        case .masterVolume, .appVolume, .focusApp, .deviceVolume, .brightness, .displayBrightness, .micVolume: return true
        case .action, .muteApps: return false
        }
    }
}

public struct MIDIBinding: Hashable, Codable, Sendable {
    public var target: MIDITarget
    /// Knob sends steps (endless encoder, 1…63 up, 65…127 down) rather than a position.
    public var relative = false
    public var name: String?
    public init(target: MIDITarget, relative: Bool = false, name: String? = nil) { self.target = target; self.relative = relative; self.name = name }
}

public struct MIDIDeviceSettings: Codable, Equatable, Sendable {
    public var template: String?
    public var bindings: [String: MIDIBinding] = [:]   // keyed by MIDIControlKey.id
    /// Controls seen on this device (so Learn shows them even without a template).
    public var seen: [MIDIControlKey] = []
    public init() {}
}

public enum FaderTakeover: String, Codable, Sendable, CaseIterable {
    /// The fader acts only once moved to the current level (no jumps).
    case pickup
    case immediate
}

public struct MIDIPrefs: Codable, Equatable, Sendable {
    public var enabled = false
    public var takeover: FaderTakeover = .pickup
    public var feedback = true
    public var devices: [String: MIDIDeviceSettings] = [:]   // keyed by device name
    public init() {}
}

extension MIDIDeviceSettings {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        template = c(.template, template); bindings = c(.bindings, bindings); seen = c(.seen, seen)
    }
}

extension MIDIPrefs {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        enabled = c(.enabled, enabled); takeover = c(.takeover, takeover); feedback = c(.feedback, feedback); devices = c(.devices, devices)
    }
}

/// A controller's factory layout: names for its controls (K-03). A template only labels; nothing acts until assigned.
public struct MIDITemplate: Sendable, Identifiable {
    public struct Control: Sendable { public var name: String; public var key: MIDIControlKey; public var relative = false }
    public var id: String { name }
    public var name: String
    /// Words in the device name that pick this template automatically.
    public var match: [String]
    public var controls: [Control]

    static func ccs(_ prefix: String, _ numbers: [UInt8], channel: UInt8 = 0, relative: Bool = false) -> [Control] {
        numbers.enumerated().map { Control(name: "\(prefix) \($0.offset + 1)", key: MIDIControlKey(.cc, channel: channel, number: $0.element), relative: relative) }
    }
    static func notes(_ prefix: String, _ numbers: [UInt8], channel: UInt8 = 0) -> [Control] {
        numbers.enumerated().map { Control(name: "\(prefix) \($0.offset + 1)", key: MIDIControlKey(.note, channel: channel, number: $0.element)) }
    }

    /// Factory-default layouts we are sure of. Other controllers work with MIDI Learn.
    public static let all: [MIDITemplate] = [
        MIDITemplate(name: "Korg nanoKONTROL2", match: ["nanokontrol2"],
                     controls: ccs("Fader", Array(0...7)) + ccs("Knob", Array(16...23)) + ccs("S", Array(32...39))
                        + ccs("M", Array(48...55)) + ccs("R", Array(64...71))
                        + [("Play", 41), ("Stop", 42), ("Rewind", 43), ("Forward", 44), ("Record", 45), ("Cycle", 46),
                           ("Track ◀", 58), ("Track ▶", 59)].map { Control(name: $0.0, key: MIDIControlKey(.cc, channel: 0, number: UInt8($0.1))) }),
        MIDITemplate(name: "Akai LPD8 mk2", match: ["lpd8"],
                     controls: ccs("Knob", Array(70...77)) + notes("Pad", Array(36...43), channel: 9)),
        MIDITemplate(name: "Akai MPK Mini mk3", match: ["mpk mini"],
                     controls: ccs("Knob", Array(70...77)) + notes("Pad", Array(36...51), channel: 9)),
        MIDITemplate(name: "Behringer X-TOUCH MINI", match: ["x-touch mini", "x-touch-mini"],
                     controls: ccs("Knob", Array(1...8), channel: 10) + [Control(name: "Fader", key: MIDIControlKey(.cc, channel: 10, number: 9))]
                        + notes("Button", Array(8...23), channel: 10)),
    ]

    public static func guess(for deviceName: String) -> MIDITemplate? {
        let n = deviceName.lowercased()
        return all.first { $0.match.contains { n.contains($0) } }
    }
}

/// Turns MIDI messages into actions: bindings, Learn, pickup, relative knobs (K-02…K-07).
@MainActor
public final class MIDIModel: ObservableObject {
    private let center: CommandCenter
    private var state: AppState { center.state }
    public var prefs: MIDIPrefs {
        get { state.automation.midi }
        set { state.automation.midi = newValue }
    }
    /// Devices macOS sees now (names).
    @Published public var connected: [String] = []
    /// Learning on this device: the next control moved is reported in `learned`.
    @Published public var learning: String?
    @Published public private(set) var learned: MIDIControlKey?
    /// Last control moved per device (highlight in the list).
    @Published public private(set) var lastMoved: [String: MIDIControlKey] = [:]
    /// Pickup: whether a fader has caught the level since it was assigned or the level changed elsewhere.
    private var caught: [String: Bool] = [:]
    private var lastValue: [String: Double] = [:]
    /// Front app for Focus App (set by MacApp from NSWorkspace).
    public var frontApp: () -> String? = { nil }
    /// Called with what changed, for the HUD.
    public var onChange: ((_ kind: String) -> Void)?

    public init(center: CommandCenter) { self.center = center }

    public func settings(_ device: String) -> MIDIDeviceSettings {
        if let s = prefs.devices[device] { return s }
        var s = MIDIDeviceSettings()
        s.template = MIDITemplate.guess(for: device)?.name
        return s
    }

    public func edit(_ device: String, _ change: (inout MIDIDeviceSettings) -> Void) {
        var s = settings(device); change(&s); prefs.devices[device] = s
    }

    public func bind(_ device: String, _ key: MIDIControlKey, _ binding: MIDIBinding?) {
        edit(device) { $0.bindings[key.id] = binding }
        caught["\(device)|\(key.id)"] = false
    }

    public func startLearn(_ device: String) { learning = device; learned = nil }
    public func stopLearn() { learning = nil }

    /// All controls to list for a device: the template's, then any others seen.
    public func controls(_ device: String) -> [(name: String, key: MIDIControlKey, relative: Bool)] {
        let s = settings(device)
        let t = MIDITemplate.all.first { $0.name == s.template }
        var list = t?.controls.map { (name: $0.name, key: $0.key, relative: $0.relative) } ?? []
        for k in s.seen.sorted() where !list.contains(where: { $0.key == k }) { list.append((name: k.label, key: k, relative: false)) }
        return list
    }

    /// One MIDI 1.0 channel message from `device`.
    public func handle(device: String, status: UInt8, data1: UInt8, data2: UInt8) {
        guard prefs.enabled else { return }
        let type = status & 0xF0, ch = status & 0x0F
        let key: MIDIControlKey
        let value: Double
        let pressed: Bool
        switch type {
        case 0xB0: key = MIDIControlKey(.cc, channel: ch, number: data1); value = Double(data2) / 127; pressed = data2 >= 64
        case 0x90 where data2 > 0: key = MIDIControlKey(.note, channel: ch, number: data1); value = Double(data2) / 127; pressed = true
        case 0x80, 0x90: return // note off: buttons act on press only
        default: return
        }
        lastMoved[device] = key
        if !settings(device).seen.contains(key) { edit(device) { $0.seen.append(key) } }
        if learning == device { learned = key; learning = nil; return }
        guard let b = settings(device).bindings[key.id] else { return }
        if b.target.isContinuous && key.kind == .cc {
            if b.relative {
                let raw = Int(data2)
                let steps = raw == 0 || raw == 64 ? 0 : raw < 64 ? raw : raw - 128
                step(b.target, steps: steps)
            } else {
                level(b.target, value, device: device, key: key)
            }
        } else if pressed {
            press(b.target)
        }
    }

    // MARK: Doing it

    private func current(_ t: MIDITarget) -> Double? {
        let s = state.sound, d = state.display
        switch t {
        case .masterVolume: return Double(s.masterVolume)
        case .appVolume(let ids): return ids.first.map { Double(s.settings.apps[$0]?.volume ?? 1) }
        case .focusApp: return frontApp().map { Double(s.settings.apps[$0]?.volume ?? 1) }
        case .deviceVolume(let uid): return s.volume(uid).map(Double.init)
        case .brightness: return d.groupLevel
        case .displayBrightness(let uuid): return min(1, d.level(uuid))
        case .micVolume: return s.defaultInput.flatMap(s.inputVolume).map(Double.init)
        case .action, .muteApps: return nil
        }
    }

    private func set(_ t: MIDITarget, _ v: Double) {
        let s = state.sound, d = state.display
        let v = max(0, min(1, v))
        switch t {
        case .masterVolume:
            if s.masterMuted && v > 0 { s.setMasterMuted(false) }
            s.setMasterVolume(Float(v)); onChange?("volume")
        case .appVolume(let ids):
            // Several apps move together by the same amount, keeping their differences.
            let base = Double(s.settings.apps[ids.first ?? ""]?.volume ?? 1)
            for id in ids { s.setAppVolume(id, Float(Double(s.settings.apps[id]?.volume ?? 1) + (v - base))) }
            onChange?(ids.count == 1 ? "app:\(ids[0])" : "apps:\(ids.joined(separator: ","))")
        case .focusApp:
            guard let id = frontApp() else { return }
            s.setAppVolume(id, Float(v)); onChange?("app:\(id)")
        case .deviceVolume(let uid): s.setVolume(uid, Float(v)); onChange?("volume")
        case .brightness: d.setGroupLevel(v); onChange?("brightness")
        case .displayBrightness(let uuid): d.setLevel(uuid, v); onChange?("brightness")
        case .micVolume: if let i = s.defaultInput { s.setInputVolume(i, Float(v)); onChange?("input") }
        case .action, .muteApps: break
        }
    }

    private func level(_ t: MIDITarget, _ v: Double, device: String, key: MIDIControlKey) {
        let id = "\(device)|\(key.id)"
        defer { lastValue[id] = v }
        if prefs.takeover == .pickup, let cur = current(t) {
            if caught[id] != true {
                // Caught when the fader comes close to the level, or passes over it between two messages.
                let prev = lastValue[id]
                let crossed = prev.map { ($0 - cur) * (v - cur) <= 0 } ?? false
                guard abs(v - cur) <= 0.03 || crossed else { return }
                caught[id] = true
            } else if abs(v - cur) > 0.12, let prev = lastValue[id], abs(prev - cur) > 0.06 {
                // Something else moved the level a lot since: pick it up again.
                caught[id] = false
                return
            }
        }
        set(t, v)
    }

    private func step(_ t: MIDITarget, steps: Int) {
        guard steps != 0, let cur = current(t) else { return }
        set(t, cur + Double(steps) * 0.01 * 2)
    }

    private func press(_ t: MIDITarget) {
        let s = state.sound
        switch t {
        case .action(let a):
            if let k = center.perform(a) { onChange?(k) }
        case .muteApps(let ids):
            let mute = !ids.allSatisfy { s.settings.apps[$0]?.muted ?? false }
            for id in ids { s.setAppMuted(id, mute) }
            onChange?("apps:\(ids.joined(separator: ","))")
        case .focusApp:
            guard let id = frontApp() else { return }
            s.setAppMuted(id, !(s.settings.apps[id]?.muted ?? false)); onChange?("app:\(id)")
        case .masterVolume: s.setMasterMuted(!s.masterMuted); onChange?("volume")
        case .appVolume(let ids):
            for id in ids { s.setAppMuted(id, !(s.settings.apps[id]?.muted ?? false)) }
            onChange?("apps:\(ids.joined(separator: ","))")
        case .deviceVolume(let uid): s.setMuted(uid, !s.isMuted(uid)); onChange?("volume")
        case .micVolume: if let i = s.defaultInput { s.setInputMuted(i, !s.inputMuted(i)); onChange?("input") }
        case .brightness, .displayBrightness: break
        }
    }
}
