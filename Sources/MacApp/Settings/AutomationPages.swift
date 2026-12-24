import SwiftUI
import AppKit
import AppModel
import SoundCore

@MainActor private var automation: Automation? { (NSApp.delegate as? AppDelegate)?.automation }

/// Settings › Shortcuts (J-01): system-wide keys for volume, apps, speakers, brightness, displays and presets.
struct ShortcutsPage: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        SettingsGroup(title: "Keyboard shortcuts", footer: "These work in every app, without volume keys. Hold Shift-Option with a volume or brightness shortcut for quarter steps. A combination macOS or another app already uses can't be chosen.") {
            if state.automation.shortcuts.isEmpty {
                Text("No shortcuts yet.").foregroundStyle(.secondary)
            }
            ForEach(state.automation.shortcuts) { b in
                HStack {
                    Text(state.title(b.action)).lineLimit(1)
                    Spacer()
                    ShortcutRecorder(combo: b.combo) { c in
                        if let i = state.automation.shortcuts.firstIndex(where: { $0.id == b.id }) {
                            if let c { state.automation.shortcuts[i].combo = c } else { state.automation.shortcuts.remove(at: i) }
                        }
                    }
                }
            }
            AddShortcutMenu()
        }
        if let t = (NSApp.delegate as? AppDelegate)?.keys?.takeover { KeyTakeoverSettings(takeover: t) }
    }
}

