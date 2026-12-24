import AppKit
import Carbon.HIToolbox
import CoreMIDI
import Combine
import AppModel
import SoundCore

/// Everything outside the panel that can change sound and displays: global shortcuts, the command line and MCP,
/// links, and MIDI controllers. They all go through `CommandCenter`.
@MainActor
final class Automation {
    let state: AppState
    let center: CommandCenter
    let midi: MIDIModel
    private let hud: HUDController
    private let togglePanel: () -> Void
    private var server: LocalControlServer?
    private let hotKeys = HotKeys()
    private var midiInput: MIDIInput?
    private var bag: Set<AnyCancellable> = []

    init(state: AppState, hud: HUDController, togglePanel: @escaping () -> Void) {
        self.state = state
        self.hud = hud
        self.togglePanel = togglePanel
        center = CommandCenter(state: state)
        midi = MIDIModel(center: center)
        center.onChange = { [weak self] kind in self?.feedback(kind) }
        center.doctorChecks = {
            let audio = AudioCapturePermission.state
            return [
                (name: "System Audio Recording", ok: audio == .granted, detail: audio == .granted ? "allowed" : "not allowed: per-app volume, effects and lining up need it (Settings › Permissions)"),
                Automation.keysCheck(state.automation.keys),
                (name: "Local control", ok: true, detail: "on"),
            ]
        }
        midi.frontApp = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
        midi.onChange = { [weak self] kind in
            guard let self, self.state.automation.midi.feedback else { return }
            self.feedback(kind)
        }
        hotKeys.handler = { [weak self] action in
            guard let self else { return }
            let fine = NSEvent.modifierFlags.contains([.shift, .option]) && action.kind != .panel
            self.state.stats.countShortcut()   // A-27
            if let kind = self.center.perform(action, fine: fine) { self.feedback(kind) }
        }
        state.$automation.removeDuplicates().sink { [weak self] a in
            DispatchQueue.main.async { self?.apply(a) }
        }.store(in: &bag)
        apply(state.automation)
    }

    private var applied: AutomationPrefs?

    private func apply(_ a: AutomationPrefs) {
        if a.localControl != applied?.localControl || applied == nil {
            if a.localControl {
                if server == nil { server = LocalControlServer(center: center, state: state) }
                if server?.start() != true { state.sound.notice = "The command line couldn't start listening." }
            } else {
                server?.stop(); server = nil
            }
        }
        if a.shortcuts != applied?.shortcuts {
            // Key takeover may hold an F-key a new shortcut wants (J-14): it lets go first and picks again after.
            let keys = (NSApp.delegate as? AppDelegate)?.keys
            keys?.shortcutsWillChange()
            hotKeys.register(a.shortcuts)
            if applied != nil { keys?.shortcutsDidChange() }
        }
        if a.midi.enabled != applied?.midi.enabled {
            if a.midi.enabled {
                midiInput = MIDIInput { [weak self] dev, s, d1, d2 in self?.midi.handle(device: dev, status: s, data1: d1, data2: d2) }
                midiInput?.onDevices = { [weak self] names in self?.midi.connected = names }
                midiInput?.start()
            } else {
                midiInput?.stop(); midiInput = nil
                midi.connected = []
            }
        }
        applied = a
    }

    func stop() { server?.stop(); midiInput?.stop() }

    var localControlRunning: Bool { server?.isRunning ?? false }

    /// Shows what changed (HUD), or opens the panel.
    func feedback(_ kind: String) {
        let s = state.sound
        switch kind {
        case "panel": togglePanel()
        case "volume": hud.showVolume()
        case "brightness": hud.showBrightness()
        case "preset":
            // H-08: switching by shortcut, controller or the menu bar menu shows the preset's name.
            if let id = state.presets.list.lastApplied, let p = state.presets.preset(id) { hud.showPreset(p) }
        case "input":
            guard let i = s.defaultInput else { return }
            let m = s.inputMuted(i)
            hud.show(headline: HUDRow(id: "mic", symbol: m ? "mic.slash.fill" : "mic.fill", title: s.name(i), level: Double(s.inputVolume(i) ?? 1), muted: m))
        default:
            let ids: [String]
            if kind.hasPrefix("app:") { ids = [String(kind.dropFirst(4))] }
            else if kind.hasPrefix("apps:") { ids = kind.dropFirst(5).split(separator: ",").map(String.init) }
            else { return }
            let rows = ids.map { id -> HUDRow in
                let a = s.settings.apps[id] ?? AppSettings()
                return HUDRow(id: id, symbol: a.muted ? "speaker.slash.fill" : "app.fill", title: s.apps.first { $0.bundleID == id }?.name ?? id,
                              level: Double(a.volume), muted: a.muted)
            }
            if rows.count == 1 { hud.show(headline: rows[0]) }
            else { hud.show(headline: HUDRow(id: "apps", symbol: "square.stack.3d.up.fill", title: "\(rows.count) Apps", level: rows.map(\.level).reduce(0, +) / Double(rows.count), muted: rows.allSatisfy(\.muted)), rows: rows) }
        }
    }

