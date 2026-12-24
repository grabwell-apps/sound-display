import SwiftUI
import AppKit
import AppModel
import SoundCore

// MARK: Overview

struct HeroCard: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        let s = state.sound
        let group = s.activeGroup
        Card(card: .hero) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(group.count == 1 ? s.name(group[0]) : "\(group.count) Outputs")
                        .font(.system(size: 13 * state.ui.scale, weight: .semibold)).lineLimit(1)
                    Spacer()
                    ForEach(group.prefix(4), id: \.self) { uid in
                        Image(systemName: icon(uid)).font(.system(size: 11)).foregroundStyle(.secondary).help(s.name(uid))
                    }
                    if group.count > 4 { Text("+\(group.count - 4)").font(.caption2).foregroundStyle(.secondary) }
                    if s.mode == .engine {
                        if group.contains(where: { s.device($0)?.transport == .bluetooth }) {
                            IconButton(symbol: "arrow.triangle.2.circlepath", help: "Resync speakers (Bluetooth timing can drift)") { s.resync() }
                        }
                        Image(systemName: "waveform.circle.fill").foregroundStyle(state.ui.accentColor).help("Mixing with the sound engine")
                    }
                }
                HStack(spacing: 8) {
                    IconButton(symbol: s.masterMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                               help: s.masterMuted ? "Unmute all" : "Mute all", tint: s.masterMuted ? .red : nil) {
                        s.setMasterMuted(!s.masterMuted)
                    }
                    HoverRow { hovering in
                        LevelSlider(value: Double(s.masterVolume), muted: s.masterMuted, hovering: hovering, label: "Group volume") {
                            s.setMasterVolume(Float($0))
                        }
                    }
                    Text(percent(Double(s.masterVolume))).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
                }
            }
        }
    }

    func icon(_ uid: String) -> String {
        state.sound.deviceSettings(uid).icon ?? state.sound.device(uid).map { DeviceIcons.automatic($0) } ?? "speaker.wave.2"
    }
}

/// Tracks the pointer over a row so its slider can show its thumb.
struct HoverRow<Content: View>: View {
    @ViewBuilder var content: (Bool) -> Content
    @State private var hovering = false
    var body: some View { content(hovering).onHover { hovering = $0 } }
}

// MARK: Outputs

