import SwiftUI
import AppKit
import AppModel
import SoundCore

/// Input Mix (E-02…E-05): tick apps and microphones, Start, then pick "Grabwell Mix Input" or "Grabwell Split Input"
/// in a recorder or meeting app.
struct InputMixCard: View {
    @EnvironmentObject var state: AppState
    var openSettings: (SettingsPage?) -> Void
    @State private var showTip = false

    var body: some View {
        let mix = state.inputMix
        Card(card: .inputMix, accessory: {
            IconButton(symbol: "questionmark.circle", help: "Recording tips") { showTip.toggle() }
                .popover(isPresented: $showTip) { tip.padding(14).frame(width: 320) }
        }) {
            TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                let levels = mix.running ? mix.levels() : [:]
                VStack(alignment: .leading, spacing: 6) {
                    Text("APPS").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    if mix.availableApps.isEmpty { Text("Apps appear here while they make sound.").font(.caption).foregroundStyle(.secondary) }
                    ForEach(mix.availableApps, id: \.id) { a in
                        HStack(spacing: 6) {
                            Toggle("", isOn: Binding(get: { mix.prefs.apps.contains(a.id) }, set: { _ in mix.toggleApp(a.id) })).toggleStyle(.checkbox).labelsHidden()
                            AppIcon(bundleID: a.id).frame(width: 16, height: 16)
                            Text(a.name).font(.system(size: 12 * state.ui.scale)).lineLimit(1).foregroundStyle(a.running ? .primary : .secondary)
                        }
                    }
                    if !mix.prefs.apps.isEmpty {
                        row(symbol: mix.prefs.appMuted ? "speaker.slash.fill" : "app.fill", name: "Apps", gain: mix.prefs.appGain, muted: mix.prefs.appMuted,
                            level: levels["apps"]) { mix.prefs.appGain = $0 } mute: { mix.prefs.appMuted.toggle() }
                    }
                    Text("MICROPHONES").font(.caption2.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
                    ForEach(mix.availableMics, id: \.uid) { d in
                        let on = mix.prefs.mics.contains(d.uid)
                        HStack(spacing: 6) {
                            Toggle("", isOn: Binding(get: { on }, set: { _ in mix.toggleMic(d.uid) })).toggleStyle(.checkbox).labelsHidden()
                            if on {
                                row(symbol: (mix.prefs.micMuted[d.uid] ?? false) ? "mic.slash.fill" : "mic.fill", name: state.sound.name(d.uid),
                                    gain: mix.prefs.micGains[d.uid] ?? 1, muted: mix.prefs.micMuted[d.uid] ?? false, level: levels[d.uid]) {
                                    mix.prefs.micGains[d.uid] = $0
                                } mute: { mix.prefs.micMuted[d.uid] = !(mix.prefs.micMuted[d.uid] ?? false) }
                            } else {
                                Image(systemName: "mic").foregroundStyle(.secondary).frame(width: 22)
                                Text(state.sound.name(d.uid)).font(.system(size: 12 * state.ui.scale)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
            }
            if let p = mix.problem { Text(p).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button(mix.running ? "Stop Input Mix" : "Start Input Mix") { if mix.running { mix.stop() } else { mix.start() } }
                    .disabled(!mix.running && !mix.canStart)
                Toggle("Test tone", isOn: Binding(get: { mix.testTone }, set: { mix.testTone = $0 })).toggleStyle(.checkbox)
                    .disabled(!mix.running).help("A soft 440 Hz tone in the Mix input, to check levels in your recorder")
                Spacer()
                Menu {
                    Button("Save Setup…") {
                        if let n = askForText(title: "Save Input Mix Setup", message: "Saves which apps and microphones are ticked and their levels.", value: ""), !n.isEmpty { mix.saveSetup(n) }
                    }
                    if !mix.prefs.presets.isEmpty {
                        Divider()
                        ForEach(mix.prefs.presets.keys.sorted(), id: \.self) { n in Button(n) { mix.loadSetup(n) } }
                    }
                } label: { Image(systemName: "tray.and.arrow.down") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Input Mix setups")
            }
            if mix.running {
                Text("Record from “Grabwell Mix Input” (everything in stereo) or “Grabwell Split Input” (microphones first, then the apps on their own two channels).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    func row(symbol: String, name: String, gain: Float, muted: Bool, level: Float?, set: @escaping (Float) -> Void, mute: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            IconButton(symbol: symbol, help: muted ? "Unmute \(name)" : "Mute \(name)", tint: muted ? .red : nil, action: mute)
            Text(name).font(.system(size: 12 * state.ui.scale)).lineLimit(1).frame(width: 90, alignment: .leading)
            LevelSlider(value: Double(gain), range: 0...2, level: level.map { Double($0) }, marker: 1, muted: muted, label: "\(name) level in the mix") { set(Float($0)) }
            if (level ?? 0) >= 0.99 { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).help("Clipping: lower this level") }
        }
    }

    var tip: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recording tips").font(.headline)
            Text("• Needs System Audio Recording for apps and Microphone access for microphones.")
            Text("• If a QuickTime recording is silent, allow QuickTime in System Settings › Privacy & Security › Microphone. Reopening the same input in QuickTime can record silence: choose another input and then this one again.")
            Text("• Recording through sleep isn't guaranteed.")
            Text("• The inputs exist only while Input Mix runs; after a restart your ticks are kept but nothing is captured until you press Start.")
        }.font(.callout).fixedSize(horizontal: false, vertical: true)
    }
}
