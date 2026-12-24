import Foundation
import SoundCore
import DisplayCore
@_exported import ControlProtocol

/// Every action the outside world can take, in one place (J-04, J-06, J-09, J-10).
@MainActor
public final class CommandCenter {
    nonisolated public static let protocolVersion = controlProtocolVersion
    let state: AppState
    /// Extra checks for `doctor` that only the app knows (permissions, local control); filled in by MacApp.
    public var doctorChecks: () -> [(name: String, ok: Bool, detail: String)] = { [] }
    /// Called after a command that changed a level, so the app can show its HUD.
    public var onChange: ((_ kind: String) -> Void)?

    public init(state: AppState) { self.state = state }

    public static let usage = """
    status                                  what's playing where, levels, presets, displays
    doctor                                  checks permissions and the connection
    watch                                   one line of JSON for every change
    volume <0-100|+n|-n>                    the speaker group's volume
    mute [on|off|toggle]                    mute everything
    brightness [display <name>] <0-100|+n|-n>
    brightness method [together|individually]   what the brightness keys and controllers move
    display <issues|retry <display>|keep <display>>   displays that weren't put back as they were
    preset <name|id|next|previous>          apply a preset, or step through them in order
    preset overwrite <name|id>              replace a preset's contents with the current settings
    output <toggle|only|mute|volume> <device> [value]
    output role <device> <unassigned|fl|fr|c|ls|rs|sub>   speaker role in the layout
    output swap <device> [on|off|toggle]    swap left and right on one speaker
    output channels <device> <left> <right>|reset   physical channels (1-based)
    output test <device>                    a quiet tone on its left, then right channel
    output prepare <device> [on|off|toggle] keep it ready for effects (no gap; a little latency)
    layout [stereo|4.0|5.1|swap|clear|test] speaker layout for stereo pairs and surround
    alert [output <device|follow|system>] [volume <0-100|+n|-n>]   alert sounds
    offline [forget <device>]               outputs that aren't connected
    retry                                   try audio processing again after it stopped
    correction search <text>                headphone corrections by brand, model or creator
    correction apply <output> <preset id>   make a catalogue preset the output's correction
    correction remove <output>              remove the output's headphone correction
    effects list <output|app>               the effect chain, numbered
    effects bypass-plugins <output|app> [on|off|toggle]   skip every Audio Unit (still editable)
    effects restore <output|app> <number>   put an effect back to how it was when added
    input <select|volume|mute> <device> [value]
    input <next|previous>                   step the microphone through the inputs
    app <volume|mute|boost|reset> <app> [value]
    media <play-pause|play|pause|next|previous|seek> [seconds]
    virtual <list|add WxH [hidpi]|remove <name>>   virtual displays
    shortcut <list|add <action> <keys>|remove <action>>   e.g. shortcut add volumeDown ctrl+option+down
    midi <status|on|off|bind <device> <cc:ch:n|note:ch:n> <target> [relative]|unbind <device> <control>>
    """

    public func run(_ req: CommandRequest) -> CommandResult {
        guard req.protocolVersion == Self.protocolVersion else {
            return .fail(.protocolMismatch, "This command line speaks version \(req.protocolVersion) and the app speaks \(Self.protocolVersion). Reinstall it from Settings › Controllers.")
        }
        var args = req.args
        if let i = args.firstIndex(of: "--") { args.remove(at: i) }
        guard let cmd = args.first?.lowercased() else { return .fail(.invalidArguments, "No command.\n" + Self.usage) }
        let rest = Array(args.dropFirst())
        switch cmd {
        case "status": return status()
        case "doctor": return doctor()
        case "volume": return volume(rest, dry: req.dryRun)
        case "mute": return mute(rest, dry: req.dryRun)
        case "brightness": return brightness(rest, dry: req.dryRun)
        case "preset": return preset(rest, dry: req.dryRun)
        case "output": return output(rest, dry: req.dryRun)
        case "input": return input(rest, dry: req.dryRun)
        case "app": return app(rest, dry: req.dryRun)
        case "media": return media(rest, dry: req.dryRun)
        case "virtual": return virtual(rest, dry: req.dryRun)
        case "display", "displays": return displayCommand(rest, dry: req.dryRun)
        case "shortcut": return shortcut(rest, dry: req.dryRun)
        case "midi": return midi(rest, dry: req.dryRun)
        case "layout": return layout(rest, dry: req.dryRun)
        case "alert", "alerts": return alert(rest, dry: req.dryRun)
        case "offline": return offline(rest, dry: req.dryRun)
        case "retry": return retry(dry: req.dryRun)
        case "correction", "corrections": return correction(rest, dry: req.dryRun)
        case "effects", "effect": return effectsCommand(rest, dry: req.dryRun)
        case "desk":
            return .fail(.unavailable, "The Agent Desk is now an app of its own, Grabwell Sidedesk (https://github.com/grabwell-apps/sidedesk), with its own `sidedesk` command and MCP server.")
        case "help", "--help", "-h": return CommandResult(.ok, Self.usage)
        default: return .fail(.invalidArguments, "Unknown command “\(cmd)”.\n" + Self.usage)
        }
    }