struct OutputsCard: View {
    @EnvironmentObject var state: AppState
    @State private var showHidden = false
    var body: some View {
        let s = state.sound
        Card(card: .outputs, accessory: { LayoutMenu(card: .outputs) }) {
            if !state.ui.hideOutputList {
                VStack(spacing: 4) {
                    if s.activeGroup.count > 1 && s.canProcess { LayoutBar() }
                    if let note = s.alignmentNote {
                        Label(note, systemImage: "timer").font(.caption2).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(s.visibleOutputs) { d in OutputRow(device: d) }
                    let offline = s.offlineOutputs.filter { s.settings.showOfflineOutputs || s.settings.group.contains($0) }
                    if !offline.isEmpty, let count = s.offlineSummary(s.visibleOutputs.map(\.uid) + s.offlineOutputs) {
                        Text(count).font(.caption2).foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(offline, id: \.self) { uid in OfflineOutputRow(uid: uid) }
                    let hidden = s.hiddenDevices.filter(\.hasOutput)
                    if !hidden.isEmpty {
                        Button(showHidden ? "Hide \(hidden.count) hidden" : "\(hidden.count) hidden…") { showHidden.toggle() }
                            .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                        if showHidden {
                            ForEach(hidden) { d in
                                HStack {
                                    Text(s.name(d.uid)).foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Show") { s.edit(d.uid) { $0.hidden = false } }.controlSize(.small)
                                }.font(.system(size: 12))
                            }
                        }
                    }
                }
            }
        }
    }
}

struct LayoutMenu: View {
    @EnvironmentObject var state: AppState
    let card: PanelCard
    var body: some View {
        Menu {
            Picker("Rows", selection: Binding(get: { state.ui.rowLayouts[card] ?? .follow }, set: { state.ui.rowLayouts[card] = $0 })) {
                ForEach(RowLayout.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.inline)
        } label: {
            Image(systemName: "rectangle.grid.1x2").font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Row layout")
    }
}

struct OutputRow: View {
    @EnvironmentObject var state: AppState
    let device: AudioDevice
    @State private var expanded = false
    @State private var hovering = false
    @State private var showEffects = false

    var body: some View {
        let s = state.sound
        let uid = device.uid
        let selected = s.isSelected(uid)
        // A monitor's speakers with no volume of their own can often be set over the cable (DDC).
        let monitor = s.volume(uid) == nil ? state.display.displayForSpeaker(device) : nil
        let vol = s.volume(uid) ?? monitor.flatMap { state.display.speakerVolume($0.uuid) }.map(Float.init)
        let setVol: (Float) -> Void = { v in if let monitor { state.display.setSpeakerVolume(monitor.uuid, Double(v)) } else { s.setVolume(uid, v) } }
        let muted = s.isMuted(uid)
        let ds = s.deviceSettings(uid)
        let two = state.ui.layout(.outputs) == .twoRows
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                IconButton(symbol: muted ? "speaker.slash" : (ds.icon ?? DeviceIcons.automatic(device)),
                           help: muted ? "Unmute \(s.name(uid))" : "Mute \(s.name(uid))", active: selected, tint: muted ? .red : nil) {
                    s.setMuted(uid, !muted)
                }
                Text(s.name(uid)).font(.system(size: 12.5 * state.ui.scale)).lineLimit(1)
                    .foregroundStyle(selected ? .primary : .secondary)
                if device.transport == .airPlay {
                    Image(systemName: "airplayaudio").font(.caption2).foregroundStyle(.secondary)
                        .help("AirPlay: plays about 2 seconds late; other speakers wait for it when lined up. Right-click to choose the receiver.")
                }
                if let b = state.battery.levels[device.name] {
                    Text(b).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).help("Battery")
                }
                if s.callModeOutputs.contains(uid) {
                    Button {
                        if !s.fixCallMode() { alertUser("There's no other microphone to switch to, so these headphones stay in call quality while their microphone is in use.") }
                    } label: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    .buttonStyle(.plain)
                    .help("Call quality (mono, 16 kHz) because the headphones' microphone is in use. Click to use another microphone and get stereo back.")
                }
                if selected && s.activeGroup.count > 1 && ds.role != 0 {
                    let active = s.effectiveRole(uid) == ds.speakerRole
                    Text(ds.speakerRole.short).font(.caption2.bold()).padding(.horizontal, 4)
                        .background(Capsule().fill(state.ui.accentColor.opacity(active ? 0.25 : 0.08)))
                        .foregroundStyle(active ? .primary : .tertiary)
                        .help(active ? "Plays \(ds.speakerRole.title)" : "\(ds.speakerRole.title) (waiting for the layout to be complete)")
                }
                if ds.swapChannels {
                    Image(systemName: "arrow.left.arrow.right").font(.caption2).foregroundStyle(.secondary).help("Left and right are swapped")
                }
                if let t = s.channelTest?.current, t.uid == uid {
                    Text("♪ \(t.label)").font(.caption2.bold()).foregroundStyle(state.ui.accentColor)
                }
                if !two, let vol, selected {
                    LevelSlider(value: Double(vol), level: meter, muted: muted, hovering: hovering, label: "\(s.name(uid)) volume") { setVol(Float($0)) }
                        .frame(maxWidth: 110)
                }
                Spacer(minLength: 4)
                if hovering || expanded || !ds.effects.slots.isEmpty {
                    IconButton(symbol: "slider.horizontal.3", help: "Effects for \(s.name(uid))", active: !ds.effects.isEmpty) { showEffects = true }
                        .popover(isPresented: $showEffects) { EffectsEditor(target: .output(uid)).environmentObject(state) }
                    IconButton(symbol: expanded ? "chevron.up" : "chevron.down", help: "Delay, balance, role and channels") { expanded.toggle() }
                }
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? AnyShapeStyle(state.ui.accentFill) : AnyShapeStyle(Color.secondary.opacity(0.5)))
            }
            if two, selected || hovering {
                HStack(spacing: 6) {
                    if let vol {
                        LevelSlider(value: Double(vol), level: meter, muted: muted, hovering: hovering, label: "\(s.name(uid)) volume") { setVol(Float($0)) }
                        if let r = readout(Double(vol), state.ui.readouts) { Text(r).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).frame(width: 40) }
                    } else {
                        Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.tertiary)
                        Text(device.hasOutput ? "No volume control: allow System Audio Recording to set it here" : "").font(.caption2).foregroundStyle(.tertiary)
                    }
                }.padding(.leading, 28)
            }
            RoutedAppRows(uid: uid).padding(.leading, 28)
            if expanded { OutputDetails(uid: uid).padding(.leading, 28) }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture { s.toggle(uid) }
        .onHover { hovering = $0 }
        .background(ScrollCatcher { steps, fine in
            guard let v = s.volume(uid) else { return }
            let st = s.step(uid) / (fine ? 4 : 1)
            s.setVolume(uid, v + Float(steps) * st)
        })
        .contextMenu { DeviceMenu(device: device, list: s.visibleOutputs, output: true) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(s.name(uid)), \(selected ? "playing" : "not playing")")
    }

