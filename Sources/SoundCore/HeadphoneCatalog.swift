import Foundation

/// The bundled headphone correction catalogue (D-03): an adapted copy of OPRA (CC BY-SA 4.0), written by
/// `scripts/make-opra-catalog.py` to `Resources/OPRA/catalog.json`. The app passes the file's URL; tests pass a fixture.
///
/// File format: {"source": {name, url, commit, license, …}, "vendors": {id: name}, "products": [[id, name, vendor id,
/// subtype]], "presets": [[product index, creator, details, link, preamp dB, [[type, Hz, dB, Q], …]]]}, with filter
/// types p (peak), ls (low shelf), hs (high shelf) and lp (low pass).
public struct HeadphoneCatalog: Sendable {
    public struct Source: Equatable, Sendable {
        public var name: String
        public var url: String
        public var commit: String
        public var license: String
    }

    public struct Product: Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String
        public var vendor: String
        /// "over_the_ear", "in_ear", … as the catalogue names it (may be empty).
        public var kind: String
        /// Indexes into `presets`, in catalogue order.
        public var presets: [Int]
        public var fullName: String { vendor.isEmpty ? name : "\(vendor) \(name)" }
    }

    public struct Preset: Equatable, Identifiable, Sendable {
        /// Position in the catalogue (also accepted by `gsd correction apply`).
        public var index: Int
        /// "<product id>/<n>", n counting from 1 within the product.
        public var id: String
        public var product: Int
        public var creator: String
        public var details: String
        public var link: String
        public var preampDb: Double
        public var bands: [EQBand]
    }

    /// One headphone and its presets, as the browser lists them.
    public struct Group: Equatable, Identifiable, Sendable {
        public var product: Product
        public var presets: [Preset]
        public var id: String { product.id }
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case unreadable(String)
        public var description: String {
            switch self {
            case .unreadable: return "The bundled headphone catalogue couldn't be read. Import a correction file instead."
            }
        }
    }

    public var source: Source
    public var products: [Product]
    public var presets: [Preset]
    /// Folded (lower case, no accents) search text, made once: each product's brand and model, each preset's creator
    /// and target.
    private let productText: [String]
    private let presetText: [String]

    public init(source: Source, products: [Product], presets: [Preset]) {
        self.source = source; self.products = products; self.presets = presets
        productText = products.map { Self.fold($0.fullName) }
        presetText = presets.map { Self.fold($0.creator + " " + $0.details) }
    }

    public static func load(from url: URL) throws -> HeadphoneCatalog {
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw Failure.unreadable("missing file") }
        return try parse(data)
    }

    public static func parse(_ data: Data) throws -> HeadphoneCatalog {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rawProducts = root["products"] as? [[Any]], let rawPresets = root["presets"] as? [[Any]] else {
            throw Failure.unreadable("not a catalogue")
        }
        let src = root["source"] as? [String: Any] ?? [:]
        let source = Source(name: src["name"] as? String ?? "OPRA", url: src["url"] as? String ?? "https://github.com/opra-project/OPRA",
                            commit: src["commit"] as? String ?? "", license: src["license"] as? String ?? "CC BY-SA 4.0")
        let vendors = root["vendors"] as? [String: String] ?? [:]
        var products = rawProducts.map { p -> Product in
            let vendorID = p.count > 2 ? p[2] as? String ?? "" : ""
            return Product(id: p.first as? String ?? "", name: p.count > 1 ? p[1] as? String ?? "" : "",
                           vendor: vendors[vendorID] ?? vendorID, kind: p.count > 3 ? p[3] as? String ?? "" : "", presets: [])
        }
        let kinds: [String: FilterType] = ["p": .peak, "ls": .lowShelf, "hs": .highShelf, "lp": .lowPass, "hp": .highPass]
        var presets: [Preset] = []
        presets.reserveCapacity(rawPresets.count)
        for p in rawPresets {
            guard p.count >= 6, let pi = (p[0] as? NSNumber)?.intValue, products.indices.contains(pi),
                  let rawBands = p[5] as? [[Any]] else { continue }
            let bands = rawBands.compactMap { b -> EQBand? in
                guard b.count >= 4, let t = (b[0] as? String).flatMap({ kinds[$0] }), let f = (b[1] as? NSNumber)?.doubleValue,
                      let g = (b[2] as? NSNumber)?.doubleValue, let q = (b[3] as? NSNumber)?.doubleValue else { return nil }
                return EQBand(t, f, gainDb: g, q: q)
            }
            guard !bands.isEmpty, bands.count == rawBands.count else { continue }
            let index = presets.count
            products[pi].presets.append(index)
            presets.append(Preset(index: index, id: "\(products[pi].id)/\(products[pi].presets.count)", product: pi,
                                  creator: p[1] as? String ?? "", details: p[2] as? String ?? "", link: p[3] as? String ?? "",
                                  preampDb: (p[4] as? NSNumber)?.doubleValue ?? 0, bands: bands))
        }
        guard !presets.isEmpty else { throw Failure.unreadable("no presets") }
        return HeadphoneCatalog(source: source, products: products, presets: presets)
    }

    public var vendorCount: Int { Set(products.map(\.vendor)).count }

    /// Headphones whose brand or model, or presets whose creator or target, contain every word of the search (any
    /// case, accents ignored). Each word may match a different field ("sennheiser oratory"). Products whose own name
    /// matches come first; within a product, only the presets that match are listed (all of them when the product
    /// matched by name).
    public func search(_ text: String, limit: Int = 200) -> [Group] {
        let words = Self.fold(text).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        var byName: [Group] = [], byPreset: [Group] = []
        for (pi, product) in products.enumerated() {
            let name = productText[pi]
            if words.allSatisfy({ name.contains($0) }) {
                byName.append(Group(product: product, presets: product.presets.map { presets[$0] }))
                continue
            }
            let hits = product.presets.filter { i in words.allSatisfy { name.contains($0) || presetText[i].contains($0) } }
            if !hits.isEmpty { byPreset.append(Group(product: product, presets: hits.map { presets[$0] })) }
        }
        let order: (Group, Group) -> Bool = { $0.product.fullName.localizedCaseInsensitiveCompare($1.product.fullName) == .orderedAscending }
        return Array((byName.sorted(by: order) + byPreset.sorted(by: order)).prefix(limit))
    }

    /// A preset by its id ("<product id>/<n>") or catalogue index.
    public func preset(_ key: String) -> Preset? {
        if let i = Int(key) { return presets.indices.contains(i) ? presets[i] : nil }
        return presets.first { $0.id == key }
    }

    public func product(of preset: Preset) -> Product { products[preset.product] }

    /// The output effect for a preset, carrying its source so the app can credit the creator and the catalogue.
    public func effect(for preset: Preset) -> Effect {
        let product = product(of: preset)
        return .correction(name: product.fullName, bands: preset.bands, preampDb: preset.preampDb,
                           source: CorrectionSource(catalogue: source.name, catalogueURL: source.url, license: source.license,
                                                    presetID: preset.id, vendor: product.vendor, product: product.name,
                                                    creator: preset.creator, details: preset.details, link: preset.link))
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }
}
