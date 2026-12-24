import SwiftUI
import AppKit
import AppModel
import SoundCore

/// The bundled headphone correction catalogue (D-03): search by brand, model or creator, presets grouped per
/// headphone, each credited to its creator; "Apply" makes one the output's correction. OPRA is credited as it asks:
/// its logo, a one-line description, a link and the CC BY-SA 4.0 licence.
struct CorrectionBrowser: View {
    @EnvironmentObject var state: AppState
    let uid: String
    let back: () -> Void
    @State private var search = ""
    @State private var loading = true
    @State private var expanded: Set<String> = []

    static let catalogueLine = "OPRA: an open, community-maintained catalogue of headphone corrections"
    static let logo: NSImage? = Bundle.main.url(forResource: "opra-logo", withExtension: "png", subdirectory: "OPRA").flatMap(NSImage.init(contentsOf:))

    var currentID: String? {
        guard case .correction(_, _, _, let src)? = state.sound.correctionSlot(uid)?.effect else { return nil }
        return src?.presetID
    }

    var body: some View {
        HStack {
            IconButton(symbol: "chevron.left", help: "Back to the effects") { back() }
            Text("Headphone Correction: \(state.sound.name(uid))").font(.headline).lineLimit(1)
            Spacer()
        }
        if let current = state.sound.correctionSlot(uid) {
            HStack {
                Text("Current: \(current.effect.title)").font(.caption).lineLimit(1)
                Spacer()
                Button("Remove Headphone Correction") { state.sound.removeCorrection(uid) }.controlSize(.small)
            }
        }
        TextField("Search brand, model or preset creator", text: $search).textFieldStyle(.roundedBorder)
        Group {
            if let error = state.corrections.error {
                VStack(alignment: .leading, spacing: 6) {
                    Text(error).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    Button("Import Local Parameter File…") {
                        if let r = importProfile() { state.sound.applyCorrection(.correction(name: r.0, bands: r.1.bands, preampDb: r.1.preampDb), to: uid); back() }
                    }.controlSize(.small)
                }
            } else if let cat = state.corrections.catalog {
                results(cat)
            } else {
                ProgressView("Reading the catalogue…").controlSize(.small).frame(maxWidth: .infinity, minHeight: 80)
            }
        }
        .frame(height: 260, alignment: .top)
        attribution
        Text("When several headphones share one adapter, pick the preset for the ones you wear.")
            .font(.caption2).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            .task { await state.corrections.loadInBackground() }
    }

    @ViewBuilder func results(_ cat: HeadphoneCatalog) -> some View {
        let groups = cat.search(search, limit: 60)
        if search.trimmingCharacters(in: .whitespaces).isEmpty {
            Text("\(cat.presets.count.formatted()) presets for \(cat.products.count.formatted()) headphones from \(cat.vendorCount.formatted()) brands. Type a brand, a model or a preset creator such as oratory1990.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if groups.isEmpty {
            Text("No headphones match “\(search)”.").font(.callout).foregroundStyle(.secondary)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(groups) { g in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(g.product.fullName).font(.system(size: 12, weight: .bold))
                            let shown = expanded.contains(g.id) ? g.presets : Array(g.presets.prefix(4))
                            ForEach(shown) { p in presetRow(p, cat) }
                            if g.presets.count > 4, !expanded.contains(g.id) {
                                Button("Show all \(g.presets.count) presets") { expanded.insert(g.id) }.buttonStyle(.link).font(.caption)
                            }
                        }
                    }
                }
            }
        }
    }

    func presetRow(_ p: HeadphoneCatalog.Preset, _ cat: HeadphoneCatalog) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 1) {
                // The creator comes first and stands out more than the catalogue's own credit.
                Text(p.creator.isEmpty ? "Unknown creator" : p.creator).font(.system(size: 12, weight: .semibold))
                Text([p.details, "\(p.bands.count) filters", String(format: "preamp %.1f dB", p.preampDb)].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if currentID == p.id {
                Label("Current Correction", systemImage: "checkmark").font(.caption).foregroundStyle(.green)
            } else {
                Button("Apply") { state.sound.applyCorrection(cat.effect(for: p), to: uid) }.controlSize(.small)
            }
        }
        .padding(.leading, 8)
    }

    var attribution: some View {
        HStack(alignment: .top, spacing: 8) {
            if let logo = Self.logo { Image(nsImage: logo).resizable().aspectRatio(contentMode: .fit).frame(width: 34, height: 34) }
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.catalogueLine).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Link("github.com/opra-project/OPRA", destination: URL(string: "https://github.com/opra-project/OPRA")!).font(.caption2)
                    Link("Licence: CC BY-SA 4.0", destination: URL(string: "https://creativecommons.org/licenses/by-sa/4.0/")!).font(.caption2)
                }
                Text("The catalogue is CC BY-SA 4.0; presets are credited to their creators.").font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }
}