    public func run(_ args: [String]) -> CommandResult { run(CommandRequest(args)) }

    /// Answers through a callback (what the local control socket uses).
    public func run(_ req: CommandRequest, done: @escaping (CommandResult) -> Void) {
        done(run(req))
    }

    // MARK: Values and targets

    enum Level { case absolute(Double), relative(Double) }

    func level(_ s: String?) -> Level? {
        guard var s, !s.isEmpty else { return nil }
        if s.hasSuffix("%") { s.removeLast() }
        guard let v = Double(s), v.isFinite else { return nil }
        if s.hasPrefix("+") || s.hasPrefix("-") { return .relative(v / 100) }
        return (0...100).contains(v) ? .absolute(v / 100) : nil
    }

    func apply(_ l: Level, to current: Double) -> Double {
        switch l {
        case .absolute(let v): return v
        case .relative(let d): return max(0, min(1, current + d))
        }
    }

    enum Target<T> { case one(T), none, many([String]) }

    /// Finds by exact id, then a unique full name, then a unique partial name (J-06).
    func find<T>(_ key: String, in items: [T], id: (T) -> String, name: (T) -> String) -> Target<T> {
        if let x = items.first(where: { id($0) == key }) { return .one(x) }
        let full = items.filter { name($0).caseInsensitiveCompare(key) == .orderedSame }
        if full.count == 1 { return .one(full[0]) }
        if full.count > 1 { return .many(full.map(id)) }
        let part = items.filter { name($0).localizedCaseInsensitiveContains(key) }
        if part.count == 1 { return .one(part[0]) }
        return part.isEmpty ? .none : .many(part.map(id))
    }

    func notFound(_ what: String, _ key: String) -> CommandResult {
        .fail(.notFound, "No \(what) called “\(key)”. Run `status` to see the names.")
    }
    func ambiguous(_ what: String, _ key: String, _ ids: [String]) -> CommandResult {
        .fail(.ambiguousTarget, "“\(key)” matches several \(what)s. Use one of these ids.", candidates: ids)
    }
    func plan(_ text: String, _ o: [String: JSON]) -> CommandResult {
        var o = o; o["dryRun"] = .bool(true)
        return CommandResult(.ok, "Would " + text, .object(o))
    }
    func pct(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }

    // MARK: Status (J-10)

