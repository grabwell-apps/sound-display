import SwiftUI
import AppKit
import AVFoundation
import UniformTypeIdentifiers
import AppModel
import SoundCore

/// Edits the effect chain of one speaker or one app: equaliser, headphone correction, balance, Audio Units.
/// Effects run in order, top to bottom; each can be switched off, moved or removed. The headphone catalogue and the
/// plug-in list open in place of the chain (the editor itself sits in a popover).
struct EffectsEditor: View {
    @EnvironmentObject var state: AppState
    let target: SoundModel.EffectTarget
    @State private var selected: UUID?
    @State private var message: String?
    @State private var page = Page.chain

    enum Page { case chain, catalogue, plugins }

    var chain: EffectChain { state.sound.effects(target) }
    func save(_ c: EffectChain) { state.sound.setEffects(target, c) }
    var isOutput: Bool { if case .output = target { return true } else { return false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch page {
            case .chain: chainView
            case .catalogue:
                if case .output(let uid) = target {
                    CorrectionBrowser(uid: uid) { page = .chain }
                }
            case .plugins:
                PluginPicker(back: { page = .chain }) { ref in
                    var c = chain; let slot = EffectSlot(.unit(ref)); c.slots.append(slot); save(c); selected = slot.id; page = .chain
                }
            }
        }
        .padding(14)
        .frame(width: 380)
    }

