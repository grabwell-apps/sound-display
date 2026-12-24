import Foundation
import SoundCore
import DisplayCore

/// Something a shortcut, MIDI control or Stream Deck key can do (J-01, K-05). Saved as its `id`.
public struct ControlAction: Hashable, Codable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case panel, volumeUp, volumeDown, mute
        case frontUp, frontDown, frontMute
        case appUp, appDown, appMute
        case deviceUp, deviceDown, deviceMute
        case brightnessUp, brightnessDown
        case displayUp, displayDown
        case preset, micMute
        case playPause, nextTrack, previousTrack
        case nextInput, previousInput
        case nextPreset, previousPreset
    }
    public var kind: Kind
    /// App bundle id, device uid, display uuid or preset id, for the kinds that need one.
    public var target: String?
    public init(_ kind: Kind, _ target: String? = nil) { self.kind = kind; self.target = target }
    public var id: String { target.map { "\(kind.rawValue):\($0)" } ?? kind.rawValue }

    public init?(id: String) {
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        guard let k = Kind(rawValue: parts[0]) else { return nil }
        self.init(k, parts.count > 1 ? parts[1] : nil)
    }

    public var needsTarget: Bool {
        switch kind {
        case .appUp, .appDown, .appMute, .deviceUp, .deviceDown, .deviceMute, .displayUp, .displayDown, .preset: return true
        default: return false
        }
    }
}

public struct KeyCombo: Hashable, Codable, Sendable {
    /// Virtual key code (kVK_…).
    public var keyCode: UInt32
    /// Carbon modifier flags (cmdKey, optionKey, controlKey, shiftKey).
    public var modifiers: UInt32
    /// What the user sees, e.g. "⌃⌥↑".
    public var display: String
    public init(keyCode: UInt32, modifiers: UInt32, display: String) { self.keyCode = keyCode; self.modifiers = modifiers; self.display = display }
}

public struct ShortcutBinding: Hashable, Codable, Sendable, Identifiable {
    public var action: ControlAction
    public var combo: KeyCombo
    public var id: String { action.id }
    public init(action: ControlAction, combo: KeyCombo) { self.action = action; self.combo = combo }
}

public struct AutomationPrefs: Codable, Equatable, Sendable {
    /// The command line and MCP may connect (J-07). Off until the user turns it on.
    public var localControl = false
    public var shortcuts: [ShortcutBinding] = []
    public var midi = MIDIPrefs()
    /// How the volume and brightness keys are taken over (J-14).
    public var keys = KeyTakeoverPrefs()
    public init() {}
}

extension AutomationPrefs {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        localControl = c(.localControl, localControl); shortcuts = c(.shortcuts, shortcuts); midi = c(.midi, midi)
        keys = c(.keys, keys)
    }
}

extension CommandCenter {
    public func title(_ a: ControlAction) -> String { state.title(a) }
}

extension AppState {
    /// What an action is called in lists and the HUD.
    public func title(_ a: ControlAction) -> String {
        let state = self
        let s = state.sound, d = state.display
        let t = a.target ?? ""
        let app = s.apps.first { $0.bundleID == t }?.name ?? t
        switch a.kind {
        case .panel: return "Show or hide the panel"
        case .volumeUp: return "Volume up"
        case .volumeDown: return "Volume down"
        case .mute: return "Mute everything"
        case .frontUp: return "Playing app: volume up"
        case .frontDown: return "Playing app: volume down"
        case .frontMute: return "Playing app: mute"
        case .appUp: return "\(app): volume up"
        case .appDown: return "\(app): volume down"
        case .appMute: return "\(app): mute"
        case .deviceUp: return "\(s.name(t)): volume up"
        case .deviceDown: return "\(s.name(t)): volume down"
        case .deviceMute: return "\(s.name(t)): mute"
        case .brightnessUp: return "Brightness up"
        case .brightnessDown: return "Brightness down"
        case .displayUp: return "\(d.name(t)): brighter"
        case .displayDown: return "\(d.name(t)): dimmer"
        case .preset: return "Apply \(UUID(uuidString: t).flatMap { state.presets.preset($0) }?.name ?? "preset")"
        case .micMute: return "Mute the microphone"
        case .playPause: return "Play or pause"
        case .nextTrack: return "Next track"
        case .previousTrack: return "Previous track"
        case .nextInput: return "Next input device"
        case .previousInput: return "Previous input device"
        case .nextPreset: return "Next preset"
        case .previousPreset: return "Previous preset"
        }
    }
}

extension CommandCenter {
    /// Runs a button-style action (a key press, a MIDI button). Returns what changed, for the HUD ("volume",
    /// "brightness", "app:<id>", "input", "preset"), or nil.
    @discardableResult
    public func perform(_ a: ControlAction, fine: Bool = false) -> String? {
        let s = state.sound, d = state.display
        let t = a.target ?? ""
        let step = s.step() / (fine ? 4 : 1)
        func appStep(_ id: String, up: Bool) { s.setAppVolume(id, (s.settings.apps[id]?.volume ?? 1) + (up ? step : -step)) }
        switch a.kind {
        case .panel: return "panel"
        case .volumeUp, .volumeDown:
            if s.masterMuted { s.setMasterMuted(false) }
            s.nudgeMaster(up: a.kind == .volumeUp, fine: fine); return "volume"
        case .mute: s.setMasterMuted(!s.masterMuted); return "volume"
        case .frontUp, .frontDown, .frontMute:
            guard let id = s.playingApp?.bundleID else { return nil }
            if a.kind == .frontMute { s.setAppMuted(id, !(s.settings.apps[id]?.muted ?? false)) } else { appStep(id, up: a.kind == .frontUp) }
            return "app:\(id)"
        case .appUp, .appDown: appStep(t, up: a.kind == .appUp); return "app:\(t)"
        case .appMute: s.setAppMuted(t, !(s.settings.apps[t]?.muted ?? false)); return "app:\(t)"
        case .deviceUp, .deviceDown:
            guard let v = s.volume(t) else { return nil }
            s.setVolume(t, v + (a.kind == .deviceUp ? 1 : -1) * s.step(t) / (fine ? 4 : 1)); return "volume"
        case .deviceMute: s.setMuted(t, !s.isMuted(t)); return "volume"
        case .brightnessUp, .brightnessDown:
            guard d.keysCanAdjust else { return nil }
            d.nudgeKeys(up: a.kind == .brightnessUp, fine: fine); return "brightness"
        case .displayUp, .displayDown:
            guard d.display(t) != nil else { return nil }
            d.nudge(t, up: a.kind == .displayUp, fine: fine); return "brightness"
        case .preset:
            guard let id = UUID(uuidString: t), let p = state.presets.preset(id) else { return nil }
            let r = state.presets.apply(id)
            if let r, r.isPartial { s.notice = "\(p.name) applied; some members aren't connected." }
            return r == nil ? nil : "preset"
        case .micMute:
            guard let i = s.defaultInput else { return nil }
            s.setInputMuted(i, !s.inputMuted(i)); return "input"
        case .playPause: state.playback.command(.playPause); return nil
        case .nextTrack: state.playback.command(.next); return nil
        case .previousTrack: state.playback.command(.previous); return nil
        case .nextInput, .previousInput:
            return s.stepInput(forward: a.kind == .nextInput) == nil ? nil : "input"
        case .nextPreset, .previousPreset:
            guard let p = state.presets.stepTarget(forward: a.kind == .nextPreset), let r = state.presets.apply(p.id) else { return nil }
            if r.isPartial { s.notice = "\(p.name) applied; some members aren't connected." }
            return "preset"
        }
    }
}