    public func snapshot() -> JSON {
        let s = state.sound, d = state.display
        let outputs: [JSON] = s.visibleOutputs.map { dev in
            var o: [String: JSON] = ["id": .string(dev.uid), "name": .string(s.name(dev.uid)), "selected": .bool(s.isSelected(dev.uid)),
                                     "muted": .bool(s.isMuted(dev.uid)), "transport": .string(dev.transport.rawValue)]
            if let v = s.volume(dev.uid) { o["volume"] = .number(Double(Int((v * 100).rounded()))) }
            let role = s.deviceSettings(dev.uid).speakerRole
            if role != .full { o["role"] = .string(role.title); o["roleActive"] = .bool(s.effectiveRole(dev.uid) == role) }
            if s.deviceSettings(dev.uid).swapChannels { o["swapped"] = .bool(true) }
            return .object(o)
        }
        let offline: [JSON] = s.offlineOutputs.map { uid in
            var o: [String: JSON] = ["id": .string(uid), "name": .string(s.name(uid)), "inGroup": .bool(s.settings.group.contains(uid))]
            if let r = s.lastSampleRate(uid) { o["lastSampleRate"] = .number(r) }
            return .object(o)
        }
        let inputs: [JSON] = s.visibleInputs.map { dev in
            var o: [String: JSON] = ["id": .string(dev.uid), "name": .string(s.name(dev.uid)), "default": .bool(s.defaultInput == dev.uid),
                                     "muted": .bool(s.inputMuted(dev.uid))]
            if let v = s.inputVolume(dev.uid) { o["volume"] = .number(Double(Int((v * 100).rounded()))) }
            return .object(o)
        }
        let apps: [JSON] = s.apps.map { a in
            .object(["id": .string(a.bundleID), "name": .string(a.name), "playing": .bool(a.isPlaying),
                     "volume": .number(Double(Int((a.settings.volume * 100).rounded()))), "muted": .bool(a.settings.muted),
                     "route": a.settings.route.map { .string($0) } ?? .null])
        }
        let displays: [JSON] = d.displays.map { x in
            var o: [String: JSON] = ["id": .string(x.uuid), "name": .string(d.name(x.uuid)), "brightness": .number(Double(Int((d.level(x.uuid) * 100).rounded()))),
                                     "selected": .bool(d.isInGroup(x.uuid)), "main": .bool(x.isMain), "control": .string(x.control.rawValue),
                                     "mode": x.currentMode.map { .string("\($0.sizeLabel) \($0.rateLabel)") } ?? .null]
            if d.restoring.contains(x.uuid) { o["restoring"] = .bool(true) }
            if let op = d.operations[x.uuid] { o["operation"] = .string(op.rawValue) }
            if let u = d.upscaleStatus[x.uuid] { o["upscaling"] = .string(u.text(now: Date())) }
            return .object(o)
        }
        let presets: [JSON] = state.presets.presets.map { p in
            .object(["id": .string(p.id.uuidString), "name": .string(p.name), "emoji": .string(p.emoji),
                     "active": .bool(state.presets.currentID == p.id), "available": .bool(state.presets.canApply(p))])
        }
        var o: [String: JSON] = [
            "volume": .number(Double(Int((s.masterVolume * 100).rounded()))), "muted": .bool(s.masterMuted),
            "mode": .string(s.mode.rawValue), "outputs": .array(outputs), "inputs": .array(inputs), "apps": .array(apps),
            "displays": .array(displays), "presets": .array(presets), "offlineOutputs": .array(offline),
            "layout": .string(s.settings.layout.rawValue), "brightnessMethod": .string(d.prefs.adjustment.rawValue),
        ]
        if !d.recoveryIssues.isEmpty {
            o["displayRecovery"] = .object(["summary": .string(d.recoverySummary ?? ""), "issues": .array(d.sortedIssues.map(issueJSON))])
        }
        if let r = d.recordsProblem { o["displayRecords"] = .string(r) }
        if let f = s.fallback { o["processing"] = .object(["stopped": .bool(true), "message": .string(f.text(s)), "waitingForSupportedAudio": .bool(true)]) }
        if let n = s.alignmentNote { o["alignmentNote"] = .string(n) }
        if let np = state.playback.nowPlaying {
            o["nowPlaying"] = .object(["player": .string(np.player.title), "title": .string(np.title), "artist": .string(np.artist),
                                       "playing": .bool(np.isPlaying), "position": .number(np.position.rounded()), "duration": .number(np.duration.rounded())])
        }
        return .object(o)
    }