    private var meter: Double? {
        guard state.sound.mode == .engine else { return nil }
        let l = state.sound.engine.level(output: device.uid)
        return Double(max(l.0, l.1))
    }
}

struct OutputDetails: View {
    @EnvironmentObject var state: AppState
    let uid: String
    var body: some View {
        let s = state.sound
        let ds = s.deviceSettings(uid)
        let processing = state.sound.canProcess
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Delay").frame(width: 56, alignment: .leading)
                LevelSlider(value: ds.delayMs, range: 0...500, locked: !processing, hovering: true, label: "Delay") { v in s.edit(uid) { $0.delayMs = (v / 5).rounded() * 5 } }
                Text("\(Int(ds.delayMs)) ms").monospacedDigit().frame(width: 52, alignment: .trailing)
            }
            let auto = s.autoDelay(uid)
            if auto >= 1 {
                Text("Plus \(Int(auto.rounded())) ms added automatically to line up with slower speakers")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            HStack {
                Text("Balance").frame(width: 56, alignment: .leading)
                LevelSlider(value: ds.balance, range: -1...1, marker: 0, locked: !processing, hovering: true, label: "Balance") { v in
                    s.edit(uid) { $0.balance = abs(v) < 0.04 ? 0 : v }
                }
                Text(ds.balance == 0 ? "Centre" : ds.balance < 0 ? "L \(Int(-ds.balance * 100))" : "R \(Int(ds.balance * 100))")
                    .monospacedDigit().frame(width: 52, alignment: .trailing)
            }
            if s.activeGroup.count > 1 && s.isSelected(uid) {
                Picker("Role", selection: Binding(get: { ds.speakerRole }, set: { s.setRole(uid, $0) })) {
                    Text(SpeakerRole.full.title).tag(SpeakerRole.full)
                    ForEach(s.settings.layout.roles) { Text($0.title).tag($0) }
                }.disabled(!processing).help("What this speaker plays in the \(s.settings.layout.title) layout")
            }
            ChannelTools(uid: uid).disabled(!processing)
            if !processing {
                PermissionHint()
            }
        }
        .font(.system(size: 11))
        .onTapGesture {}
    }
}

