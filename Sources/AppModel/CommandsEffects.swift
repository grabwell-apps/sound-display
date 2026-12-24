import Foundation
import SoundCore

/// Headphone correction from the catalogue, effect chains, plug-in bypass and Prepare Audio Processing from the
/// command line (M12).
extension CommandCenter {
    /// An output or an app, for commands that work on either chain.
    func effectTarget(_ key: String) -> (SoundModel.EffectTarget, String)? {
        let s = state.sound
        if case .one(let d) = find(key, in: s.outputs, id: \.uid, name: { s.name($0.uid) }) { return (.output(d.uid), s.name(d.uid)) }
        if case .one(let a) = find(key, in: s.apps + s.ignoredApps, id: \.bundleID, name: \.name) { return (.app(a.bundleID), a.name) }
        if s.settings.apps[key] != nil { return (.app(key), key) }
        return nil
    }

    func correction(_ a: [String], dry: Bool) -> CommandResult {
        let s = state.sound
        let usage = "correction <search <text>|apply <output> <preset id or number>|remove <output>>"
        guard let action = a.first?.lowercased() else { return .fail(.invalidArguments, usage) }
        switch action {
        case "search", "find":
            let text = a.dropFirst().joined(separator: " ")
            guard !text.isEmpty else { return .fail(.invalidArguments, "correction search <brand, model or creator>") }
            guard let cat = state.corrections.load() else { return .fail(.unavailable, state.corrections.error ?? "No catalogue.") }
            let groups = cat.search(text, limit: 20)
            if groups.isEmpty { return CommandResult(.ok, "No headphones match “\(text)”.", .object(["results": .array([])])) }
            var lines: [String] = []
            var json: [JSON] = []
            for g in groups {
                lines.append(g.product.fullName)
                for p in g.presets.prefix(8) {
                    lines.append("  \(p.id)  (\(p.index))  \(p.creator)\(p.details.isEmpty ? "" : " · \(p.details)")")
                }
                if g.presets.count > 8 { lines.append("  … \(g.presets.count - 8) more") }
                json.append(.object(["headphone": .string(g.product.fullName), "presets": .array(g.presets.map { p in
                    .object(["id": .string(p.id), "index": .number(Double(p.index)), "creator": .string(p.creator),
                             "details": .string(p.details), "bands": .number(Double(p.bands.count))])
                })]))
            }
            lines.append("Presets from \(cat.source.name) (\(cat.source.license)), credited to their creators.")
            return CommandResult(.ok, lines.joined(separator: "\n"), .object(["results": .array(json), "source": .string(cat.source.url)]))
        case "apply", "remove":
            guard a.count >= 2 else { return .fail(.invalidArguments, usage) }
            let dev: AudioDevice
            switch find(a[1], in: s.outputs, id: \.uid, name: { s.name($0.uid) }) {
            case .none: return notFound("output", a[1])
            case .many(let ids): return ambiguous("output", a[1], ids)
            case .one(let d): dev = d
            }
            let n = s.name(dev.uid)
            if action == "remove" {
                guard s.correctionSlot(dev.uid) != nil else { return CommandResult(.ok, "\(n) has no headphone correction.", .object(["id": .string(dev.uid)])) }
                if dry { return plan("remove \(n)'s headphone correction.", ["id": .string(dev.uid)]) }
                s.removeCorrection(dev.uid)
                return CommandResult(.ok, "\(n): headphone correction removed", .object(["id": .string(dev.uid)]))
            }
            guard a.count >= 3 else { return .fail(.invalidArguments, usage) }
            guard let cat = state.corrections.load() else { return .fail(.unavailable, state.corrections.error ?? "No catalogue.") }
            guard let p = cat.preset(a[2]) else {
                return .fail(.notFound, "No catalogue preset “\(a[2])”. \(n) keeps its current correction. Find ids with `correction search`.")
            }
            let effect = cat.effect(for: p)
            let title = "\(cat.product(of: p).fullName) by \(p.creator)"
            let o: [String: JSON] = ["id": .string(dev.uid), "preset": .string(p.id), "creator": .string(p.creator)]
            if dry { return plan("make \(title) \(n)'s headphone correction.", o) }
            s.applyCorrection(effect, to: dev.uid)
            return CommandResult(.ok, "\(n): \(title)\(p.details.isEmpty ? "" : " (\(p.details))"), from \(cat.source.name) (\(cat.source.license))", .object(o))
        default:
            return .fail(.invalidArguments, usage)
        }
    }