    func status() -> CommandResult {
        let s = state.sound, d = state.display
        var lines = ["Volume \(pct(Double(s.masterVolume)))\(s.masterMuted ? " (muted)" : "") on \(s.activeGroup.map(s.name).joined(separator: ", "))"]
        lines.append("Outputs:")
        for dev in s.visibleOutputs {
            lines.append("  \(s.isSelected(dev.uid) ? "●" : "○") \(s.name(dev.uid))\(s.volume(dev.uid).map { "  \(pct(Double($0)))" } ?? "")\(s.isMuted(dev.uid) ? " muted" : "")   [\(dev.uid)]")
        }
        for uid in s.offlineOutputs {
            lines.append("  ○ \(s.name(uid)) (Offline output\(s.lastSampleRate(uid).map { String(format: ", last %g kHz", $0 / 1000) } ?? ""))   [\(uid)]")
        }
        if let f = s.fallback { lines.append("⚠︎ \(f.text(s)) Waiting for supported audio. Run `retry` to try again.") }
        if let n = s.alignmentNote { lines.append(n) }
        if let i = s.defaultInput { lines.append("Microphone: \(s.name(i))\(s.inputMuted(i) ? " (muted)" : "")") }
        if !s.apps.isEmpty {
            lines.append("Apps:")
            for a in s.apps { lines.append("  \(a.isPlaying ? "♪" : " ") \(a.name)  \(pct(Double(a.settings.volume)))\(a.settings.muted ? " muted" : "")   [\(a.bundleID)]") }
        }
        if !d.displays.isEmpty {
            lines.append("Displays:")
            for x in d.displays {
                lines.append("  \(d.isInGroup(x.uuid) ? "●" : "○") \(d.name(x.uuid))  \(pct(d.level(x.uuid)))   [\(x.uuid)]")
                if let u = d.upscaleStatus[x.uuid] { lines.append("    \(u.text(now: Date()))") }
            }
            if d.prefs.adjustment == .individually { lines.append("  Keys adjust one display at a time (the one under the pointer).") }
            if let r = d.recoverySummary { lines.append("⚠︎ \(r). Run `display issues`.") }
            if let r = d.recordsProblem { lines.append("⚠︎ \(r)") }
        }
        if !state.presets.presets.isEmpty {
            lines.append("Presets:")
            for p in state.presets.presets { lines.append("  \(state.presets.currentID == p.id ? "▸" : " ") \(p.emoji) \(p.name)   [\(p.id.uuidString)]") }
        }
        if let np = state.playback.nowPlaying { lines.append("\(np.isPlaying ? "Playing" : "Paused"): \(np.title) — \(np.artist) (\(np.player.title))") }
        return CommandResult(.ok, lines.joined(separator: "\n"), snapshot())
    }

    func doctor() -> CommandResult {
        var checks = doctorChecks()
        checks.insert((name: "Connection", ok: true, detail: "the app answered (protocol \(Self.protocolVersion))"), at: 0)
        checks.append((name: "Outputs", ok: !state.sound.outputs.isEmpty, detail: "\(state.sound.outputs.count) found"))
        checks.append((name: "Displays", ok: true, detail: "\(state.display.displays.count) found, \(state.display.displays.filter { $0.control != .none }.count) adjustable"))
        let procs = state.sound.system.audioProcesses()
        let playing = procs.filter(\.isPlaying)
        let resolved = playing.compactMap { state.sound.resolver.app(for: $0)?.name }
        checks.append((name: "Apps making sound", ok: playing.count == 0 || !state.sound.apps.isEmpty,
                       detail: "\(procs.count) audio processes, \(playing.count) playing (\(resolved.joined(separator: ", "))), \(state.sound.apps.count) listed"))
        if let p = state.sound.problem { checks.append((name: "Sound engine", ok: false, detail: p)) }
        let ok = checks.allSatisfy(\.ok)
        let text = checks.map { "\($0.ok ? "✓" : "✗") \($0.name): \($0.detail)" }.joined(separator: "\n")
        let json = JSON.object(["ok": .bool(ok), "checks": .array(checks.map { .object(["name": .string($0.name), "ok": .bool($0.ok), "detail": .string($0.detail)]) })])
        return CommandResult(ok ? .ok : .unavailable, text, json)
    }

    // MARK: Sound

