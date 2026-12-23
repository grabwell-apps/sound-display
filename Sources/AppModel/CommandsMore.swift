import Foundation
import DisplayCore

/// Virtual displays and shortcuts from the command line.
extension CommandCenter {
    func virtual(_ a: [String], dry: Bool) -> CommandResult {
        let d = state.display
        let list: () -> JSON = { .array(d.prefs.virtuals.map { .object(["id": .string($0.id.uuidString), "name": .string($0.name), "width": .number(Double($0.width)), "height": .number(Double($0.height)), "hidpi": .bool($0.hiDPI)]) }) }
        switch a.first?.lowercased() {
        case nil, "list":
            let text = d.prefs.virtuals.isEmpty ? "No virtual displays." : d.prefs.virtuals.map { "\($0.name)  \($0.width) × \($0.height)\($0.hiDPI ? " HiDPI" : "")   [\($0.id.uuidString)]" }.joined(separator: "\n")
            return CommandResult(.ok, text, .object(["virtuals": list()]))
        case "add":
            let size = (a.count > 1 ? a[1] : "").lowercased().split(whereSeparator: { $0 == "x" || $0 == "×" }).compactMap { Int($0) }
            guard size.count == 2, (640...7680).contains(size[0]), (480...4320).contains(size[1]) else {
                return .fail(.invalidArguments, "virtual add <width>x<height> [hidpi], e.g. virtual add 1920x1080")
            }
            let hidpi = a.dropFirst(2).contains { $0.lowercased() == "hidpi" }
            let spec = VirtualDisplaySpec(name: "Virtual \(size[0])×\(size[1])", width: size[0], height: size[1], hiDPI: hidpi)
            if dry { return plan("add \(spec.name)\(hidpi ? " HiDPI" : "").", ["name": .string(spec.name)]) }
            guard d.addVirtual(spec) else { return .fail(.unavailable, "macOS didn't allow a virtual display.") }
            return CommandResult(.ok, "Added \(spec.name)", .object(["id": .string(spec.id.uuidString), "name": .string(spec.name)]))
        case "remove":
            guard a.count > 1 else { return .fail(.invalidArguments, "virtual remove <name|id>") }
            switch find(a[1], in: d.prefs.virtuals, id: { $0.id.uuidString }, name: \.name) {
            case .none: return notFound("virtual display", a[1])
            case .many(let ids): return ambiguous("virtual display", a[1], ids)
            case .one(let v):
                if dry { return plan("remove \(v.name).", ["id": .string(v.id.uuidString)]) }
                d.removeVirtual(v)
                return CommandResult(.ok, "Removed \(v.name)", .object(["id": .string(v.id.uuidString)]))
            }
        default: return .fail(.invalidArguments, "virtual <list|add WxH [hidpi]|remove <name>>")
        }
    }

    func shortcut(_ a: [String], dry: Bool) -> CommandResult {
        switch a.first?.lowercased() {
        case nil, "list":
            let list = state.automation.shortcuts
            let text = list.isEmpty ? "No shortcuts." : list.map { "\($0.combo.display)  \(state.title($0.action))   [\($0.action.id)]" }.joined(separator: "\n")
            return CommandResult(.ok, text, .object(["shortcuts": .array(list.map { .object(["action": .string($0.action.id), "keys": .string($0.combo.display)]) })]))
        case "add":
            guard a.count > 2, let action = ControlAction(id: a[1]) else {
                return .fail(.invalidArguments, "shortcut add <action> <keys>. Actions: " + ControlAction.Kind.allCases.map(\.rawValue).joined(separator: ", ") + " (add :<id> for an app, speaker, display or preset).")
            }
            guard !action.needsTarget || action.target != nil else { return .fail(.invalidArguments, "\(action.kind.rawValue) needs a target, e.g. \(action.kind.rawValue):<id>.") }
            guard let combo = KeyCombo(parsing: a[2]) else { return .fail(.invalidArguments, "Keys like ctrl+option+down or cmd+shift+f5 (a modifier is needed unless it's a function key).") }
            if dry { return plan("set \(combo.display) to \(state.title(action)).", ["action": .string(action.id), "keys": .string(combo.display)]) }
            state.automation.shortcuts.removeAll { $0.action == action || $0.combo.keyCode == combo.keyCode && $0.combo.modifiers == combo.modifiers }
            state.automation.shortcuts.append(ShortcutBinding(action: action, combo: combo))
            return CommandResult(.ok, "\(combo.display): \(state.title(action))", .object(["action": .string(action.id), "keys": .string(combo.display)]))
        case "remove":
            guard a.count > 1, let action = ControlAction(id: a[1]) else { return .fail(.invalidArguments, "shortcut remove <action>") }
            guard state.automation.shortcuts.contains(where: { $0.action == action }) else { return notFound("shortcut", a[1]) }
            if dry { return plan("remove the shortcut for \(state.title(action)).", ["action": .string(action.id)]) }
            state.automation.shortcuts.removeAll { $0.action == action }
            return CommandResult(.ok, "Removed the shortcut for \(state.title(action))", .object(["action": .string(action.id)]))
        default: return .fail(.invalidArguments, "shortcut <list|add <action> <keys>|remove <action>>")
        }
    }
}

