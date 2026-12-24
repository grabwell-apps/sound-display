import Foundation
import SoundCore

/// Layouts, channel tools, alert sounds, offline outputs and the processing fallback from the command line (M11).
extension CommandCenter {
    static func role(_ s: String) -> SpeakerRole? {
        switch s.lowercased() {
        case "unassigned", "none", "full", "stereo", "l+r": return .full
        case "fl", "left", "l", "front-left": return .frontLeft
        case "fr", "right", "r", "front-right": return .frontRight
        case "c", "center", "centre": return .center
        case "ls", "left-surround", "surround-left": return .surroundLeft
        case "rs", "right-surround", "surround-right": return .surroundRight
        case "sub", "subwoofer", "lfe": return .subwoofer
        default: return nil
        }
    }

    static func layoutValue(_ s: String) -> SpeakerLayout? {
        switch s.lowercased() {
        case "stereo", "2.0", "2": return .stereo
        case "4.0", "quad", "4": return .quad
        case "5.1", "surround", "surround51", "5": return .surround51
        default: return nil
        }
    }

    func outputChannels(_ action: String, _ dev: AudioDevice, _ a: [String], dry: Bool) -> CommandResult {
        let s = state.sound
        let n = s.name(dev.uid), id = JSON.string(dev.uid)
        switch action {
        case "role":
            guard let raw = a.first, let r = Self.role(raw) else { return .fail(.invalidArguments, "output role <device> <unassigned|fl|fr|c|ls|rs|sub>") }
            guard r == .full || s.settings.layout.roles.contains(r) else {
                return .fail(.invalidArguments, "\(s.settings.layout.title) has no \(r.title). Change the layout first (layout 4.0 or layout 5.1).")
            }
            if dry { return plan("make \(n) \(r.title).", ["id": id, "role": .string(r.title)]) }
            s.setRole(dev.uid, r)
            var text = "\(n): \(r.title)"
            if let note = s.layoutNote { text += "\n" + note }
            return CommandResult(.ok, text, .object(["id": id, "role": .string(r.title), "active": .bool(s.effectiveRole(dev.uid) == r)]))
        case "swap":
            guard let on = toggleValue(a.first, current: s.deviceSettings(dev.uid).swapChannels) else { return .fail(.invalidArguments, "Use on, off or toggle.") }
            if dry { return plan("\(on ? "swap" : "unswap") left and right on \(n).", ["id": id, "swapped": .bool(on)]) }
            s.setSwapChannels(dev.uid, on)
            return CommandResult(.ok, "\(n): left and right \(on ? "swapped" : "normal")", .object(["id": id, "swapped": .bool(on)]))
        case "channels", "channel":
            if a.first?.lowercased() == "reset" {
                if dry { return plan("reset \(n)'s channels.", ["id": id]) }
                s.resetChannels(dev.uid)
                return CommandResult(.ok, "\(n): default channels", .object(["id": id]))
            }
            let nums = a.prefix(2).compactMap { Int($0) }
            let count = dev.outputChannels
            guard nums.count >= 1, nums.allSatisfy({ (1...max(1, count)).contains($0) }) else {
                return .fail(.invalidArguments, "output channels <device> <left> [right], 1–\(count), or reset")
            }
            let l = nums[0], r = nums.count > 1 ? nums[1] : nums[0]
            if dry { return plan("play \(n)'s left on channel \(l) and right on channel \(r).", ["id": id, "left": .number(Double(l)), "right": .number(Double(r))]) }
            s.setPhysicalChannels(dev.uid, left: l, right: r)
            return CommandResult(.ok, "\(n): left → channel \(l), right → channel \(r)", .object(["id": id, "left": .number(Double(l)), "right": .number(Double(r))]))
        case "test":
            if dry { return plan("play a test tone on \(n)'s left, then right channel.", ["id": id]) }
            if let err = s.startChannelTest(dev.uid) { return .fail(.unavailable, err) }
            return CommandResult(.ok, "Testing \(n): left, then right", .object(["id": id]))
        default:
            return .fail(.invalidArguments, "output <role|swap|channels|test> <device> …")
        }
    }