    func volume(_ a: [String], dry: Bool) -> CommandResult {
        let s = state.sound
        guard let l = level(a.first) else { return .fail(.invalidArguments, "Give a volume 0–100, or +n / -n to step.") }
        guard !s.activeGroup.compactMap(s.volume).isEmpty else { return .fail(.unavailable, "The selected speakers' volume can't be changed. Allow System Audio Recording in Settings › Permissions.") }
        let v = apply(l, to: Double(s.masterVolume))
        if dry { return plan("set the volume to \(pct(v)).", ["volume": .number((v * 100).rounded())]) }
        s.setMasterVolume(Float(v))
        onChange?("volume")
        return CommandResult(.ok, "Volume \(pct(Double(s.masterVolume)))", .object(["volume": .number((Double(s.masterVolume) * 100).rounded())]))
    }

    func toggleValue(_ s: String?, current: Bool) -> Bool? {
        switch s?.lowercased() {
        case nil, "toggle": return !current
        case "on", "true", "1", "yes", "mute": return true
        case "off", "false", "0", "no", "unmute": return false
        default: return nil
        }
    }

    func mute(_ a: [String], dry: Bool) -> CommandResult {
        let s = state.sound
        guard let m = toggleValue(a.first, current: s.masterMuted) else { return .fail(.invalidArguments, "Use on, off or toggle.") }
        if dry { return plan(m ? "mute everything." : "unmute everything.", ["muted": .bool(m)]) }
        s.setMasterMuted(m)
        onChange?("volume")
        return CommandResult(.ok, m ? "Muted" : "Unmuted", .object(["muted": .bool(m)]))
    }

    func output(_ a: [String], dry: Bool) -> CommandResult {
        let s = state.sound
        guard a.count >= 2 else { return .fail(.invalidArguments, "output <toggle|only|mute|volume> <device> [value]") }
        let action = a[0].lowercased()
        switch find(a[1], in: s.outputs, id: \.uid, name: { s.name($0.uid) }) {
        case .none: return notFound("output", a[1])
        case .many(let ids): return ambiguous("output", a[1], ids)
        case .one(let dev):
            let n = s.name(dev.uid)
            switch action {
            case "toggle":
                if dry { return plan("\(s.isSelected(dev.uid) ? "remove" : "add") \(n).", ["id": .string(dev.uid)]) }
                s.toggle(dev.uid)
                return CommandResult(.ok, "\(n) \(s.isSelected(dev.uid) ? "added" : "removed")", .object(["id": .string(dev.uid), "selected": .bool(s.isSelected(dev.uid))]))
            case "only", "select":
                if dry { return plan("play only on \(n).", ["id": .string(dev.uid)]) }
                s.selectOnly(dev.uid)
                return CommandResult(.ok, "Playing on \(n)", .object(["id": .string(dev.uid)]))
            case "mute":
                guard let m = toggleValue(a.count > 2 ? a[2] : nil, current: s.isMuted(dev.uid)) else { return .fail(.invalidArguments, "Use on, off or toggle.") }
                if dry { return plan("\(m ? "mute" : "unmute") \(n).", ["id": .string(dev.uid), "muted": .bool(m)]) }
                s.setMuted(dev.uid, m); onChange?("volume")
                return CommandResult(.ok, "\(n) \(m ? "muted" : "unmuted")", .object(["id": .string(dev.uid), "muted": .bool(m)]))
            case "volume":
                guard let l = level(a.count > 2 ? a[2] : nil) else { return .fail(.invalidArguments, "Give a volume 0–100, or +n / -n.") }
                guard let cur = s.volume(dev.uid) else { return .fail(.unavailable, "\(n)'s volume can't be changed.") }
                let v = apply(l, to: Double(cur))
                if dry { return plan("set \(n) to \(pct(v)).", ["id": .string(dev.uid), "volume": .number((v * 100).rounded())]) }
                s.setVolume(dev.uid, Float(v)); onChange?("volume")
                return CommandResult(.ok, "\(n) \(pct(v))", .object(["id": .string(dev.uid), "volume": .number((v * 100).rounded())]))
            case "role", "swap", "channels", "channel", "test":
                return outputChannels(action, dev, Array(a.dropFirst(2)), dry: dry)
            case "prepare":
                return outputPrepare(dev, Array(a.dropFirst(2)), dry: dry)
            default: return .fail(.invalidArguments, "output <toggle|only|mute|volume|role|swap|channels|test|prepare> <device> [value]")
            }
        }
    }