/// Layout chooser, test and swap for a group of speakers (B-22, B-23).
struct LayoutBar: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        let s = state.sound
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Menu {
                    Picker("Layout", selection: Binding(get: { s.settings.layout }, set: { s.setLayout($0) })) {
                        ForEach(SpeakerLayout.allCases) { Text($0.title).tag($0) }
                    }.pickerStyle(.inline)
                    Divider()
                    Button("Swap Left and Right Speakers") { s.swapSides() }
                    Button("Clear Speaker Roles") { s.clearRoles() }
                } label: {
                    Label(s.settings.layout.title, systemImage: "hifispeaker.2").font(.caption)
                }
                .menuStyle(.borderlessButton).fixedSize().help("Speaker layout: give speakers roles in their rows (expand a row)")
                Spacer()
                if s.channelTest != nil {
                    Button("Stop Test") { s.stopChannelTest() }.controlSize(.small)
                } else if !s.effectiveRoles.isEmpty {
                    Button("Test Speakers") { if let e = s.startChannelTest(nil) { s.notice = e } }.controlSize(.small)
                        .help("A quiet tone on each speaker of the layout in turn")
                }
            }
            if let note = s.layoutNote {
                Text(note).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            let unstable = s.unstableLayoutSpeakers
            if !unstable.isEmpty {
                Label("\(unstable.map(s.name).joined(separator: ", ")): Bluetooth timing wanders, so the stereo image may move.",
                      systemImage: "exclamationmark.triangle").font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Test tone, swap, physical channels and reset for one speaker (B-23).
struct ChannelTools: View {
    @EnvironmentObject var state: AppState
    let uid: String
    var body: some View {
        let s = state.sound
        let ds = s.deviceSettings(uid)
        let count = s.device(uid)?.outputChannels ?? 2
        let testing = s.channelTest?.current.uid == uid
        HStack(spacing: 6) {
            Button(testing ? "Stop" : "Test L/R") {
                if testing { s.stopChannelTest() } else if let e = s.startChannelTest(uid) { s.notice = e }
            }.controlSize(.small).help("A quiet tone on the left channel, then the right")
            Toggle("Swap L/R", isOn: Binding(get: { ds.swapChannels }, set: { s.setSwapChannels(uid, $0) }))
                .toggleStyle(.checkbox).controlSize(.small)
            Spacer()
            if ds.hasChannelChanges {
                Button("Reset Channels") { s.resetChannels(uid) }.controlSize(.small).help("Back to the device's own left and right")
            }
        }
        if count > 2 {
            let channels = Array(1...min(count, 32))
            if s.effectiveRole(uid) != .full {
                Picker("Physical channel", selection: Binding(get: { ds.leftChannel ?? 0 }, set: { c in
                    s.setPhysicalChannels(uid, left: c == 0 ? nil : c, right: c == 0 ? nil : c)
                })) {
                    Text("Default").tag(0)
                    ForEach(channels, id: \.self) { Text("Channel \($0)").tag($0) }
                }
            } else {
                HStack {
                    Picker("Left", selection: Binding(get: { ds.leftChannel ?? 0 }, set: { c in s.setPhysicalChannels(uid, left: c == 0 ? nil : c, right: ds.rightChannel) })) {
                        Text("Default").tag(0)
                        ForEach(channels, id: \.self) { Text("Channel \($0)").tag($0) }
                    }
                    Picker("Right", selection: Binding(get: { ds.rightChannel ?? 0 }, set: { c in s.setPhysicalChannels(uid, left: ds.leftChannel, right: c == 0 ? nil : c) })) {
                        Text("Default").tag(0)
                        ForEach(channels, id: \.self) { Text("Channel \($0)").tag($0) }
                    }
                }
            }
        }
    }
}

/// An output that isn't connected (B-21): name, last sample rate, and whether it rejoins the group.
struct OfflineOutputRow: View {
    @EnvironmentObject var state: AppState
    let uid: String
    var body: some View {
        let s = state.sound
        let inGroup = s.settings.group.contains(uid)
        HStack(spacing: 6) {
            Image(systemName: "bolt.horizontal.circle").foregroundStyle(.tertiary).frame(width: 20)
            Text(s.name(uid)).foregroundStyle(.tertiary).lineLimit(1)
            Text("(Offline output)").font(.caption2).foregroundStyle(.tertiary)
            Spacer()
            if let r = s.lastSampleRate(uid) {
                Text(String(format: "%g kHz", r / 1000)).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary).help("Sample rate when last connected")
            }
            if inGroup { Image(systemName: "arrow.uturn.left.circle").font(.caption2).foregroundStyle(.tertiary) }
        }
        .font(.system(size: 12))
        .help(inGroup ? "In the group: plays again when it reconnects" : "Not connected. It keeps its place in lists and presets.")
        .contextMenu {
            Button("Forget \(s.name(uid))") { s.forgetDevice(uid) }
        }
    }
}

struct PermissionHint: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.shield").foregroundStyle(.orange)
            Text("Needs the System Audio Recording permission.").font(.caption)
            Spacer()
            Button("Allow…") {
                AudioCapturePermission.request { _ in state.sound.applyRouting() }
                if AudioCapturePermission.state == .denied { NSWorkspace.shared.open(AudioCapturePermission.settingsURL) }
            }.controlSize(.small)
        }
    }
}