    func effectsCommand(_ a: [String], dry: Bool) -> CommandResult {
        let s = state.sound
        let usage = "effects <list|bypass-plugins|restore> <output or app> [on|off|toggle|number]"
        guard a.count >= 2 else { return .fail(.invalidArguments, usage) }
        guard let (target, n) = effectTarget(a[1]) else { return notFound("output or app", a[1]) }
        let chain = s.effects(target)
        switch a[0].lowercased() {
        case "list":
            var lines = ["Effects on \(n)\(chain.unitsBypassed ? " (plug-ins bypassed)" : "")"]
            if chain.slots.isEmpty { lines.append("  none") }
            var json: [JSON] = []
            for (i, slot) in chain.slots.enumerated() {
                let state = slot.bypass ? "off" : chain.isSkipped(slot) ? "bypassed" : "on"
                lines.append("  \(i + 1). \(slot.effect.title): \(state)")
                json.append(.object(["number": .number(Double(i + 1)), "title": .string(slot.effect.title), "on": .bool(!slot.bypass),
                                     "skipped": .bool(chain.isSkipped(slot)), "restorable": .bool(slot.added != nil)]))
            }
            return CommandResult(.ok, lines.joined(separator: "\n"), .object(["effects": .array(json), "pluginsBypassed": .bool(chain.unitsBypassed)]))
        case "bypass-plugins", "bypass":
            guard chain.hasUnits else { return .fail(.unavailable, "\(n) has no Audio Unit plug-ins.") }
            guard let on = toggleValue(a.count > 2 ? a[2] : nil, current: chain.unitsBypassed) else { return .fail(.invalidArguments, "Use on, off or toggle.") }
            if dry { return plan("\(on ? "bypass" : "stop bypassing") every plug-in on \(n).", ["pluginsBypassed": .bool(on)]) }
            s.setUnitsBypassed(target, on)
            return CommandResult(.ok, "\(n): plug-ins \(on ? "bypassed (still editable)" : "on again")", .object(["pluginsBypassed": .bool(on)]))
        case "restore":
            guard a.count > 2, let i = Int(a[2]), chain.slots.indices.contains(i - 1) else {
                return .fail(.invalidArguments, "effects restore <output or app> <number from effects list>")
            }
            let slot = chain.slots[i - 1]
            if dry { return plan("restore “\(slot.effect.title)” on \(n) to its added settings.", ["number": .number(Double(i))]) }
            if let err = s.restoreAddedSettings(target, slot: slot.id) { return .fail(.unavailable, err) }
            return CommandResult(.ok, "\(n): “\(slot.effect.title)” back to its added settings", .object(["number": .number(Double(i))]))
        default:
            return .fail(.invalidArguments, usage)
        }
    }

    func outputPrepare(_ dev: AudioDevice, _ a: [String], dry: Bool) -> CommandResult {
        let s = state.sound
        let n = s.name(dev.uid)
        guard let on = toggleValue(a.first, current: s.deviceSettings(dev.uid).prepareProcessing) else { return .fail(.invalidArguments, "Use on, off or toggle.") }
        if dry { return plan("turn Prepare Audio Processing \(on ? "on" : "off") for \(n).", ["id": .string(dev.uid), "prepared": .bool(on)]) }
        s.setPrepareProcessing(dev.uid, on)
        var text = "\(n): Prepare Audio Processing \(on ? "on" : "off")"
        if on, !s.canProcess { text += "\nIt takes effect once System Audio Recording is allowed." }
        return CommandResult(.ok, text, .object(["id": .string(dev.uid), "prepared": .bool(on)]))
    }
}