    func input(_ a: [String], dry: Bool) -> CommandResult {
        let s = state.sound
        guard a.count >= 1 else { return .fail(.invalidArguments, "input <select|volume|mute|next|previous> [device] [value]") }
        let action = a[0].lowercased()
        if action == "next" || action == "previous" || action == "prev" {
            let forward = action == "next"
            if dry {
                guard let uid = s.peekStepInput(forward: forward) else { return .fail(.unavailable, "No microphone to switch to.") }
                return plan("use \(s.name(uid)) as the microphone.", ["id": .string(uid)])
            }
            guard let uid = s.stepInput(forward: forward) else { return .fail(.unavailable, "No microphone to switch to.") }
            onChange?("input")
            return CommandResult(.ok, "Microphone: \(s.name(uid))", .object(["id": .string(uid)]))
        }
        let key = a.count > 1 ? a[1] : (s.defaultInput ?? "")
        // `input mute` with no device means the current microphone.
        let target: Target<AudioDevice> = (action == "mute" && a.count == 1) || (action == "volume" && a.count == 2 && level(a[1]) != nil)
            ? s.defaultInput.flatMap(s.device).map { .one($0) } ?? .none
            : find(key, in: s.inputs, id: \.uid, name: { s.name($0.uid) })
        switch target {
        case .none: return notFound("microphone", key)
        case .many(let ids): return ambiguous("microphone", key, ids)
        case .one(let dev):
            let n = s.name(dev.uid)
            switch action {
            case "select":
                if dry { return plan("use \(n) as the microphone.", ["id": .string(dev.uid)]) }
                s.selectInput(dev.uid)
                return CommandResult(.ok, "Microphone: \(n)", .object(["id": .string(dev.uid)]))
            case "mute":
                let v = a.count > 2 ? a[2] : (a.count == 2 && s.device(a[1]) == nil && toggleValue(a[1], current: false) != nil && a[1] != key ? a[1] : nil)
                guard let m = toggleValue(v, current: s.inputMuted(dev.uid)) else { return .fail(.invalidArguments, "Use on, off or toggle.") }
                if dry { return plan("\(m ? "mute" : "unmute") \(n).", ["id": .string(dev.uid), "muted": .bool(m)]) }
                s.setInputMuted(dev.uid, m)
                onChange?("input")
                return CommandResult(.ok, "\(n) \(m ? "muted" : "unmuted")", .object(["id": .string(dev.uid), "muted": .bool(m)]))
            case "volume":
                let raw = a.count > 2 ? a[2] : a.last
                guard let l = level(raw) else { return .fail(.invalidArguments, "Give a level 0–100, or +n / -n.") }
                guard let cur = s.inputVolume(dev.uid) else { return .fail(.unavailable, "\(n)'s level can't be changed.") }
                let v = apply(l, to: Double(cur))
                if dry { return plan("set \(n) to \(pct(v)).", ["id": .string(dev.uid), "volume": .number((v * 100).rounded())]) }
                s.setInputVolume(dev.uid, Float(v))
                return CommandResult(.ok, "\(n) \(pct(v))", .object(["id": .string(dev.uid), "volume": .number((v * 100).rounded())]))
            default: return .fail(.invalidArguments, "input <select|volume|mute> [device] [value]")
            }
        }
    }