/// Right-click menu for a device row.
struct DeviceMenu: View {
    @EnvironmentObject var state: AppState
    let device: AudioDevice
    let list: [AudioDevice]
    let output: Bool
    var body: some View {
        let s = state.sound
        let uid = device.uid
        if output { Button("Play Only on \(s.name(uid))") { s.selectOnly(uid) } }
        let sources = output ? s.sources(uid) : []
        if sources.count > 1 {
            Menu(device.transport == .airPlay ? "AirPlay Receiver" : "Source") {
                ForEach(sources) { src in
                    Button("\(src.selected ? "✓ " : "")\(src.name)") { s.selectSource(uid, src.id) }
                }
            }
        }
        Button("Rename…") {
            if let n = askForText(title: "Rename \(device.name)", message: "Leave empty to use the device's own name.", value: s.name(uid)) {
                s.edit(uid) { $0.name = n.trimmingCharacters(in: .whitespaces).isEmpty ? nil : n }
            }
        }
        Menu("Icon") {
            Button("Automatic") { s.edit(uid) { $0.icon = nil } }
            Divider()
            ForEach(DeviceIcons.categories, id: \.1) { c in
                Button { s.edit(uid) { $0.icon = c.1 } } label: { Label(c.0, systemImage: c.1) }
            }
        }
        if output {
            // L-11: an output an app plays on can't be hidden by accident (the notice says why).
            Button("Hide") { s.hideOutput(uid) }
        } else {
            Button("Hide") { s.edit(uid) { $0.hidden = true } }
        }
        Divider()
        Button("Move to Top") { s.move(uid, .top, among: list) }
        Button("Move Up") { s.move(uid, .up, among: list) }
        Button("Move Down") { s.move(uid, .down, among: list) }
    }
}

// MARK: Apps

struct AppsCard: View {
    @EnvironmentObject var state: AppState
    var openSettings: (SettingsPage?) -> Void
    @State private var showIgnored = false
    var body: some View {
        let s = state.sound
        Card(card: .apps, accessory: { LayoutMenu(card: .apps) }) {
            VStack(spacing: 4) {
                if !state.sound.canProcess {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Set each app's volume and speaker.").font(.caption)
                        PermissionHint()
                    }
                }
                if s.apps.isEmpty {
                    Text("No app is playing sound.").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(s.apps) { a in AppRow(app: a) }
                if !s.ignoredApps.isEmpty {
                    Button(showIgnored ? "Hide ignored apps" : "\(s.ignoredApps.count) ignored…") { showIgnored.toggle() }
                        .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    if showIgnored {
                        ForEach(s.ignoredApps) { a in
                            HStack {
                                Text(a.name).foregroundStyle(.secondary)
                                Spacer()
                                Button("Restore") { s.setIgnored(a.bundleID, false) }.controlSize(.small)
                            }.font(.system(size: 12))
                        }
                    }
                }
            }
        }
    }
}

struct AppRow: View {
    @EnvironmentObject var state: AppState
    let app: AppAudio
    @State private var hovering = false
    @State private var showEffects = false
    var body: some View {
        let s = state.sound
        let a = app.settings
        let allowed = state.sound.canProcess
        let two = state.ui.layout(.apps) == .twoRows
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                AppIcon(bundleID: app.bundleID).frame(width: 18, height: 18)
                    .onTapGesture { s.setAppMuted(app.bundleID, !a.muted) }
                    .help(a.muted ? "Unmute \(app.name)" : "Mute \(app.name)")
                Text(app.name).font(.system(size: 12.5 * state.ui.scale)).lineLimit(1)
                    .foregroundStyle(app.isPlaying ? .primary : .secondary)
                if a.muted { Image(systemName: "speaker.slash.fill").font(.caption2).foregroundStyle(.red) }
                if !two { appSlider(allowed).frame(maxWidth: 110) }
                Spacer(minLength: 4)
                IconButton(symbol: a.boost ? "bolt.fill" : "bolt", help: "Boost \(app.name) to 2×", active: a.boost, tint: a.boost ? .yellow : nil) {
                    s.setAppBoost(app.bundleID, !a.boost)
                }.disabled(!allowed)
                if hovering || !a.effects.slots.isEmpty {
                    IconButton(symbol: "slider.horizontal.3", help: "Effects for \(app.name)", active: !a.effects.isEmpty) { showEffects = true }
                        .disabled(!allowed)
                        .popover(isPresented: $showEffects) { EffectsEditor(target: .app(app.bundleID)).environmentObject(state) }
                }
                RouteMenu(app: app).disabled(!allowed)
            }
            if two { appSlider(allowed).padding(.leading, 24) }
        }
        .padding(.vertical, 2)
        .onHover { hovering = $0 }
        .background(ScrollCatcher { steps, fine in
            guard allowed else { return }
            s.setAppVolume(app.bundleID, a.volume + Float(steps) * s.step() / (fine ? 4 : 1))
        })
        .contextMenu {
            Button(a.muted ? "Unmute" : "Mute") { s.setAppMuted(app.bundleID, !a.muted) }
            Button("Reset to Normal") { s.resetApp(app.bundleID) }
            Divider()
            Button("Ignore \(app.name)") { s.setIgnored(app.bundleID, true) }
        }
    }

    @ViewBuilder func appSlider(_ allowed: Bool) -> some View {
        let s = state.sound
        let a = app.settings
        HStack(spacing: 6) {
            LevelSlider(value: Double(a.volume), level: meter, locked: !allowed, muted: a.muted, hovering: hovering, label: "\(app.name) volume") {
                s.setAppVolume(app.bundleID, Float($0))
            }
            if let r = readout(Double(a.volume) * (a.boost ? 2 : 1), state.ui.readouts) {
                Text(r).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).frame(width: 40)
            }
        }
    }

    private var meter: Double? {
        guard state.sound.mode == .engine else { return nil }
        let l = state.sound.engine.level(source: app.bundleID)
        return Double(max(l.0, l.1))
    }
}