extension KeyCombo {
    /// "ctrl+option+down", "cmd+shift+k", "f5" (virtual key codes of a US layout; Carbon modifier values).
    public init?(parsing text: String) {
        var mods: UInt32 = 0
        var symbols = ""
        var key: (UInt32, String)?
        let keys: [String: (UInt32, String)] = [
            "up": (126, "↑"), "down": (125, "↓"), "left": (123, "←"), "right": (124, "→"), "space": (49, "Space"),
            "return": (36, "↩"), "enter": (36, "↩"), "tab": (48, "⇥"), "delete": (51, "⌫"), "escape": (53, "⎋"), "esc": (53, "⎋"),
            "f1": (122, "F1"), "f2": (120, "F2"), "f3": (99, "F3"), "f4": (118, "F4"), "f5": (96, "F5"), "f6": (97, "F6"),
            "f7": (98, "F7"), "f8": (100, "F8"), "f9": (101, "F9"), "f10": (109, "F10"), "f11": (103, "F11"), "f12": (111, "F12"),
            "f13": (105, "F13"), "f14": (107, "F14"), "f15": (113, "F15"), "f16": (106, "F16"), "f17": (64, "F17"), "f18": (79, "F18"), "f19": (80, "F19"),
            "a": (0, "A"), "s": (1, "S"), "d": (2, "D"), "f": (3, "F"), "h": (4, "H"), "g": (5, "G"), "z": (6, "Z"), "x": (7, "X"),
            "c": (8, "C"), "v": (9, "V"), "b": (11, "B"), "q": (12, "Q"), "w": (13, "W"), "e": (14, "E"), "r": (15, "R"), "y": (16, "Y"),
            "t": (17, "T"), "1": (18, "1"), "2": (19, "2"), "3": (20, "3"), "4": (21, "4"), "6": (22, "6"), "5": (23, "5"), "9": (25, "9"),
            "7": (26, "7"), "8": (28, "8"), "0": (29, "0"), "o": (31, "O"), "u": (32, "U"), "i": (34, "I"), "p": (35, "P"), "l": (37, "L"),
            "j": (38, "J"), "k": (40, "K"), "n": (45, "N"), "m": (46, "M"),
        ]
        var c = "", o = "", sh = "", cm = ""
        for part in text.lowercased().split(separator: "+").map(String.init) {
            switch part {
            case "ctrl", "control", "⌃": mods |= 4096; c = "⌃"
            case "opt", "option", "alt", "⌥": mods |= 2048; o = "⌥"
            case "shift", "⇧": mods |= 512; sh = "⇧"
            case "cmd", "command", "⌘": mods |= 256; cm = "⌘"
            default:
                guard key == nil, let k = keys[part] else { return nil }
                key = k
            }
        }
        guard let key else { return nil }
        symbols = c + o + sh + cm
        let isFunction = key.1.hasPrefix("F") && key.1.count > 1
        guard mods != 0 || isFunction else { return nil }
        self.init(keyCode: key.0, modifiers: mods, display: symbols + key.1)
    }
}

/// MIDI from the command line: switch it on, bind controls (K-02…K-05).
extension CommandCenter {
    static let midiTargets = "volume, brightness, focus, mic, app:<bundle id>[,<bundle id>…], mute-apps:<ids>, device:<output id>, display:<display id>, action:<shortcut action>"