    func app(_ a: [String], dry: Bool) -> CommandResult {
        let s = state.sound
        guard a.count >= 2 else { return .fail(.invalidArguments, "app <volume|mute|boost|reset> <app> [value]") }
        let action = a[0].lowercased()
        let known = s.apps + s.ignoredApps
        let id: String, n: String
        switch find(a[1], in: known, id: \.bundleID, name: \.name) {
        case .one(let x): id = x.bundleID; n = x.name
        case .many(let ids): return ambiguous("app", a[1], ids)
        case .none:
            // An app that isn't playing yet can still be set by its bundle id.
            guard a[1].contains(".") else { return notFound("app", a[1]) }
            id = a[1]; n = a[1]
        }
        let cur = s.settings.apps[id] ?? AppSettings()
        switch action {
        case "volume":
            guard let l = level(a.count > 2 ? a[2] : nil) else { return .fail(.invalidArguments, "Give a volume 0–100, or +n / -n.") }
            let v = apply(l, to: Double(cur.volume))
            if dry { return plan("set \(n) to \(pct(v)).", ["id": .string(id), "volume": .number((v * 100).rounded())]) }
            s.setAppVolume(id, Float(v)); onChange?("app:\(id)")
            return CommandResult(.ok, "\(n) \(pct(v))", .object(["id": .string(id), "volume": .number((v * 100).rounded())]))
        case "mute":
            guard let m = toggleValue(a.count > 2 ? a[2] : nil, current: cur.muted) else { return .fail(.invalidArguments, "Use on, off or toggle.") }
            if dry { return plan("\(m ? "mute" : "unmute") \(n).", ["id": .string(id), "muted": .bool(m)]) }
            s.setAppMuted(id, m); onChange?("app:\(id)")
            return CommandResult(.ok, "\(n) \(m ? "muted" : "unmuted")", .object(["id": .string(id), "muted": .bool(m)]))
        case "boost":
            guard let b = toggleValue(a.count > 2 ? a[2] : nil, current: cur.boost) else { return .fail(.invalidArguments, "Use on, off or toggle.") }
            if dry { return plan("turn boost \(b ? "on" : "off") for \(n).", ["id": .string(id), "boost": .bool(b)]) }
            s.setAppBoost(id, b)
            return CommandResult(.ok, "\(n) boost \(b ? "on" : "off")", .object(["id": .string(id), "boost": .bool(b)]))
        case "reset":
            if dry { return plan("reset \(n) to normal.", ["id": .string(id)]) }
            s.resetApp(id)
            return CommandResult(.ok, "\(n) back to normal", .object(["id": .string(id)]))
        default: return .fail(.invalidArguments, "app <volume|mute|boost|reset> <app> [value]")
        }
    }

    // MARK: Displays

    func brightness(_ a: [String], dry: Bool) -> CommandResult {
        let d = state.display
        var a = a
        var target: DisplayInfo?
        if a.first?.lowercased() == "method" { return brightnessMethod(Array(a.dropFirst()), dry: dry) }
        if a.first?.lowercased() == "display" {
            guard a.count >= 3 else { return .fail(.invalidArguments, "brightness display <name> <0-100|+n|-n>") }
            switch find(a[1], in: d.displays, id: \.uuid, name: { d.name($0.uuid) }) {
            case .none: return notFound("display", a[1])
            case .many(let ids): return ambiguous("display", a[1], ids)
            case .one(let x): target = x
            }
            a = Array(a.dropFirst(2))
        }
        guard let l = level(a.first) else { return .fail(.invalidArguments, "Give a brightness 0–100, or +n / -n.") }
        guard d.prefs.enabled else { return .fail(.unavailable, "Display control is off. Turn it on in Settings › Displays.") }
        if let x = target {
            guard x.control != .none else { return .fail(.unavailable, "\(d.name(x.uuid))'s brightness can't be changed.") }
            // Steps and levels from outside stop at 100% (F-04).
            let v = min(1, apply(l, to: min(1, d.level(x.uuid))))
            if dry { return plan("set \(d.name(x.uuid)) to \(pct(v)).", ["id": .string(x.uuid), "brightness": .number((v * 100).rounded())]) }
            d.setLevel(x.uuid, v); onChange?("brightness")
            return CommandResult(.ok, "\(d.name(x.uuid)) \(pct(v))", .object(["id": .string(x.uuid), "brightness": .number((v * 100).rounded())]))
        }
        guard d.keysCanAdjust else { return .fail(.unavailable, "No selected display's brightness can be changed.") }
        let v = apply(l, to: d.groupLevel)
        if dry { return plan("set the selected displays to \(pct(v)).", ["brightness": .number((v * 100).rounded())]) }
        d.setGroupLevel(v); onChange?("brightness")
        return CommandResult(.ok, "Brightness \(pct(d.groupLevel))", .object(["brightness": .number((d.groupLevel * 100).rounded())]))
    }