    func layout(_ a: [String], dry: Bool) -> CommandResult {
        let s = state.sound
        let describe: () -> CommandResult = {
            let roles = s.effectiveRoles
            var lines = ["Layout: \(s.settings.layout.title)"]
            for r in s.settings.layout.roles {
                lines.append("  \(r.title): \(roles.first { $0.value == r }.map { s.name($0.key) } ?? "—")")
            }
            if let note = s.layoutNote { lines.append(note) }
            let json: [String: JSON] = ["layout": .string(s.settings.layout.rawValue),
                                        "roles": .object(roles.reduce(into: [:]) { $0[$1.value.title] = .string($1.key) })]
            return CommandResult(.ok, lines.joined(separator: "\n"), .object(json))
        }
        guard let verb = a.first?.lowercased() else { return describe() }
        switch verb {
        case "swap":
            if dry { return plan("swap the left and right speakers.", [:]) }
            s.swapSides(); return describe()
        case "clear":
            if dry { return plan("clear every speaker role.", [:]) }
            s.clearRoles(); return describe()
        case "test":
            if dry { return plan("play a test tone on each speaker of the layout.", [:]) }
            if let err = s.startChannelTest(nil) { return .fail(.unavailable, err) }
            return CommandResult(.ok, "Testing the layout: \(s.channelTest?.steps.map(\.label).joined(separator: ", ") ?? "")")
        default:
            guard let l = Self.layoutValue(verb) else { return .fail(.invalidArguments, "layout [stereo|4.0|5.1|swap|clear|test]") }
            if dry { return plan("use \(l.title).", ["layout": .string(l.rawValue)]) }
            s.setLayout(l); return describe()
        }
    }

    func alert(_ a: [String], dry: Bool) -> CommandResult {
        let s = state.sound
        var i = 0
        var did: [String] = []
        while i < a.count {
            let key = a[i].lowercased(), value = i + 1 < a.count ? a[i + 1] : nil
            switch key {
            case "output":
                guard let value else { return .fail(.invalidArguments, "alert output <device|follow|system>") }
                let target: AlertTarget
                switch value.lowercased() {
                case "follow", "sound", "same": target = .followSound
                case "system", "macos": target = .system
                default:
                    switch find(value, in: s.outputs, id: \.uid, name: { s.name($0.uid) }) {
                    case .none: return notFound("output", value)
                    case .many(let ids): return ambiguous("output", value, ids)
                    case .one(let d): target = .device(d.uid)
                    }
                }
                if !dry { s.setAlertTarget(target) }
                did.append("alerts on \(describe(target))")
            case "volume":
                guard let l = level(value) else { return .fail(.invalidArguments, "alert volume <0-100|+n|-n>") }
                s.refreshAlertVolume()
                guard let cur = s.alertVolume else { return .fail(.unavailable, "macOS's alert volume can't be read.") }
                let v = apply(l, to: Double(cur))
                if !dry { s.setAlertVolume(Float(v)) }
                did.append("alert volume \(pct(v))")
            default:
                return .fail(.invalidArguments, "alert [output <device|follow|system>] [volume <0-100|+n|-n>]")
            }
            i += 2
        }
        if dry { return plan(did.joined(separator: ", ") + ".", [:]) }
        s.refreshAlertVolume()
        let on = s.alertDevice.map(s.name) ?? "—"
        var o: [String: JSON] = ["target": .string(describe(s.alertTarget)), "device": s.alertDevice.map(JSON.string) ?? .null]
        if let v = s.alertVolume { o["volume"] = .number((Double(v) * 100).rounded()) }
        return CommandResult(.ok, "Alerts play on \(on) (\(describe(s.alertTarget)))\(s.alertVolume.map { ", alert volume \(pct(Double($0)))" } ?? "")", .object(o))
    }

    private func describe(_ t: AlertTarget) -> String {
        switch t {
        case .followSound: return "follows the sound output"
        case .system: return "macOS's choice"
        case .device(let uid): return state.sound.name(uid)
        }
    }

    func offline(_ a: [String], dry: Bool) -> CommandResult {
        let s = state.sound
        if a.first?.lowercased() == "forget" {
            guard a.count > 1 else { return .fail(.invalidArguments, "offline forget <device>") }
            switch find(a[1], in: s.offlineOutputs, id: { $0 }, name: { s.name($0) }) {
            case .none: return notFound("offline output", a[1])
            case .many(let ids): return ambiguous("offline output", a[1], ids)
            case .one(let uid):
                if dry { return plan("forget \(s.name(uid)).", ["id": .string(uid)]) }
                let n = s.name(uid)
                s.forgetDevice(uid)
                return CommandResult(.ok, "Forgot \(n)", .object(["id": .string(uid)]))
            }
        }
        let off = s.offlineOutputs
        let text = off.isEmpty ? "Every known output is connected." : off.map { uid in
            "\(s.name(uid)) (Offline output\(s.lastSampleRate(uid).map { String(format: ", last %g kHz", $0 / 1000) } ?? ""))\(s.settings.group.contains(uid) ? ", rejoins the group" : "")   [\(uid)]"
        }.joined(separator: "\n")
        return CommandResult(.ok, text, .object(["offline": .array(off.map(JSON.string))]))
    }

    func retry(dry: Bool) -> CommandResult {
        let s = state.sound
        guard s.fallback != nil else { return CommandResult(.ok, "Audio processing is fine; nothing to retry.") }
        if dry { return plan("try audio processing again.", [:]) }
        s.retryProcessing()
        if let f = s.fallback { return .fail(.unavailable, f.text(s)) }
        return CommandResult(.ok, "Audio processing is back")
    }
}