struct AppIcon: View {
    let bundleID: String
    var body: some View {
        if let img = SystemAppResolver().icon(for: bundleID) {
            Image(nsImage: img).resizable().interpolation(.high)
        } else {
            Image(systemName: "app.dashed").resizable().foregroundStyle(.secondary)
        }
    }
}

struct RouteMenu: View {
    @EnvironmentObject var state: AppState
    let app: AppAudio
    var body: some View {
        let s = state.sound
        let route = app.settings.route
        Menu {
            Button { s.setAppRoute(app.bundleID, nil) } label: {
                if route == nil { Label("Follow System Default", systemImage: "checkmark") } else { Text("Follow System Default") }
            }
            Divider()
            ForEach(s.visibleOutputs) { d in
                Button { s.setAppRoute(app.bundleID, d.uid) } label: {
                    if route == d.uid { Label(s.name(d.uid), systemImage: "checkmark") } else { Text(s.name(d.uid)) }
                }
            }
        } label: {
            Image(systemName: route == nil ? "arrow.triangle.branch" : (s.device(route!).map { DeviceIcons.automatic($0) } ?? "speaker.wave.2"))
                .font(.system(size: 11)).foregroundStyle(route == nil ? Color.secondary : state.ui.accentColor)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(route.map { "Plays on \(s.name($0))" } ?? "Plays on the selected speakers")
    }
}

// MARK: Input

struct InputCard: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        let s = state.sound
        Card(card: .input) {
            VStack(spacing: 4) {
                ForEach(s.visibleInputs) { d in InputRow(device: d) }
                if let uid = s.bluetoothLockConflict {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text("Lock microphone can't keep \(s.name(uid)) while “Keep headphones in high quality” is on.")
                            .font(.caption).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("Turn Off") { s.resolveBluetoothLockConflict() }.controlSize(.small)
                            .help("Turns off “Keep headphones in high quality” and goes back to the locked microphone")
                    }
                }
            }
        }
    }
}

struct InputRow: View {
    @EnvironmentObject var state: AppState
    let device: AudioDevice
    @State private var hovering = false
    var body: some View {
        let s = state.sound
        let uid = device.uid
        let selected = s.defaultInput == uid
        let muted = s.inputMuted(uid)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                IconButton(symbol: muted ? "mic.slash.fill" : (s.deviceSettings(uid).icon ?? DeviceIcons.automatic(device, input: true)),
                           help: muted ? "Unmute microphone" : "Mute microphone", active: selected, tint: muted ? .red : nil) {
                    s.setInputMuted(uid, !muted)
                }
                Text(s.name(uid)).font(.system(size: 12.5 * state.ui.scale)).lineLimit(1).foregroundStyle(selected ? .primary : .secondary)
                if device.transport == .bluetooth && selected {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
                        .help("A Bluetooth microphone turns headphones into call quality. Pick the built-in microphone for full-quality sound.")
                }
                Spacer()
                Image(systemName: selected ? "largecircle.fill.circle" : "circle").foregroundStyle(selected ? state.ui.accentColor : .secondary.opacity(0.5))
            }
            if selected, let v = s.inputVolume(uid) {
                LevelSlider(value: Double(v), muted: muted, hovering: hovering, label: "Input volume") { s.setInputVolume(uid, Float($0)) }
                    .padding(.leading, 28)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { s.selectInput(uid) }
        .onHover { hovering = $0 }
        .contextMenu { DeviceMenu(device: device, list: s.visibleInputs, output: false) }
    }
}