    // MARK: Presets and media

    func preset(_ a: [String], dry: Bool) -> CommandResult {
        guard let key = a.first else { return .fail(.invalidArguments, "preset <name|id|next|previous> or preset overwrite <name|id>") }
        let pm = state.presets
        let exact = pm.presets.contains { $0.name.caseInsensitiveCompare(key) == .orderedSame }
        let word = key.lowercased()
        // A preset that is really called "next" (or "overwrite") still wins.
        if !exact && (word == "next" || word == "previous" || word == "prev") {
            guard let p = pm.stepTarget(forward: word == "next") else { return .fail(.unavailable, "No preset can be applied: none saved, or none of their speakers or displays are connected.") }
            return preset([p.id.uuidString], dry: dry)
        }
        if !exact && word == "overwrite" {
            guard a.count > 1 else { return .fail(.invalidArguments, "preset overwrite <name|id>") }
            switch find(a[1], in: pm.presets, id: { $0.id.uuidString }, name: \.name) {
            case .none: return notFound("preset", a[1])
            case .many(let ids): return ambiguous("preset", a[1], ids)
            case .one(let p):
                if dry { return plan("replace \(p.name)'s contents with the current settings.", ["id": .string(p.id.uuidString)]) }
                pm.overwrite(p.id)
                return CommandResult(.ok, "\(p.name) now holds the current settings", .object(["id": .string(p.id.uuidString), "name": .string(p.name)]))
            }
        }
        switch find(key, in: pm.presets, id: { $0.id.uuidString }, name: \.name) {
        case .none: return notFound("preset", key)
        case .many(let ids): return ambiguous("preset", key, ids)
        case .one(let p):
            guard pm.canApply(p) else { return .fail(.unavailable, "None of \(p.name)'s speakers or displays are connected.") }
            if dry { return plan("apply \(p.name): \(p.outputs.map(state.sound.name).joined(separator: ", ")).", ["id": .string(p.id.uuidString)]) }
            let r = pm.apply(p.id)
            var o: [String: JSON] = ["id": .string(p.id.uuidString), "name": .string(p.name)]
            let missing = (r?.missingOutputs.map(state.sound.name) ?? []) + (r?.missingDisplays.map(state.display.name) ?? [])
            if !missing.isEmpty { o["notConnected"] = .array(missing.map(JSON.string)) }
            return CommandResult(.ok, "Applied \(p.name)" + (missing.isEmpty ? "" : " (not connected: \(missing.joined(separator: ", ")))"), .object(o))
        }
    }

    func media(_ a: [String], dry: Bool) -> CommandResult {
        guard let verb = a.first?.lowercased() else { return .fail(.invalidArguments, "media <play-pause|play|pause|next|previous|seek> [seconds]") }
        if verb == "seek" {
            guard a.count > 1, let secs = Double(a[1]) else { return .fail(.invalidArguments, "media seek <seconds>") }
            state.playback.refresh()
            guard state.playback.nowPlaying != nil else { return .fail(.unavailable, "Nothing is playing in Music or Spotify.") }
            if dry { return plan("seek to \(Int(secs)) s.", ["seek": .number(secs)]) }
            state.playback.seek(to: secs)
            return CommandResult(.ok, "Seeked to \(Int(secs)) s", .object(["seek": .number(secs)]))
        }
        guard let c = MediaCommand(rawValue: verb) else { return .fail(.invalidArguments, "media <play-pause|play|pause|next|previous|seek> [seconds]") }
        if dry { return plan("send \(verb).", ["media": .string(verb)]) }
        state.playback.command(c)
        return CommandResult(.ok, "Sent \(verb)", .object(["media": .string(verb)]))
    }
}
