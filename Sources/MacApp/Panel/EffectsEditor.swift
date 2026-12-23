import SwiftUI
import AppKit
import AVFoundation
import UniformTypeIdentifiers
import AppModel
import SoundCore

/// Edits the effect chain of one speaker or one app: equaliser, headphone correction, balance, Audio Units.
/// Effects run in order, top to bottom; each can be switched off, moved or removed.
struct EffectsEditor: View {
    @EnvironmentObject var state: AppState
    let target: SoundModel.EffectTarget
    @State private var selected: UUID?
    @State private var error: String?

    var chain: EffectChain { state.sound.effects(target) }
    func save(_ c: EffectChain) { state.sound.setEffects(target, c) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Effects: \(state.sound.targetName(target))").font(.headline)
                Spacer()
                AddEffectMenu(target: target) { slot in var c = chain; c.slots.append(slot); save(c); selected = slot.id }
            }
            if chain.slots.isEmpty {
                Text("No effects yet. Add an equaliser, a headphone correction profile, balance or an Audio Unit plug-in.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(chain.slots.enumerated()), id: \.element.id) { i, slot in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Toggle("", isOn: Binding(get: { !slot.bypass }, set: { on in var c = chain; c.slots[i].bypass = !on; save(c) }))
                            .toggleStyle(.switch).controlSize(.mini).labelsHidden().help(slot.bypass ? "Turn on" : "Turn off")
                        Button { selected = selected == slot.id ? nil : slot.id } label: {
                            Text(slot.effect.title).font(.system(size: 12, weight: .medium)).frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain)
                        IconButton(symbol: "arrow.up", help: "Move up") { guard i > 0 else { return }; var c = chain; c.slots.swapAt(i, i - 1); save(c) }
                        IconButton(symbol: "arrow.down", help: "Move down") { guard i + 1 < chain.slots.count else { return }; var c = chain; c.slots.swapAt(i, i + 1); save(c) }
                        IconButton(symbol: "trash", help: "Remove") { var c = chain; c.slots.remove(at: i); save(c) }
                    }
                    if selected == slot.id { SlotEditor(target: target, index: i) }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            }
            if case .output = target {
                Text("Signal path: app → app effects → app volume → speaker effects → delay → speaker.").font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .frame(width: 380)
    }
}

struct AddEffectMenu: View {
    @EnvironmentObject var state: AppState
    let target: SoundModel.EffectTarget
    let add: (EffectSlot) -> Void
    var body: some View {
        Menu("Add") {
            Button("Equalizer") { add(EffectSlot(EffectChain.defaultEqualizer)) }
            Button("Headphone Correction from File…") {
                if let r = importProfile() { add(EffectSlot(.correction(name: r.0, bands: r.1.bands, preampDb: r.1.preampDb))) }
            }
            Button("Balance") { add(EffectSlot(.balance(0))) }
            Menu("Audio Unit") {
                let units = AudioUnitCatalog.effects()
                if units.isEmpty { Text("No Audio Unit effects installed") }
                ForEach(units, id: \.name) { u in Button(u.name) { add(EffectSlot(.unit(u))) } }
            }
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
    static func effects() -> [UnitRef] {
        let desc = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: 0, componentManufacturer: 0,
                                             componentFlags: 0, componentFlagsMask: 0)
        return AVAudioUnitComponentManager.shared().components(matching: desc)
            .filter { $0.audioComponentDescription.componentType == kAudioUnitType_Effect }
            .map { c in
                let d = c.audioComponentDescription
                return UnitRef(type: d.componentType, subtype: d.componentSubType, manufacturer: d.componentManufacturer,
                               name: "\(c.manufacturerName): \(c.name)")
            }
            .sorted { $0.name < $1.name }
    }
}

struct SlotEditor: View {
    @EnvironmentObject var state: AppState
    let target: SoundModel.EffectTarget
    let index: Int
    var body: some View {
        let chain = state.sound.effects(target)
        if index < chain.slots.count {
            let slot = chain.slots[index]
            switch slot.effect {
            case .equalizer(let bands, let pre):
                EQEditor(bands: bands, preamp: pre, editable: true) { b, p in update(.equalizer(bands: b, preampDb: p)) }
            case .correction(let name, let bands, let pre):
                VStack(alignment: .leading, spacing: 6) {
                    EQEditor(bands: bands, preamp: pre, editable: false) { _, _ in }
                    HStack {
                        Text("\(bands.count) filters, preamp \(String(format: "%.1f", pre)) dB").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Replace…") { if let r = importProfile() { update(.correction(name: r.0, bands: r.1.bands, preampDb: r.1.preampDb)) } }
                            .controlSize(.small)
                    }
                    let _ = name
                }
            case .balance(let b):
                HStack {
                    Text("L").font(.caption)
                    Slider(value: Binding(get: { b }, set: { update(.balance(abs($0) < 0.04 ? 0 : $0)) }), in: -1...1)
                    Text("R").font(.caption)
                }
            case .unit(let ref):
                HStack {
                    Text(ref.state == nil ? "Default settings" : "Saved settings").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Plug-in Window") { AudioUnitWindows.open(slot: slot.id, ref: ref, state: state, target: target) }
                        .controlSize(.small)
                        .disabled(state.sound.mode != .engine)
                        .help(state.sound.mode != .engine ? "The plug-in runs while the sound engine is on" : "Show the plug-in's own controls")
                }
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
