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
                let meters = mix.running ? mix.meters : [:]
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
                            meter: meters["apps"], reset: { mix.resetGain("apps") }) { mix.prefs.appGain = $0 } mute: { mix.prefs.appMuted.toggle() }
                    }
                    Text("MICROPHONES").font(.caption2.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
                    ForEach(mix.availableMics, id: \.uid) { d in
                        let on = mix.prefs.mics.contains(d.uid)
                        HStack(spacing: 6) {
                            Toggle("", isOn: Binding(get: { on }, set: { _ in mix.toggleMic(d.uid) })).toggleStyle(.checkbox).labelsHidden()
                            if on {
                                row(symbol: (mix.prefs.micMuted[d.uid] ?? false) ? "mic.slash.fill" : "mic.fill", name: state.sound.name(d.uid),
                                    gain: mix.prefs.micGains[d.uid] ?? 1, muted: mix.prefs.micMuted[d.uid] ?? false, meter: meters[d.uid],
                                    reset: { mix.resetGain(d.uid) }) {
                                    mix.prefs.micGains[d.uid] = $0
                                } mute: { mix.prefs.micMuted[d.uid] = !(mix.prefs.micMuted[d.uid] ?? false) }
                            } else {
                                Image(systemName: "mic").foregroundStyle(.secondary).frame(width: 22)
                                Text(state.sound.name(d.uid)).font(.system(size: 12 * state.ui.scale)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    if mix.running {
                        Text("LEVELS").font(.caption2.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
                        MixMeterRow(title: "Apps", meter: meters[MixMeters.appsGroup])
                        MixMeterRow(title: "Microphones", meter: meters[MixMeters.micsGroup])
                        MixMeterRow(title: "Combined", meter: meters[MixMeters.combined])
                        if mix.anyClipped {
                            HStack {
                                Text("Over 0 dBFS on a source or group isn't always clipping: only the combined input is cut there.")
                                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                Button("Clear All Clipping History") { mix.clearClipping() }.controlSize(.small)
                                    .help("Resets every clip flag; the sound isn't changed")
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
                    Picker("Inputs", selection: Binding(get: { mix.prefs.mode }, set: { mix.setMode($0) })) {
                        Text("Stereo: the Mix Input only").tag(InputMixMode.stereo)
                        Text("Combined and separate: the Mix and Split Inputs").tag(InputMixMode.combinedAndSeparate)
                    }.pickerStyle(.inline)
                } label: { Text(mix.prefs.mode == .stereo ? "Stereo" : "Combined + separate").font(.caption) }
                    .menuStyle(.borderlessButton).fixedSize().help("Which inputs Input Mix makes")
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
                Text(mix.prefs.mode == .stereo
                     ? "Record from “Grabwell Mix Input” (everything in stereo)."
                     : "Record from “Grabwell Mix Input” (everything in stereo) or “Grabwell Split Input” (microphones first, then the apps on their own two channels).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    func row(symbol: String, name: String, gain: Float, muted: Bool, meter: MixMeter?, reset: @escaping () -> Void,
             set: @escaping (Float) -> Void, mute: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            IconButton(symbol: symbol, help: muted ? "Unmute \(name)" : "Mute \(name)", tint: muted ? .red : nil, action: mute)
            Text(name).font(.system(size: 12 * state.ui.scale)).lineLimit(1).frame(width: 90, alignment: .leading)
            LevelSlider(value: Double(gain), range: 0...2, level: meter.map { Double(min($0.level, 2)) / 2 }, marker: 1, muted: muted,
                        label: "\(name) level in the mix (double-click for 0 dB)", onReset: reset) { set(Float($0)) }
            ActivityDot(meter: meter)
            if meter?.clipped == true { ClipFlag() }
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

/// A group meter (E-06): level after gain and mute, a held peak, the level in dBFS and a clip flag.
struct MixMeterRow: View {
    @EnvironmentObject var state: AppState
    let title: String
    let meter: MixMeter?
    var body: some View {
        let m = meter ?? MixMeter()
        HStack(spacing: 6) {
            Text(title).font(.system(size: 11 * state.ui.scale)).frame(width: 90, alignment: .leading)
            MeterBar(level: m.level, held: m.heldPeak)
            Text(MixMeter.text(m.level)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).frame(width: 48, alignment: .trailing)
                .help("Level now; held peak \(MixMeter.text(m.heldPeak))")
            if m.clipped { ClipFlag() } else { Color.clear.frame(width: 12, height: 12) }
        }
    }
}

/// A bar from −60 to +6 dBFS with a mark at 0 dBFS and the held peak.
struct MeterBar: View {
    let level: Float
    let held: Float
    static func position(_ v: Float) -> Double { (MixMeter.dBFS(v) + 60) / 66 }
    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule().fill(level > 1 ? Color.red : MixMeter.dBFS(level) > -6 ? Color.yellow : Color.green)
                    .frame(width: max(0, Self.position(level)) * w)
                Rectangle().fill(Color.primary.opacity(0.5)).frame(width: 1).offset(x: 60.0 / 66 * w)
                if held > 0.001 {
                    Rectangle().fill(held > 1 ? Color.red : Color.primary.opacity(0.8)).frame(width: 2).offset(x: Self.position(held) * w - 1)
                }
            }
        }.frame(height: 5)
    }
}

/// Lights while a signal comes in, even when the source is muted.
struct ActivityDot: View {
    let meter: MixMeter?
    var body: some View {
        Circle().fill(meter?.isActive == true ? Color.green : Color.secondary.opacity(0.25)).frame(width: 6, height: 6)
            .help(meter.map { "Incoming signal (before mute): \(MixMeter.text($0.activity ?? 0)). Level: \(MixMeter.text($0.level)), held peak \(MixMeter.text($0.heldPeak))." } ?? "No signal")
    }
}

struct ClipFlag: View {
    var body: some View {
        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).font(.system(size: 11))
            .help("Went over 0 dBFS. Lower this level, or clear the clipping history.")
    }
}
