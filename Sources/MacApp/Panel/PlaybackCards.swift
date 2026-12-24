import SwiftUI
import AppKit
import AppModel
import SoundCore

private func clock(_ s: Double) -> String {
    let t = max(0, Int(s.rounded()))
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
}

/// Now Playing (I-01): the music player, or the other app making sound while the music is paused.
struct NowPlayingCard: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        let pb = state.playback
        Card(card: .nowPlaying) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                content(pb).onAppear { pb.refresh() }
            }
            .task {
                while !Task.isCancelled {
                    state.playback.refresh()
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        }
    }

    @ViewBuilder func content(_ pb: PlaybackModel) -> some View {
        if let other = pb.otherApp, pb.nowPlaying?.isPlaying != true {
            Button { pb.media.open(bundleID: other.bundleID) } label: {
                HStack(spacing: 10) {
                    AppIcon(bundleID: other.bundleID).frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(other.name).font(.system(size: 13 * state.ui.scale, weight: .semibold)).lineLimit(1)
                        Text("Playing sound").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help("Bring \(other.name) forward")
        } else if let np = pb.nowPlaying {
            VStack(spacing: 6) {
                HStack(spacing: 10) {
                    Button { pb.media.open(bundleID: np.player.rawValue) } label: {
                        Group {
                            if let d = np.artwork, let img = NSImage(data: d) {
                                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                            } else {
                                ZStack { Color.primary.opacity(0.08); Image(systemName: "music.note").foregroundStyle(.secondary) }
                            }
                        }
                        .frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain).help("Open \(np.player.title)")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(np.title).font(.system(size: 13 * state.ui.scale, weight: .semibold)).lineLimit(1)
                        Text([np.artist, np.album].filter { !$0.isEmpty }.joined(separator: " — ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                if np.duration > 0 {
                    HStack(spacing: 6) {
                        Text(clock(np.position)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        LevelSlider(value: min(1, np.position / np.duration), label: "Position in \(np.title)") { f in
                            pb.seek(to: f * np.duration)
                        }
                        Text("-" + clock(np.duration - np.position)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 22) {
                    IconButton(symbol: "backward.fill", help: "Previous") { pb.command(.previous) }
                    IconButton(symbol: np.isPlaying ? "pause.fill" : "play.fill", help: np.isPlaying ? "Pause" : "Play") { pb.command(.playPause) }
                    IconButton(symbol: "forward.fill", help: "Next") { pb.command(.next) }
                }
            }
        } else {
            HStack {
                Image(systemName: "music.note").foregroundStyle(.secondary)
                Text("Nothing playing in Music or Spotify.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

/// Moon button in the panel header (I-03): pick a time; the countdown shows beside Settings.
struct SleepTimerButton: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        let pb = state.playback
        Menu {
            if pb.sleepEnd != nil {
                Button("Stop Sleep Timer") { pb.cancelSleep() }
                Divider()
            }
            ForEach([15, 30, 45, 60, 90, 120], id: \.self) { m in
                Button(m < 60 ? "\(m) minutes" : m == 60 ? "1 hour" : "\(m / 60) hours\(m % 60 == 0 ? "" : " \(m % 60) min")") { pb.startSleep(minutes: m) }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: pb.sleepEnd == nil ? "moon" : "moon.fill")
                if pb.sleepEnd != nil {
                    TimelineView(.periodic(from: .now, by: 1)) { t in
                        Text(clock(pb.sleepRemaining(at: t.date) ?? 0)).font(.caption.monospacedDigit())
                    }
                }
            }
            .foregroundStyle(pb.sleepEnd == nil ? AnyShapeStyle(Color.secondary) : AnyShapeStyle(state.ui.accentFill))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(pb.sleepEnd == nil ? "Sleep timer: pause and fade out after a while" : "Sleep timer running")
    }
}

/// Presets (H-01…H-05): apply with a click, save the current scene, emoji, rename, reorder, delete, edit.
struct PresetsCard: View {
    @EnvironmentObject var state: AppState
    @State private var editing: UUID?
    var body: some View {
        let pm = state.presets
        Card(card: .presets, accessory: {
            IconButton(symbol: "plus", help: "Save the current setup as a preset") {
                if let n = askForText(title: "Save Preset", message: "Saves the speakers and their levels, the microphone, app volumes and display brightness.", value: "Preset \(pm.presets.count + 1)"), !n.isEmpty {
                    state.presets.save(name: n)
                }
            }
        }) {
            if pm.presets.isEmpty {
                Text("Save your speakers, levels, apps and brightness as a preset, then switch with one click.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(pm.presets) { p in
                PresetRow(preset: p, current: pm.currentID == p.id) { editing = p.id }
                    .popover(isPresented: Binding(get: { editing == p.id }, set: { if !$0 { editing = nil } })) {
                        PresetEditor(id: p.id).environmentObject(state)
                    }
            }
        }
    }
}

struct PresetRow: View {
    @EnvironmentObject var state: AppState
    let preset: Preset
    let current: Bool
    var edit: () -> Void
    @State private var hovering = false
    var body: some View {
        let pm = state.presets
        let a = pm.available(preset)
        HStack(spacing: 8) {
            Menu {
                ForEach(["🎧", "🔊", "🎬", "🎮", "🎵", "💼", "🌙", "🏠", "🎤", "📺", "🖥️", "☕️"], id: \.self) { e in
                    Button(e) { state.presets.setEmoji(preset.id, e) }
                }
            } label: { Text(preset.emoji) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Choose an emoji")
            Button { apply() } label: {
                HStack {
                    Text(preset.name).font(.system(size: 12.5 * state.ui.scale, weight: current ? .semibold : .regular)).lineLimit(1)
                    Spacer()
                    if let l = preset.layoutLabel {
                        Text(l).font(.caption2.bold()).padding(.horizontal, 4).background(Capsule().fill(Color.secondary.opacity(0.15)))
                    }
                    if a.total > 0 && a.connected < a.total {
                        Text(a.connected == 0 ? "All offline" : "\(a.connected) of \(a.total) connected").font(.caption2).foregroundStyle(.secondary)
                    }
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!pm.canApply(preset))
            .help(pm.canApply(preset) ? "Apply \(preset.name)" : "None of this preset's speakers or displays are connected")
            if hovering { IconButton(symbol: "list.bullet", help: "Edit \(preset.name)", action: edit) }
        }
        .padding(.vertical, 3).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 7).fill(current ? state.ui.accentColor.opacity(0.18) : .clear))
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Apply") { apply() }
            Button("Overwrite with Current Settings") {
                if state.presets.overwrite(preset.id) { state.sound.notice = "“\(preset.name)” now holds the current settings. Undo is in its editor." }
            }
            Button("Edit…", action: edit)
            Button("Rename…") {
                if let n = askForText(title: "Rename Preset", message: "", value: preset.name), !n.isEmpty { state.presets.rename(preset.id, n) }
            }
            Button("Move Up") { state.presets.move(preset.id, up: true) }
            Button("Move Down") { state.presets.move(preset.id, up: false) }
            Divider()
            Button("Delete") { state.presets.delete(preset.id) }
        }
    }

    func apply() {
        guard let r = state.presets.apply(preset.id) else { return }
        if r.isPartial {
            let missing = r.missingOutputs.map(state.sound.name) + r.missingDisplays.map(state.display.name) + [r.missingInput].compactMap { $0 }.map(state.sound.name)
            state.sound.notice = "\(preset.name) applied. Not connected: \(missing.joined(separator: ", ")). They join when they come back."
        }
    }
}

/// The preset editor (H-06): Outputs, Input, Displays, Apps; changes save at once and can be undone.
struct PresetEditor: View {
    @EnvironmentObject var state: AppState
    let id: UUID
    var body: some View {
        let pm = state.presets
        if let p = pm.preset(id) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("\(p.emoji) \(p.name)").font(.headline)
                    Spacer()
                    Button("Undo") { state.presets.undo() }.disabled(!pm.canUndo).keyboardShortcut("z")
                }
                section("Outputs") {
                    ForEach(p.outputs, id: \.self) { uid in
                        HStack {
                            Text(state.sound.name(uid)).foregroundStyle(state.sound.isConnected(uid) ? .primary : .secondary)
                            Spacer()
                            if let v = p.outputStates[uid]?.volume {
                                Slider(value: Binding(get: { Double(v) }, set: { nv in state.presets.edit(id) { $0.outputStates[uid]?.volume = Float(nv) } }), in: 0...1)
                                    .frame(width: 110)
                                Text(percent(Double(v))).font(.caption.monospacedDigit()).frame(width: 36)
                            }
                            if let r = p.outputStates[uid]?.role, r != 0 {
                                Text(SpeakerRole(rawValue: r)?.short ?? "").font(.caption2.bold())
                            }
                            if !p.hasLayout {
                                IconButton(symbol: "minus.circle", help: "Remove from the preset") { state.presets.removeOutput(id, uid) }
                            }
                        }
                    }
                    if p.hasLayout {
                        Text("A \(p.layoutLabel == "Stereo" ? "stereo" : "surround") preset keeps its outputs. To change them, set up the speakers and choose Overwrite with Current Settings.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    let addable = state.sound.visibleOutputs.filter { !p.outputs.contains($0.uid) }
                    if !addable.isEmpty && !p.hasLayout {
                        Menu("Add Output Devices") {
                            ForEach(addable, id: \.uid) { d in Button(state.sound.name(d.uid)) { state.presets.addOutput(id, d.uid) } }
                        }.fixedSize()
                    }
                }
                section("Input") {
                    Picker("Microphone", selection: Binding(get: { p.input ?? "" }, set: { v in state.presets.edit(id) { $0.input = v.isEmpty ? nil : v } })) {
                        Text("Leave as it is").tag("")
                        ForEach(state.sound.visibleInputs, id: \.uid) { d in Text(state.sound.name(d.uid)).tag(d.uid) }
                        if let i = p.input, !state.sound.inputs.contains(where: { $0.uid == i }) { Text(state.sound.name(i)).tag(i) }
                    }.labelsHidden()
                }
                section("Displays") {
                    ForEach(p.displays.keys.sorted(), id: \.self) { uuid in
                        HStack {
                            Toggle(state.display.name(uuid), isOn: Binding(get: { p.displayGroup.contains(uuid) }, set: { on in
                                state.presets.edit(id) { if on { $0.displayGroup.append(uuid) } else { $0.displayGroup.removeAll { $0 == uuid } } }
                            })).toggleStyle(.checkbox)
                            Spacer()
                            let lv = p.displays[uuid]?.level ?? 1
                            Slider(value: Binding(get: { lv }, set: { nv in state.presets.edit(id) { $0.displays[uuid]?.level = nv } }),
                                   in: 0...((p.displays[uuid]?.upscale ?? false) ? 2 : 1)).frame(width: 110)
                            Text(percent(lv)).font(.caption.monospacedDigit()).frame(width: 36)
                        }
                    }
                }
                section("Apps") {
                    if p.apps.isEmpty { Text("Every app at normal volume.").font(.caption).foregroundStyle(.secondary) }
                    ForEach(p.apps.keys.sorted(), id: \.self) { bundle in
                        HStack {
                            AppIcon(bundleID: bundle).frame(width: 16, height: 16)
                            Text(state.sound.apps.first { $0.bundleID == bundle }?.name ?? bundle).lineLimit(1)
                            Spacer()
                            Text(percent(Double(p.apps[bundle]?.volume ?? 1))).font(.caption.monospacedDigit())
                            IconButton(symbol: "minus.circle", help: "Remove from the preset") { state.presets.edit(id) { $0.apps[bundle] = nil } }
                        }
                    }
                }
                Text("Changes are saved now and take effect the next time you apply the preset.").font(.caption).foregroundStyle(.secondary)
            }
            .padding(14)
            .frame(width: 360)
        }
    }

    func section<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            c()
        }
    }
}

struct PlaybackSettings: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        SettingsGroup(title: "Playback", footer: "When another app starts making sound (a call, a meeting, a video), Music or Spotify fades out and pauses, then picks up where it left off. Pressing play yourself overrides it. macOS asks once before the app can control Music or Spotify.") {
            Toggle("Step aside: pause music while other apps play sound", isOn: $state.playbackPrefs.stepAside)
            Picker("Sleep timer fades out over", selection: $state.playbackPrefs.sleepFade) {
                Text("No fade").tag(0.0); Text("10 seconds").tag(10.0); Text("30 seconds").tag(30.0); Text("1 minute").tag(60.0)
            }
        }
    }
}

/// Presets in the right-click status menu (H-02).
@MainActor enum PresetMenu {
    static func add(to menu: NSMenu, state: AppState) {
        let pm = state.presets
        guard !pm.presets.isEmpty else { return }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Presets", action: nil, keyEquivalent: "").isEnabled = false
        for p in pm.presets {
            let item = MenuAction.item("\(p.emoji)  \(p.name)") {
                // H-08: the preset's name in the centre of the screen.
                if state.presets.apply(p.id) != nil { (NSApp.delegate as? AppDelegate)?.automation?.feedback("preset") }
            }
            item.state = pm.currentID == p.id ? .on : .off
            item.isEnabled = pm.canApply(p)
            menu.addItem(item)
        }
    }
}

/// An NSMenuItem that runs a closure.
final class MenuAction: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }
    static func item(_ title: String, key: String = "", _ run: @escaping () -> Void) -> NSMenuItem {
        let a = MenuAction(run)
        let item = NSMenuItem(title: title, action: #selector(fire), keyEquivalent: key)
        item.target = a
        item.representedObject = a
        return item
    }
}