    @ViewBuilder var chainView: some View {
        HStack {
            Text("Effects: \(state.sound.targetName(target))").font(.headline)
            Spacer()
            if chain.hasUnits {
                Menu {
                    Button(chain.unitsBypassed ? "Stop Bypassing Plug-ins" : "Bypass All Plug-ins") {
                        state.sound.setUnitsBypassed(target, !chain.unitsBypassed)
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize().help("Plug-in options")
            }
            AddEffectMenu(target: target, browse: { page = .catalogue }, plugins: { page = .plugins }) { slot in
                var c = chain; c.slots.append(slot); save(c); selected = slot.id
            }
        }
        if chain.slots.isEmpty {
            Text(isOutput ? "No effects yet. Add an equaliser, a headphone correction, balance or an Audio Unit plug-in."
                          : "No effects yet. Add an equaliser, balance or an Audio Unit plug-in.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if chain.unitsBypassed {
            Label("All plug-ins are bypassed. They can still be edited.", systemImage: "pause.circle")
                .font(.caption).foregroundStyle(.orange)
        }
        ForEach(Array(chain.slots.enumerated()), id: \.element.id) { i, slot in
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Toggle("", isOn: Binding(get: { !slot.bypass }, set: { on in var c = chain; c.slots[i].bypass = !on; save(c) }))
                        .toggleStyle(.switch).controlSize(.mini).labelsHidden().help(slot.bypass ? "Turn on" : "Turn off")
                    Button { selected = selected == slot.id ? nil : slot.id } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(slot.effect.title).font(.system(size: 12, weight: .medium))
                            if let sub = subtitle(slot) { Text(sub).font(.caption2).foregroundStyle(.secondary) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain)
                    IconButton(symbol: "arrow.up", help: "Move up") { guard i > 0 else { return }; var c = chain; c.slots.swapAt(i, i - 1); save(c) }
                    IconButton(symbol: "arrow.down", help: "Move down") { guard i + 1 < chain.slots.count else { return }; var c = chain; c.slots.swapAt(i, i + 1); save(c) }
                    Menu {
                        Button("Restore Added Settings") { message = state.sound.restoreAddedSettings(target, slot: slot.id) }
                        Divider()
                        Button("Remove") { var c = chain; c.slots.remove(at: i); save(c) }
                    } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("More")
                }
                if selected == slot.id { SlotEditor(target: target, index: i, message: $message, browse: { page = .catalogue }) }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
        }
        if let message {
            HStack(alignment: .top) {
                Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                IconButton(symbol: "xmark", help: "Dismiss") { self.message = nil }
            }
        }
        if case .output(let uid) = target {
            Toggle("Prepare Audio Processing", isOn: Binding(get: { state.sound.deviceSettings(uid).prepareProcessing },
                                                             set: { state.sound.setPrepareProcessing(uid, $0) }))
                .controlSize(.small)
                .help("Keeps this output ready, so turning effects on or adding it to a group causes no short gap. Adds a little latency.")
            Text("Signal path: app → app effects → app volume → speaker effects → delay → speaker.").font(.caption2).foregroundStyle(.tertiary)
        }
        if let hint = state.sound.prepareHint {
            Text(hint).font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// "Bypassed · Editable", "instance 2 of 3", or a correction's creator.
    func subtitle(_ slot: EffectSlot) -> String? {
        var parts: [String] = []
        switch slot.effect {
        case .unit(let ref):
            if chain.unitsBypassed { parts.append("Bypassed · Editable") }
            if let n = state.sound.unitInstance(target, slot: slot.id) { parts.append("instance \(n.number) of \(n.count)") }
            if let p = ref.preset { parts.append(p) }
        case .correction(_, _, _, let src):
            if let src { parts.append("by \(src.creator)") }
        default: break
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct AddEffectMenu: View {
    @EnvironmentObject var state: AppState
    let target: SoundModel.EffectTarget
    let browse: () -> Void
    let plugins: () -> Void
    let add: (EffectSlot) -> Void
    var body: some View {
        Menu("Add") {
            Button("Equalizer") { add(EffectSlot(EffectChain.defaultEqualizer)) }
            if case .output(let uid) = target {
                // Headphone correction is for outputs only, one per output.
                Button("Headphone Correction…") { browse() }
                Button("Headphone Correction from File…") {
                    if let r = importProfile() { state.sound.applyCorrection(.correction(name: r.0, bands: r.1.bands, preampDb: r.1.preampDb), to: uid) }
                }
            }
            Button("Balance") { add(EffectSlot(.balance(0))) }
            Button("Audio Unit…") { plugins() }
        }
        .fixedSize()
    }
}

/// Reads an Equalizer APO / AutoEq text file.
@MainActor
func importProfile() -> (String, CorrectionProfileParser.Result)? {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.plainText, UTType(filenameExtension: "txt") ?? .plainText]
    panel.message = "Choose a headphone correction file (Equalizer APO or AutoEq “ParametricEQ” text)."
    guard panel.runModal() == .OK, let url = panel.url, let text = try? String(contentsOf: url) else { return nil }
    do {
        let r = try CorrectionProfileParser.parse(text)
        return (url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: " ParametricEQ", with: ""), r)
    } catch CorrectionProfileParser.Failure.tooManyFilters(let n) {
        alertUser("This file has \(n) filters; up to 32 are supported.")
    } catch {
        alertUser("No filters found in this file. It should have lines like “Filter 1: ON PK Fc 105 Hz Gain -3.1 dB Q 0.70”.")
    }
    return nil
}

@MainActor
func alertUser(_ text: String) {
    let a = NSAlert(); a.messageText = text; a.runModal()
}

enum AudioUnitCatalog {
    static func effects() -> [UnitChoice] {
        let desc = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: 0, componentManufacturer: 0,
                                             componentFlags: 0, componentFlagsMask: 0)
        return AVAudioUnitComponentManager.shared().components(matching: desc)
            .filter { $0.audioComponentDescription.componentType == kAudioUnitType_Effect }
            .map { c in
                let d = c.audioComponentDescription
                return UnitChoice(ref: UnitRef(type: d.componentType, subtype: d.componentSubType, manufacturer: d.componentManufacturer,
                                               name: "\(c.manufacturerName): \(c.name)"),
                                  name: c.name, manufacturer: c.manufacturerName)
            }
            .sorted { $0.ref.name.localizedCaseInsensitiveCompare($1.ref.name) == .orderedAscending }
    }
}

/// Add Effect › Audio Unit: installed plug-ins, searchable by name or manufacturer (D-13).
struct PluginPicker: View {
    let back: () -> Void
    let pick: (UnitRef) -> Void
    @State private var all: [UnitChoice] = []
    @State private var search = ""
    @State private var showHelp = false

    var body: some View {
        HStack {
            IconButton(symbol: "chevron.left", help: "Back to the effects") { back() }
            Text("Add an Audio Unit").font(.headline)
            Spacer()
        }
        TextField("Search by name or manufacturer", text: $search).textFieldStyle(.roundedBorder)
            .onAppear { if all.isEmpty { all = AudioUnitCatalog.effects() } }
        let list = all.matching(search)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if list.isEmpty { Text(all.isEmpty ? "No Audio Unit effects installed." : "No matching audio effects.").foregroundStyle(.secondary).padding(.vertical, 6) }
                ForEach(list, id: \.ref.name) { c in
                    Button { pick(c.ref) } label: {
                        HStack {
                            Text(c.name)
                            Spacer()
                            Text(c.manufacturer).foregroundStyle(.secondary)
                        }.contentShape(Rectangle()).padding(.vertical, 3)
                    }.buttonStyle(.plain)
                }
            }
        }.frame(height: 220)
        Button("How do I add third-party plug-ins?") { showHelp.toggle() }.buttonStyle(.link).font(.caption)
        if showHelp {
            Text("Install the plug-in's Audio Unit (AU) version with its maker's installer; it goes to /Library/Audio/Plug-Ins/Components. Plug-ins that come inside an app appear after that app has been opened once. Then open this list again. Each plug-in keeps its own licence.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SlotEditor: View {
    @EnvironmentObject var state: AppState
    let target: SoundModel.EffectTarget
    let index: Int
    @Binding var message: String?
    let browse: () -> Void
    var body: some View {
        let chain = state.sound.effects(target)
        if index < chain.slots.count {
            let slot = chain.slots[index]
            switch slot.effect {
            case .equalizer(let bands, let pre):
                EQEditor(bands: bands, preamp: pre, editable: true) { b, p in update(.equalizer(bands: b, preampDb: p)) }
            case .correction(_, let bands, let pre, let src):
                VStack(alignment: .leading, spacing: 6) {
                    EQEditor(bands: bands, preamp: pre, editable: false) { _, _ in }
                    if let src { CorrectionCredit(source: src) }
                    HStack {
                        Text("\(bands.count) filters, preamp \(String(format: "%.1f", pre)) dB").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if case .output(let uid) = target {
                            Button("Change…") { browse() }.controlSize(.small)
                            Button("From File…") {
                                if let r = importProfile() { state.sound.applyCorrection(.correction(name: r.0, bands: r.1.bands, preampDb: r.1.preampDb), to: uid) }
                            }.controlSize(.small)
                        }
                    }
                }
            case .balance(let b):
                HStack {
                    Text("L").font(.caption)
                    Slider(value: Binding(get: { b }, set: { update(.balance(abs($0) < 0.04 ? 0 : $0)) }), in: -1...1)
                    Text("R").font(.caption)
                }
            case .unit(let ref):
                UnitSlotControls(target: target, slot: slot, ref: ref, message: $message)
            }
        }
    }

    func update(_ e: Effect) {
        var c = state.sound.effects(target)
        guard index < c.slots.count else { return }
        c.slots[index].effect = e
        state.sound.setEffects(target, c)
    }
}

/// A plug-in's preset menu, instance number and window button (D-13).
struct UnitSlotControls: View {
    @EnvironmentObject var state: AppState
    let target: SoundModel.EffectTarget
    let slot: EffectSlot
    let ref: UnitRef
    @Binding var message: String?

    var body: some View {
        let running = state.sound.mode == .engine && (state.sound.units?.isLoaded(slot: slot.id) ?? false)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                UnitPresetMenu(target: target, slot: slot.id, current: ref.preset, message: $message).disabled(!running)
                Spacer()
                Button("Open Plug-in Window") { AudioUnitWindows.open(slot: slot.id, ref: ref, state: state, target: target) }
                    .controlSize(.small)
                    .disabled(!running)
            }
            Text(running ? (ref.state == nil ? "Default settings" : "Saved settings")
                         : "The plug-in runs while the sound engine is on.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// "Plugin Presets": the plug-in's factory presets, then the user's own.
struct UnitPresetMenu: View {
    @EnvironmentObject var state: AppState
    let target: SoundModel.EffectTarget
    let slot: UUID
    let current: String?
    @Binding var message: String?

    var body: some View {
        Menu(current.map { "Preset: \($0)" } ?? "Plug-in Presets") {
            let presets = state.sound.unitPresets(slot: slot)
            if presets.isEmpty { Text("This plug-in has no presets") }
            let factory = presets.filter(\.isFactory), user = presets.filter { !$0.isFactory }
            ForEach(factory) { p in Button(p.name) { message = state.sound.chooseUnitPreset(target, slot: slot, p) } }
            if !factory.isEmpty && !user.isEmpty { Divider() }
            ForEach(user) { p in Button(p.name) { message = state.sound.chooseUnitPreset(target, slot: slot, p) } }
        }
        .controlSize(.small).fixedSize()
    }
}

/// Credits a catalogue correction: its creator first, then the catalogue and its licence (D-03).
struct CorrectionCredit: View {
    let source: CorrectionSource
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text("Preset by \(source.creator)").font(.system(size: 12, weight: .semibold))
                if let url = URL(string: source.link), !source.link.isEmpty {
                    Link(destination: url) { Image(systemName: "arrow.up.right.square") }.help("The creator's page for this preset")
                }
            }
            if !source.details.isEmpty { Text(source.details).font(.caption).foregroundStyle(.secondary) }
            HStack(spacing: 4) {
                Text("From").font(.caption2).foregroundStyle(.tertiary)
                if let url = URL(string: source.catalogueURL) { Link(source.catalogue, destination: url).font(.caption2) }
                Text("· \(source.license)").font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }
}

/// The 6-band equaliser: a response curve and a row of controls per band.
struct EQEditor: View {
    let bands: [EQBand]
    let preamp: Double
    let editable: Bool
    let change: ([EQBand], Double) -> Void
    @State private var selected = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Canvas { ctx, size in
                let minDb = -15.0, maxDb = 15.0
                func y(_ db: Double) -> CGFloat { CGFloat((maxDb - min(max(db, minDb), maxDb)) / (maxDb - minDb)) * size.height }
                func x(_ f: Double) -> CGFloat { CGFloat(log10(f / 20) / log10(1000)) * size.width }
                var grid = Path()
                for f in [100.0, 1000, 10000] { grid.move(to: CGPoint(x: x(f), y: 0)); grid.addLine(to: CGPoint(x: x(f), y: size.height)) }
                grid.move(to: CGPoint(x: 0, y: y(0))); grid.addLine(to: CGPoint(x: size.width, y: y(0)))
                ctx.stroke(grid, with: .color(.secondary.opacity(0.3)), lineWidth: 0.5)
                var p = Path()
                for i in 0...120 {
                    let f = 20 * pow(1000, Double(i) / 120)
                    let pt = CGPoint(x: x(f), y: y(bands.response(at: f, preampDb: preamp)))
                    i == 0 ? p.move(to: pt) : p.addLine(to: pt)
                }
                ctx.stroke(p, with: .color(.accentColor), lineWidth: 1.5)
                if editable {
                    for (i, b) in bands.enumerated() {
                        let pt = CGPoint(x: x(b.frequency), y: y(b.gainDb))
                        ctx.fill(Path(ellipseIn: CGRect(x: pt.x - 4, y: pt.y - 4, width: 8, height: 8)),
                                 with: .color(i == selected ? .accentColor : .secondary))
                    }
                }
            }
            .frame(height: 90)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
            .accessibilityLabel("Equaliser curve")
            if editable, bands.indices.contains(selected) {
                Picker("Band", selection: $selected) {
                    ForEach(bands.indices, id: \.self) { i in Text(label(bands[i].frequency)).tag(i) }
                }.pickerStyle(.segmented).labelsHidden()
                let b = bands[selected]
                row("Gain", String(format: "%+.1f dB", b.gainDb), value: b.gainDb, range: -12...12) { v in set { $0.gainDb = (v * 2).rounded() / 2 } }
                row("Freq", label(b.frequency), value: log10(b.frequency), range: log10(20)...log10(20000)) { v in set { $0.frequency = pow(10, v).rounded() } }
                row("Q", String(format: "%.2f", b.q), value: b.q, range: 0.2...8) { v in set { $0.q = (v * 100).rounded() / 100 } }
                HStack {
                    Picker("Type", selection: Binding(get: { b.type }, set: { t in set { $0.type = t } })) {
                        Text("Peak").tag(FilterType.peak); Text("Low Shelf").tag(FilterType.lowShelf); Text("High Shelf").tag(FilterType.highShelf)
                        Text("Low Pass").tag(FilterType.lowPass); Text("High Pass").tag(FilterType.highPass)
                    }.controlSize(.small).frame(width: 150)
                    Spacer()
                    Button("Flat") { change(bands.map { var x = $0; x.gainDb = 0; return x }, 0) }.controlSize(.small)
                }
                row("Preamp", String(format: "%+.1f dB", preamp), value: preamp, range: -12...12) { v in change(bands, (v * 2).rounded() / 2) }
            }
        }
        .font(.system(size: 11))
    }

    func label(_ f: Double) -> String { f >= 1000 ? String(format: "%gk", (f / 100).rounded() / 10) : "\(Int(f))" }

    func set(_ edit: (inout EQBand) -> Void) {
        var b = bands
        edit(&b[selected])
        change(b, preamp)
    }

    func row(_ name: String, _ text: String, value: Double, range: ClosedRange<Double>, _ set: @escaping (Double) -> Void) -> some View {
        HStack {
            Text(name).frame(width: 46, alignment: .leading)
            Slider(value: Binding(get: { value }, set: set), in: range)
            Text(text).monospacedDigit().frame(width: 62, alignment: .trailing)
        }
    }
}