    /// The `doctor` line about the volume and brightness keys (J-14).
    static func keysCheck(_ k: KeyTakeoverPrefs) -> (name: String, ok: Bool, detail: String) {
        if k.keys.isEmpty { return (name: "Volume and brightness keys", ok: true, detail: "left to macOS (both switches off)") }
        if k.mode == .noPermission { return (name: "Volume and brightness keys", ok: true, detail: "taken without a permission (key mapping)") }
        let t = EventTapKeys.trusted
        return (name: "Accessibility", ok: t, detail: t ? "allowed (Full Compatibility keys)" : "not allowed: the volume and brightness keys work the normal macOS way")
    }

    // MARK: Command line install (J-07)

    static var cliInstallURL: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/\(Brand.commandName)") }
    static var cliBundled: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(Brand.commandName)") }

    static var cliInstalled: Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: cliInstallURL.path)) == cliBundled.path
    }

    /// Links the bundled tool into ~/.local/bin (no admin password).
    static func installCLI() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: cliInstallURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? fm.destinationOfSymbolicLink(atPath: cliInstallURL.path)) != nil || fm.fileExists(atPath: cliInstallURL.path) {
            try fm.removeItem(at: cliInstallURL)
        }
        try fm.createSymbolicLink(at: cliInstallURL, withDestinationURL: cliBundled)
    }

    static func uninstallCLI() throws {
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: cliInstallURL.path)) != nil {
            try FileManager.default.removeItem(at: cliInstallURL)
        }
    }

    static var mcpJSON: String {
        """
        {
          "mcpServers": {
            "grabwell-sound-display": { "command": "\(cliInstallURL.path)", "args": ["mcp"] }
          }
        }
        """
    }

    static var codexTOML: String {
        """
        [mcp_servers.grabwell-sound-display]
        command = "\(cliInstallURL.path)"
        args = ["mcp"]
        """
    }

    static var setupPrompt: String {
        """
        Set up Grabwell Sound & Display for me. The app's command-line tool is at \(cliInstallURL.path) (run `\(cliInstallURL.path) skill` \
        for instructions). Add its MCP server (`\(cliInstallURL.path) mcp`) to your configuration, then run a read-only check \
        with `\(cliInstallURL.path) doctor --json` and `\(cliInstallURL.path) status` and tell me what you found. Don't change any levels.
        """
    }
}

// MARK: Global shortcuts (J-01)

/// System-wide hotkeys through the Carbon hotkey service: no Accessibility permission needed.
@MainActor
final class HotKeys {
    var handler: ((ControlAction) -> Void)?
    private var refs: [EventHotKeyRef] = []
    private var actions: [UInt32: ControlAction] = [:]
    private var eventHandler: EventHandlerRef?

    func register(_ bindings: [ShortcutBinding]) {
        for r in refs { UnregisterEventHotKey(r) }
        refs = []; actions = [:]
        installHandler()
        for (i, b) in bindings.enumerated() {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x4753_4448), id: UInt32(i + 1)) // 'GSDH'
            if RegisterEventHotKey(b.combo.keyCode, b.combo.modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
                refs.append(ref)
                actions[UInt32(i + 1)] = b.action
            }
        }
    }

    private func installHandler() {
        guard eventHandler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, user in
            guard let event, let user else { return OSStatus(eventNotHandledErr) }
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hk)
            // Other hotkeys of this app (the F-keys of key takeover, J-14) have their own handler.
            guard hk.signature == OSType(0x4753_4448) else { return OSStatus(eventNotHandledErr) }
            let keys = Unmanaged<HotKeys>.fromOpaque(user).takeUnretainedValue()
            let id = hk.id
            DispatchQueue.main.async { MainActor.assumeIsolated { if let a = keys.actions[id] { keys.handler?(a) } } }
            return noErr
        }, 1, &spec, me, &eventHandler)
    }

    /// Whether a combination is free (not taken by macOS or another app).
    static func isAvailable(_ c: KeyCombo) -> Bool {
        var ref: EventHotKeyRef?
        let ok = RegisterEventHotKey(c.keyCode, c.modifiers, EventHotKeyID(signature: OSType(0x4753_4454), id: 999), GetApplicationEventTarget(), 0, &ref) == noErr
        if let ref { UnregisterEventHotKey(ref) }
        return ok
    }

    static func combo(from e: NSEvent) -> KeyCombo? {
        let f = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods: UInt32 = 0
        var text = ""
        if f.contains(.control) { mods |= UInt32(controlKey); text += "⌃" }
        if f.contains(.option) { mods |= UInt32(optionKey); text += "⌥" }
        if f.contains(.shift) { mods |= UInt32(shiftKey); text += "⇧" }
        if f.contains(.command) { mods |= UInt32(cmdKey); text += "⌘" }
        let code = UInt32(e.keyCode)
        let isFunctionKey = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12,
                             kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19].map(UInt32.init).contains(code)
        // Plain letters would take over typing: a modifier is needed unless it's a function key.
        guard mods != 0 || isFunctionKey else { return nil }
        return KeyCombo(keyCode: code, modifiers: mods, display: text + keyName(code, e))
    }

    static func keyName(_ code: UInt32, _ e: NSEvent) -> String {
        let names: [Int: String] = [kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_Space: "Space",
                                    kVK_Return: "↩", kVK_Delete: "⌫", kVK_Escape: "⎋", kVK_Tab: "⇥", kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3",
                                    kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
                                    kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16",
                                    kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19"]
        if let n = names[Int(code)] { return n }
        return (e.charactersIgnoringModifiers ?? "?").uppercased()
    }
}