    func midiTarget(_ s: String) -> MIDITarget? {
        let parts = s.split(separator: ":", maxSplits: 1).map(String.init)
        let arg = parts.count > 1 ? parts[1] : ""
        let list = arg.split(separator: ",").map(String.init)
        switch parts[0].lowercased() {
        case "volume": return .masterVolume
        case "brightness": return .brightness
        case "focus": return .focusApp
        case "mic": return .micVolume
        case "app": return list.isEmpty ? nil : .appVolume(list)
        case "mute-apps": return list.isEmpty ? nil : .muteApps(list)
        case "device": return arg.isEmpty ? nil : .deviceVolume(arg)
        case "display": return arg.isEmpty ? nil : .displayBrightness(arg)
        case "action": return ControlAction(id: arg).map { .action($0) }
        default: return nil
        }
    }

    func midiControl(_ s: String) -> MIDIControlKey? {
        let p = s.lowercased().split(separator: ":").map(String.init)
        guard p.count == 3, let ch = UInt8(p[1]), (1...16).contains(ch), let n = UInt8(p[2]), n < 128 else { return nil }
        switch p[0] {
        case "cc": return MIDIControlKey(.cc, channel: ch - 1, number: n)
        case "note": return MIDIControlKey(.note, channel: ch - 1, number: n)
        default: return nil
        }
    }

    func midi(_ a: [String], dry: Bool) -> CommandResult {
        switch a.first?.lowercased() {
        case nil, "status":
            let m = state.automation.midi
            var lines = ["MIDI \(m.enabled ? "on" : "off"), faders: \(m.takeover.rawValue)"]
            var devs: [String: JSON] = [:]
            for (name, d) in m.devices.sorted(by: { $0.key < $1.key }) where !d.bindings.isEmpty {
                lines.append("\(name):")
                var b: [String: JSON] = [:]
                for (k, v) in d.bindings.sorted(by: { $0.key < $1.key }) {
                    let shown = MIDIControlKey(storageID: k)?.cliID ?? k
                    lines.append("  \(shown) → \(v.target)\(v.relative ? " (relative)" : "")")
                    b[shown] = .string("\(v.target)")
                }
                devs[name] = .object(b)
            }
            return CommandResult(.ok, lines.joined(separator: "\n"), .object(["enabled": .bool(m.enabled), "takeover": .string(m.takeover.rawValue), "devices": .object(devs)]))
        case "on", "off":
            let on = a[0].lowercased() == "on"
            if dry { return plan("turn MIDI \(on ? "on" : "off").", ["enabled": .bool(on)]) }
            state.automation.midi.enabled = on
            return CommandResult(.ok, "MIDI \(on ? "on" : "off")", .object(["enabled": .bool(on)]))
        case "bind":
            guard a.count >= 4 else { return .fail(.invalidArguments, "midi bind <device> <cc:ch:n|note:ch:n> <target> [relative]. Targets: \(Self.midiTargets)") }
            guard let key = midiControl(a[2]) else { return .fail(.invalidArguments, "Controls look like cc:1:7 (CC 7 on channel 1) or note:10:36.") }
            guard let target = midiTarget(a[3]) else { return .fail(.invalidArguments, "Unknown target “\(a[3])”. Targets: \(Self.midiTargets)") }
            let binding = MIDIBinding(target: target, relative: a.dropFirst(4).contains { $0.lowercased() == "relative" })
            if dry { return plan("bind \(key.label) on \(a[1]) to \(target).", ["device": .string(a[1]), "control": .string(key.cliID)]) }
            state.automation.midi.devices[a[1], default: MIDIDeviceSettings()].bindings[key.id] = binding
            return CommandResult(.ok, "\(a[1]) \(key.label) → \(target)", .object(["device": .string(a[1]), "control": .string(key.cliID)]))
        case "unbind":
            guard a.count >= 3, let key = midiControl(a[2]) else { return .fail(.invalidArguments, "midi unbind <device> <cc:ch:n|note:ch:n>") }
            guard state.automation.midi.devices[a[1]]?.bindings[key.id] != nil else { return notFound("MIDI binding", "\(a[1]) \(a[2])") }
            if dry { return plan("unbind \(key.label) on \(a[1]).", ["device": .string(a[1]), "control": .string(key.cliID)]) }
            state.automation.midi.devices[a[1]]?.bindings[key.id] = nil
            return CommandResult(.ok, "Unbound \(a[1]) \(key.label)", .object(["device": .string(a[1]), "control": .string(key.cliID)]))
        default:
            return .fail(.invalidArguments, "midi <status|on|off|bind …|unbind …>")
        }
    }
}