/// Settings › Shortcuts › volume and brightness keys (J-14).
struct KeyTakeoverSettings: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var takeover: KeyTakeover
    @State private var tick = 0

    var body: some View {
        let k = $state.automation.keys
        let _ = tick
        SettingsGroup(title: "Volume and brightness keys", footer: "The keyboard's keys change the speakers and displays chosen in the panel and show the HUD. “No Permission Needed” maps each keyboard's keys to spare F-keys (F13–F20) that this app listens for; macOS asks nothing. “Full Compatibility” reads the keys through Accessibility and suits every keyboard, also when another key-remapping tool is in the way. The keys go back to macOS while the screen is locked, the Mac sleeps or a shortcut is being recorded, and a key this app can't use right now stays with macOS.") {
            Picker("Takeover mode", selection: k.mode) {
                ForEach(KeyTakeoverMode.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Volume Keys", isOn: k.volumeKeys)
            Toggle("Brightness Keys", isOn: k.brightnessKeys)
            ForEach(takeover.statusLines, id: \.self) { line in
                let ok = line.hasSuffix("active")
                Label(line, systemImage: ok ? "checkmark.circle.fill" : "info.circle")
                    .foregroundStyle(ok ? Color.green : Color.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if takeover.suggestFullCompatibility {
                    Button("Use Full Compatibility") { state.automation.keys.mode = .fullCompatibility }
                }
                if state.automation.keys.mode == .fullCompatibility && !EventTapKeys.trusted {
                    Button("Allow Accessibility…") { MediaKeys.requestAccess(); tick += 1 }
                }
            }
        }
    }
}

struct AddShortcutMenu: View {
    @EnvironmentObject var state: AppState
    @State private var pending: ControlAction?
    var body: some View {
        HStack {
            Menu("Add Shortcut") {
                Button("Show or hide the panel") { pending = ControlAction(.panel) }
                Section("Everything") {
                    Button("Volume up") { pending = ControlAction(.volumeUp) }
                    Button("Volume down") { pending = ControlAction(.volumeDown) }
                    Button("Mute everything") { pending = ControlAction(.mute) }
                    Button("Mute the microphone") { pending = ControlAction(.micMute) }
                    Button("Next input device") { pending = ControlAction(.nextInput) }
                    Button("Previous input device") { pending = ControlAction(.previousInput) }
                }
                Section("Playing app") {
                    Button("Volume up") { pending = ControlAction(.frontUp) }
                    Button("Volume down") { pending = ControlAction(.frontDown) }
                    Button("Mute") { pending = ControlAction(.frontMute) }
                }
                Menu("An app") {
                    ForEach(state.sound.apps + state.sound.ignoredApps) { a in
                        Menu(a.name) {
                            Button("Volume up") { pending = ControlAction(.appUp, a.bundleID) }
                            Button("Volume down") { pending = ControlAction(.appDown, a.bundleID) }
                            Button("Mute") { pending = ControlAction(.appMute, a.bundleID) }
                        }
                    }
                }
                Menu("A speaker") {
                    ForEach(state.sound.visibleOutputs, id: \.uid) { d in
                        Menu(state.sound.name(d.uid)) {
                            Button("Volume up") { pending = ControlAction(.deviceUp, d.uid) }
                            Button("Volume down") { pending = ControlAction(.deviceDown, d.uid) }
                            Button("Mute") { pending = ControlAction(.deviceMute, d.uid) }
                        }
                    }
                }
                Section("Displays") {
                    Button("Brightness up") { pending = ControlAction(.brightnessUp) }
                    Button("Brightness down") { pending = ControlAction(.brightnessDown) }
                    Menu("A display") {
                        ForEach(state.display.displays) { d in
                            Menu(state.display.name(d.uuid)) {
                                Button("Brighter") { pending = ControlAction(.displayUp, d.uuid) }
                                Button("Dimmer") { pending = ControlAction(.displayDown, d.uuid) }
                            }
                        }
                    }
                }
                Menu("Apply a preset") {
                    ForEach(state.presets.presets) { p in Button("\(p.emoji) \(p.name)") { pending = ControlAction(.preset, p.id.uuidString) } }
                }
                Button("Next preset") { pending = ControlAction(.nextPreset) }
                Button("Previous preset") { pending = ControlAction(.previousPreset) }
                Section("Music") {
                    Button("Play or pause") { pending = ControlAction(.playPause) }
                    Button("Next track") { pending = ControlAction(.nextTrack) }
                    Button("Previous track") { pending = ControlAction(.previousTrack) }
                }
            }.fixedSize()
            if let p = pending {
                Text(state.title(p)).foregroundStyle(.secondary).lineLimit(1)
                ShortcutRecorder(combo: nil, startRecording: true) { c in
                    if let c {
                        state.automation.shortcuts.removeAll { $0.action == p }
                        state.automation.shortcuts.append(ShortcutBinding(action: p, combo: c))
                    }
                    pending = nil
                }
            }
        }
    }
}

/// Click, then press the keys. Esc cancels; Delete removes the shortcut.
struct ShortcutRecorder: View {
    let combo: KeyCombo?
    var startRecording = false
    var onChange: (KeyCombo?) -> Void
    @State private var recording = false
    @State private var monitor: Any?
    @State private var message: String?

    var body: some View {
        HStack(spacing: 4) {
            Button { recording ? stop() : start() } label: {
                Text(recording ? "Press keys…" : combo?.display ?? "Record").frame(minWidth: 90)
            }
            if let message { Text(message).font(.caption).foregroundStyle(.orange) }
            if combo != nil && !recording {
                Button { onChange(nil) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).help("Remove this shortcut")
            }
        }
        .onAppear { if startRecording { start() } }
        .onDisappear { stop() }
    }

    func start() {
        recording = true; message = nil
        // The volume and brightness keys go back to macOS while recording (Q-23), and any F-key they used is free.
        (NSApp.delegate as? AppDelegate)?.keys?.recordingShortcut(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 53 { stop(); if combo == nil { onChange(nil) }; return nil }              // Esc
            if e.keyCode == 51 && e.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty { stop(); onChange(nil); return nil } // Delete
            guard let c = HotKeys.combo(from: e) else { message = "Add ⌘, ⌥, ⌃ or ⇧"; return nil }
            guard c == combo || HotKeys.isAvailable(c) else { message = "\(c.display) is taken"; return nil }
            stop(); onChange(c)
            return nil
        }
    }

    func stop() {
        if recording { (NSApp.delegate as? AppDelegate)?.keys?.recordingShortcut(false) }
        recording = false
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
    }
}

/// Settings › Controllers (K-01): MIDI and the command line / MCP.
struct ControllersPage: View {
    @EnvironmentObject var state: AppState
    @State private var tab = 0
    var body: some View {
        Picker("", selection: $tab) {
            Text("MIDI").tag(0); Text("Command Line & AI").tag(1)
        }.pickerStyle(.segmented).labelsHidden()
        if tab == 0 { MIDISettings() } else { CLISettings() }
    }
}

struct CLISettings: View {
    @EnvironmentObject var state: AppState
    @State private var installed = Automation.cliInstalled
    @State private var copied: String?
    var body: some View {
        SettingsGroup(title: "Local control", footer: "Lets the `\(Brand.commandName)` command and AI assistants (through MCP) on this Mac read and change sound and displays. Only your own user account can connect; nothing is reachable over the network. Turning this off ends open sessions.") {
            Toggle("Allow Local Control", isOn: $state.automation.localControl)
        }
        if state.automation.localControl {
            SettingsGroup(title: "Command line", footer: "Installs `\(Brand.commandName)` in ~/.local/bin (no administrator password). Try `\(Brand.commandName) status` or `\(Brand.commandName) --help`.") {
                HStack {
                    Label(installed ? "Installed at \(Automation.cliInstallURL.path)" : "Not installed", systemImage: installed ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(installed ? .green : .secondary)
                    Spacer()
                    Button(installed ? "Remove" : "Install") {
                        do { if installed { try Automation.uninstallCLI() } else { try Automation.installCLI() } } catch { alertUser("That didn't work: \(error.localizedDescription)") }
                        installed = Automation.cliInstalled
                    }
                }
                if installed && !(ProcessInfo.processInfo.environment["PATH"] ?? "").contains("/.local/bin") {
                    Text("~/.local/bin may not be on your PATH. Add `export PATH=\"$HOME/.local/bin:$PATH\"` to ~/.zshrc.").font(.caption).foregroundStyle(.secondary)
                }
            }
            SettingsGroup(title: "AI assistants", footer: "The prompt asks an assistant to set itself up and run a read-only check. Copy the manual setup if you prefer to add the server yourself.") {
                HStack {
                    Button("Copy Setup Prompt") { copy(Automation.setupPrompt, "prompt") }
                    Menu("Copy Manual Setup") {
                        Button("MCP JSON (Claude, Cursor, …)") { copy(Automation.mcpJSON, "MCP JSON") }
                        Button("Codex TOML") { copy(Automation.codexTOML, "Codex TOML") }
                        Button("Agent skill install command") { copy("mkdir -p ~/.claude/skills/grabwell-sound-display && \(Automation.cliInstallURL.path) skill > ~/.claude/skills/grabwell-sound-display/SKILL.md", "skill command") }
                    }.fixedSize()
                    if let copied { Text("Copied \(copied)").font(.caption).foregroundStyle(.secondary) }
                }
                .disabled(!installed)
                if !installed { Text("Install the command line first.").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    func copy(_ s: String, _ what: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        copied = what
    }
}

struct MIDISettings: View {
    @EnvironmentObject var state: AppState
    @State private var device: String?
    var body: some View {
        SettingsGroup(title: "MIDI controllers", footer: "Any USB or Bluetooth MIDI controller macOS sees; no pairing. Use a separate layout on the controller from the one your music software uses. Nothing is sent back to the controller's lights or motor faders.") {
            Toggle("Allow MIDI controllers", isOn: $state.automation.midi.enabled)
            if state.automation.midi.enabled {
                Picker("Faders", selection: $state.automation.midi.takeover) {
                    Text("Pick up the current level (no jumps)").tag(FaderTakeover.pickup)
                    Text("Take over at once").tag(FaderTakeover.immediate)
                }
                Toggle("Show on-screen feedback", isOn: $state.automation.midi.feedback)
            }
        }
        if state.automation.midi.enabled, let m = automation?.midi {
            MIDIDevicesView(midi: m, device: $device)
        }
    }
}

struct MIDIDevicesView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var midi: MIDIModel
    @Binding var device: String?
    @State private var assignedOnly = false

    var body: some View {
        let devices = Array(Set(midi.connected + state.automation.midi.devices.keys)).sorted()
        SettingsGroup(title: "Devices") {
            if devices.isEmpty { Text("No MIDI controllers found. Plug one in or connect it over Bluetooth in Audio MIDI Setup.").foregroundStyle(.secondary) }
            Picker("Device", selection: Binding(get: { device ?? devices.first ?? "" }, set: { device = $0 })) {
                ForEach(devices, id: \.self) { d in Text(d + (midi.connected.contains(d) ? "" : " (not connected)")).tag(d) }
            }
        }
        if let dev = device ?? devices.first {
            SettingsGroup(title: "Controls", footer: "Click MIDI Learn and move a control to find it, then choose what it does. A template only names the controls; nothing acts until you assign it. Assignments are saved for this device.") {
                HStack {
                    Picker("Template", selection: Binding(get: { midi.settings(dev).template ?? "" }, set: { v in midi.edit(dev) { $0.template = v.isEmpty ? nil : v } })) {
                        Text("None").tag("")
                        ForEach(MIDITemplate.all) { Text($0.name).tag($0.name) }
                    }.frame(maxWidth: 260)
                    Spacer()
                    Toggle("Assigned only", isOn: $assignedOnly).toggleStyle(.checkbox)
                    Button(midi.learning == dev ? "Move a Control…" : "MIDI Learn") { midi.learning == dev ? midi.stopLearn() : midi.startLearn(dev) }
                }
                let s = midi.settings(dev)
                ForEach(midi.controls(dev).filter { !assignedOnly || s.bindings[$0.key.id] != nil }, id: \.key.id) { c in
                    MIDIControlRow(midi: midi, device: dev, name: c.name, key: c.key, templateRelative: c.relative)
                }
            }
        }
    }
}

struct MIDIControlRow: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var midi: MIDIModel
    let device: String
    let name: String
    let key: MIDIControlKey
    let templateRelative: Bool

    var body: some View {
        let binding = midi.settings(device).bindings[key.id]
        let highlighted = midi.lastMoved[device] == key || midi.learned == key
        HStack {
            Circle().fill(highlighted ? Color.accentColor : Color.clear).frame(width: 6, height: 6)
            VStack(alignment: .leading, spacing: 0) {
                Text(binding?.name ?? name)
                Text(key.label).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            Menu(binding.map(describe) ?? "Not assigned") { targets }.frame(maxWidth: 220)
            if key.kind == .cc, binding?.target.isContinuous == true {
                Toggle("Endless", isOn: Binding(get: { binding?.relative ?? false }, set: { v in
                    if var b = binding { b.relative = v; midi.bind(device, key, b) }
                })).toggleStyle(.checkbox).help("For endless knobs that send steps instead of a position")
            }
        }
    }

    func set(_ t: MIDITarget?) {
        midi.bind(device, key, t.map { MIDIBinding(target: $0, relative: templateRelative) })
    }

    @ViewBuilder var targets: some View {
        let s = state.sound, d = state.display
        Button("Not assigned") { set(nil) }
        Divider()
        Button("Volume (everything)") { set(.masterVolume) }
        Button("Focus app (the app in front)") { set(.focusApp) }
        Menu("An app's volume") {
            ForEach(s.apps + s.ignoredApps) { a in Button(a.name) { set(.appVolume([a.bundleID])) } }
        }
        Menu("Several apps together") {
            ForEach(s.apps + s.ignoredApps) { a in
                Button(a.name) {
                    var ids: [String] = []
                    if case .appVolume(let cur)? = midi.settings(device).bindings[key.id]?.target { ids = cur }
                    if ids.contains(a.bundleID) { ids.removeAll { $0 == a.bundleID } } else { ids.append(a.bundleID) }
                    set(ids.isEmpty ? nil : .appVolume(ids))
                }
            }
        }
        Menu("Mute several apps") {
            ForEach(s.apps + s.ignoredApps) { a in
                Button(a.name) {
                    var ids: [String] = []
                    if case .muteApps(let cur)? = midi.settings(device).bindings[key.id]?.target { ids = cur }
                    if ids.contains(a.bundleID) { ids.removeAll { $0 == a.bundleID } } else { ids.append(a.bundleID) }
                    set(ids.isEmpty ? nil : .muteApps(ids))
                }
            }
        }
        Menu("A speaker's volume") {
            ForEach(s.visibleOutputs, id: \.uid) { o in Button(s.name(o.uid)) { set(.deviceVolume(o.uid)) } }
        }
        Button("Microphone level") { set(.micVolume) }
        Button("Brightness (selected displays)") { set(.brightness) }
        Menu("A display's brightness") {
            ForEach(d.displays) { x in Button(d.name(x.uuid)) { set(.displayBrightness(x.uuid)) } }
        }
        Divider()
        Button("Mute everything") { set(.action(ControlAction(.mute))) }
        Button("Mute the microphone") { set(.action(ControlAction(.micMute))) }
        Menu("Apply a preset") {
            ForEach(state.presets.presets) { p in Button("\(p.emoji) \(p.name)") { set(.action(ControlAction(.preset, p.id.uuidString))) } }
        }
        Button("Next preset") { set(.action(ControlAction(.nextPreset))) }
        Button("Previous preset") { set(.action(ControlAction(.previousPreset))) }
        Button("Next input device") { set(.action(ControlAction(.nextInput))) }
        Button("Previous input device") { set(.action(ControlAction(.previousInput))) }
        Button("Play or pause") { set(.action(ControlAction(.playPause))) }
        Button("Next track") { set(.action(ControlAction(.nextTrack))) }
        Button("Previous track") { set(.action(ControlAction(.previousTrack))) }
        Button("Show or hide the panel") { set(.action(ControlAction(.panel))) }
    }

    func describe(_ b: MIDIBinding) -> String {
        let s = state.sound, d = state.display
        let appName: (String) -> String = { id in s.apps.first { $0.bundleID == id }?.name ?? id }
        switch b.target {
        case .masterVolume: return "Volume"
        case .focusApp: return "Focus app"
        case .appVolume(let ids): return ids.count == 1 ? "\(appName(ids[0])) volume" : "\(ids.count) apps' volume"
        case .muteApps(let ids): return "Mute \(ids.count) app\(ids.count == 1 ? "" : "s")"
        case .deviceVolume(let uid): return "\(s.name(uid)) volume"
        case .micVolume: return "Microphone level"
        case .brightness: return "Brightness"
        case .displayBrightness(let uuid): return "\(d.name(uuid)) brightness"
        case .action(let a): return state.title(a)
        }
    }
}