// MARK: MIDI input (K-02)

/// Listens to every MIDI source macOS sees (USB and Bluetooth MIDI 1.0). Nothing is sent back to the controllers.
final class MIDIInput {
    /// The app's own MIDI input: other software (a DAW, a Stream Deck MIDI plug-in, a script) can send to it.
    static let virtualName = "Grabwell Sound & Display"
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var destination = MIDIEndpointRef()
    private let handler: (String, UInt8, UInt8, UInt8) -> Void
    var onDevices: (([String]) -> Void)?
    private var names: [MIDIEndpointRef: String] = [:]

    init(handler: @escaping (String, UInt8, UInt8, UInt8) -> Void) { self.handler = handler }

    func start() {
        MIDIClientCreateWithBlock("Grabwell Sound & Display" as CFString, &client) { [weak self] _ in
            DispatchQueue.main.async { self?.connectAll() }
        }
        MIDIInputPortCreateWithProtocol(client, "in" as CFString, ._1_0, &port) { [weak self] list, src in
            guard let self, let src else { return }
            let endpoint = MIDIEndpointRef(UInt(bitPattern: src))
            let messages = Self.messages(list)
            DispatchQueue.main.async {
                let name = self.names[endpoint] ?? "MIDI"
                for m in messages { self.handler(name, m.0, m.1, m.2) }
            }
        }
        MIDIDestinationCreateWithProtocol(client, Self.virtualName as CFString, ._1_0, &destination) { [weak self] list, _ in
            guard let self else { return }
            let messages = Self.messages(list)
            DispatchQueue.main.async { for m in messages { self.handler(Self.virtualName, m.0, m.1, m.2) } }
        }
        connectAll()
    }

    static func messages(_ list: UnsafePointer<MIDIEventList>) -> [(UInt8, UInt8, UInt8)] {
        var out: [(UInt8, UInt8, UInt8)] = []
        for packet in list.unsafeSequence() {
            for w in MIDIEventPacket.WordCollection(packet) where (w >> 28) == 0x2 {
                out.append((UInt8((w >> 16) & 0xFF), UInt8((w >> 8) & 0x7F), UInt8(w & 0x7F)))
            }
        }
        return out
    }

    private func connectAll() {
        guard port != 0 else { return }
        var list: [String] = []
        for i in 0..<MIDIGetNumberOfSources() {
            let src = MIDIGetSource(i)
            var cf: Unmanaged<CFString>?
            var name = "MIDI \(i + 1)"
            if MIDIObjectGetStringProperty(src, kMIDIPropertyDisplayName, &cf) == noErr, let s = cf?.takeRetainedValue() { name = s as String }
            if names[src] == nil {
                MIDIPortConnectSource(port, src, UnsafeMutableRawPointer(bitPattern: UInt(src)))
            }
            names[src] = name
            list.append(name)
        }
        onDevices?(Array(Set(list + [Self.virtualName])).sorted())
    }

    func stop() {
        if destination != 0 { MIDIEndpointDispose(destination); destination = 0 }
        if port != 0 { MIDIPortDispose(port); port = 0 }
        if client != 0 { MIDIClientDispose(client); client = 0 }
        names = [:]
    }
}

// MARK: Links (J-03)

/// grabwell-sd://volume/40, grabwell-sd://preset/Movie%20Night, grabwell-sd://brightness?value=+10,
/// grabwell-sd://input/mute, grabwell-sd://panel, grabwell-sd://settings/displays.
@MainActor enum URLCommands {
    static func handle(_ url: URL, state: AppState, delegate: AppDelegate) {
        guard let host = url.host?.lowercased() else { return }
        let parts = url.pathComponents.filter { $0 != "/" }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        switch host {
        case "panel": delegate.panel.toggle(); return
        case "settings": delegate.showSettings(parts.first.flatMap(SettingsPage.init(rawValue:))); return
        default: break
        }
        var args = [host] + parts
        for name in ["action", "display", "device", "app", "value", "seconds"] {
            if let v = query.first(where: { $0.name == name })?.value {
                if name == "display" { args.insert(contentsOf: ["display", v], at: 1) } else { args.append(v) }
            }
        }
        let r = delegate.automation.center.run(args)
        if r.code != .ok { state.sound.notice = r.text.components(separatedBy: "\n").first }
    }
}
