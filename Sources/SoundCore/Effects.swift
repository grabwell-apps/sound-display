import Foundation

public enum FilterType: String, Codable, CaseIterable, Sendable {
    case peak, lowShelf, highShelf, lowPass, highPass
}

public struct EQBand: Codable, Equatable, Sendable {
    public var type: FilterType
    public var frequency: Double
    public var gainDb: Double
    public var q: Double
    public var enabled: Bool
    public init(_ type: FilterType = .peak, _ frequency: Double, gainDb: Double = 0, q: Double = 1, enabled: Bool = true) {
        self.type = type; self.frequency = frequency; self.gainDb = gainDb; self.q = q; self.enabled = enabled
    }
}

/// An Audio Unit plug-in chosen by the user, with its saved settings.
public struct UnitRef: Codable, Equatable, Sendable {
    public var type: UInt32
    public var subtype: UInt32
    public var manufacturer: UInt32
    public var name: String
    /// The unit's own saved state (its "class info"), as a property list.
    public var state: Data?
    /// The name of the plug-in preset last chosen (D-13), for display; the state above holds the settings.
    public var preset: String?
    public init(type: UInt32, subtype: UInt32, manufacturer: UInt32, name: String, state: Data? = nil, preset: String? = nil) {
        self.type = type; self.subtype = subtype; self.manufacturer = manufacturer; self.name = name; self.state = state
        self.preset = preset
    }
    /// Same plug-in (whatever its settings).
    public func isSamePlugin(as o: UnitRef) -> Bool { type == o.type && subtype == o.subtype && manufacturer == o.manufacturer }
}

/// Where a headphone correction came from, so the app can credit it (D-03). Nil for imported files.
public struct CorrectionSource: Codable, Equatable, Sendable {
    /// The catalogue's name ("OPRA") and home page.
    public var catalogue: String
    public var catalogueURL: String
    public var license: String
    /// The catalogue's id for the preset ("<product id>/<n>").
    public var presetID: String
    public var vendor: String
    public var product: String
    /// Who made the preset (credited first), what it targets, and the creator's own link (may be empty).
    public var creator: String
    public var details: String
    public var link: String
    public init(catalogue: String, catalogueURL: String, license: String, presetID: String, vendor: String, product: String,
                creator: String, details: String, link: String) {
        self.catalogue = catalogue; self.catalogueURL = catalogueURL; self.license = license; self.presetID = presetID
        self.vendor = vendor; self.product = product; self.creator = creator; self.details = details; self.link = link
    }
}

public enum Effect: Codable, Equatable, Sendable {
    /// The 6-band equaliser.
    case equalizer(bands: [EQBand], preampDb: Double)
    /// A headphone correction profile: from the bundled catalogue (with its source) or imported from a text file.
    case correction(name: String, bands: [EQBand], preampDb: Double, source: CorrectionSource? = nil)
    case balance(Double)
    case unit(UnitRef)

    public var title: String {
        switch self {
        case .equalizer: return "Equalizer"
        case .correction(let name, _, _, _): return name.isEmpty ? "Headphone Correction" : name
        case .balance: return "Balance"
        case .unit(let u): return u.name
        }
    }
}

public struct EffectSlot: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var effect: Effect
    public var bypass: Bool
    /// The effect as it was when added (D-11): its parameters, and for a plug-in its state and preset. Nil for effects
    /// saved before this existed.
    public var added: Effect?
    public init(id: UUID = UUID(), _ effect: Effect, bypass: Bool = false) {
        self.id = id; self.effect = effect; self.bypass = bypass; self.added = effect
    }
    public var isUnit: Bool { if case .unit = effect { return true } else { return false } }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        effect = try c.decode(Effect.self, forKey: .effect)
        bypass = (try? c.decodeIfPresent(Bool.self, forKey: .bypass)) ?? false
        added = try? c.decodeIfPresent(Effect.self, forKey: .added)
    }
}

public struct EffectChain: Codable, Equatable, Sendable {
    public var slots: [EffectSlot]
    /// Every Audio Unit in the chain is skipped (D-12). They keep running, so they stay editable; each keeps its own
    /// on/off choice for when this is turned off again.
    public var unitsBypassed: Bool
    /// Saved effects this version can't read (O-05): never played, kept as they were and written back in their places.
    public var unreadable: [UnreadableItem] = []
    public init(_ slots: [EffectSlot] = [], unitsBypassed: Bool = false) { self.slots = slots; self.unitsBypassed = unitsBypassed }
    public var isEmpty: Bool { slots.allSatisfy(\.bypass) }
    /// Identity of each plug-in slot: adding or removing a plug-in needs an engine rebuild.
    public var unitKeys: [String] { slots.compactMap { if case .unit = $0.effect { return $0.id.uuidString } else { return nil } } }
    public var hasUnits: Bool { slots.contains(where: \.isUnit) }
    /// Whether a slot is skipped when the sound passes: its own switch, or "bypass all plug-ins" for a plug-in.
    public func isSkipped(_ slot: EffectSlot) -> Bool { slot.bypass || (unitsBypassed && slot.isUnit) }

    private enum CodingKeys: String, CodingKey { case slots, unitsBypassed }

    /// Effects are read one by one: one that can't be read is skipped and kept, the others load (O-05).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let list = try? c.decodeIfPresent(TolerantList<EffectSlot>.self, forKey: .slots) {
            slots = list.items; unreadable = list.unreadable
        } else if let raw = try? c.decodeIfPresent(RawJSON.self, forKey: .slots) {
            slots = []; unreadable = [UnreadableItem(index: -1, raw: raw)]   // not even a list: kept whole (index -1)
        } else {
            slots = []
        }
        unitsBypassed = (try? c.decodeIfPresent(Bool.self, forKey: .unitsBypassed)) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if slots.isEmpty, let whole = unreadable.first(where: { $0.index < 0 }) {
            try c.encode(whole.raw, forKey: .slots)   // written back as it was, until effects are added here
            try c.encode(unitsBypassed, forKey: .unitsBypassed)
            return
        }
        var list = c.nestedUnkeyedContainer(forKey: .slots)
        try encodeTolerant(slots, unreadable: unreadable.filter { $0.index >= 0 }, into: &list)
        try c.encode(unitsBypassed, forKey: .unitsBypassed)
    }

    public static let defaultEqualizer = Effect.equalizer(bands: [
        EQBand(.lowShelf, 60), EQBand(.peak, 230), EQBand(.peak, 910),
        EQBand(.peak, 3_600), EQBand(.peak, 8_000), EQBand(.highShelf, 14_000),
    ], preampDb: 0)
}

/// Biquad filter coefficients from the well-known "Audio EQ Cookbook" formulas (normalised so a0 = 1).
public struct Biquad: Equatable, Sendable {
    public var b0, b1, b2, a1, a2: Double

    public static let identity = Biquad(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0)

    public static func make(_ band: EQBand, sampleRate: Double) -> Biquad {
        guard band.enabled, sampleRate > 0 else { return .identity }
        let f = min(max(band.frequency, 10), sampleRate * 0.49)
        let w = 2 * Double.pi * f / sampleRate
        let cw = cos(w), sw = sin(w)
        let q = max(band.q, 0.05)
        let alpha = sw / (2 * q)
        let A = pow(10, band.gainDb / 40)
        var b0 = 1.0, b1 = 0.0, b2 = 0.0, a0 = 1.0, a1 = 0.0, a2 = 0.0
        switch band.type {
        case .peak:
            b0 = 1 + alpha * A; b1 = -2 * cw; b2 = 1 - alpha * A
            a0 = 1 + alpha / A; a1 = -2 * cw; a2 = 1 - alpha / A
        case .lowShelf:
            let s = 2 * sqrt(A) * alpha
            b0 = A * ((A + 1) - (A - 1) * cw + s); b1 = 2 * A * ((A - 1) - (A + 1) * cw); b2 = A * ((A + 1) - (A - 1) * cw - s)
            a0 = (A + 1) + (A - 1) * cw + s; a1 = -2 * ((A - 1) + (A + 1) * cw); a2 = (A + 1) + (A - 1) * cw - s
        case .highShelf:
            let s = 2 * sqrt(A) * alpha
            b0 = A * ((A + 1) + (A - 1) * cw + s); b1 = -2 * A * ((A - 1) + (A + 1) * cw); b2 = A * ((A + 1) + (A - 1) * cw - s)
            a0 = (A + 1) - (A - 1) * cw + s; a1 = 2 * ((A - 1) - (A + 1) * cw); a2 = (A + 1) - (A - 1) * cw - s
        case .lowPass:
            b0 = (1 - cw) / 2; b1 = 1 - cw; b2 = (1 - cw) / 2
            a0 = 1 + alpha; a1 = -2 * cw; a2 = 1 - alpha
        case .highPass:
            b0 = (1 + cw) / 2; b1 = -(1 + cw); b2 = (1 + cw) / 2
            a0 = 1 + alpha; a1 = -2 * cw; a2 = 1 - alpha
        }
        return Biquad(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
    }

    /// Gain in dB at a frequency (for drawing the curve).
    public func response(at f: Double, sampleRate: Double) -> Double {
        let w = 2 * Double.pi * f / sampleRate
        let c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w)
        let nr = b0 + b1 * c1 + b2 * c2, ni = -(b1 * s1 + b2 * s2)
        let dr = 1 + a1 * c1 + a2 * c2, di = -(a1 * s1 + a2 * s2)
        let mag = sqrt((nr * nr + ni * ni) / max(dr * dr + di * di, 1e-30))
        return 20 * log10(max(mag, 1e-12))
    }
}

public extension Array where Element == EQBand {
    /// Combined curve in dB at a frequency.
    func response(at f: Double, sampleRate: Double = 48_000, preampDb: Double = 0) -> Double {
        reduce(preampDb) { $0 + Biquad.make($1, sampleRate: sampleRate).response(at: f, sampleRate: sampleRate) }
    }
}

/// Reads correction profiles in the plain-text format used by Equalizer APO and AutoEq:
///   Preamp: -6.2 dB
///   Filter 1: ON PK Fc 105 Hz Gain -3.1 dB Q 0.70
///   Filter 2: ON LSC Fc 105 Hz Gain 2.0 dB Q 0.71
/// PK/PEQ = peak, LS/LSC = low shelf, HS/HSC = high shelf, LP/LPQ = low pass, HP/HPQ = high pass. Up to 32 filters.
public enum CorrectionProfileParser {
    public struct Result: Equatable { public var preampDb: Double; public var bands: [EQBand] }

    public enum Failure: Error, Equatable { case noFilters, tooManyFilters(Int) }

    public static func parse(_ text: String) throws -> Result {
        var preamp = 0.0
        var bands: [EQBand] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") || line.isEmpty { continue }
            let words = line.replacingOccurrences(of: ":", with: " ").split(separator: " ").map(String.init)
            if words.first?.lowercased() == "preamp", let v = words.dropFirst().compactMap(Double.init).first { preamp = v; continue }
            guard words.first?.lowercased() == "filter" else { continue }
            let up = words.map { $0.uppercased() }
            if up.contains("OFF") { continue }
            func value(after key: String) -> Double? {
                guard let i = up.firstIndex(of: key), i + 1 < words.count else { return nil }
                return Double(words[i + 1])
            }
            let kinds: [String: FilterType] = ["PK": .peak, "PEQ": .peak, "LS": .lowShelf, "LSC": .lowShelf, "HS": .highShelf,
                                               "HSC": .highShelf, "LP": .lowPass, "LPQ": .lowPass, "HP": .highPass, "HPQ": .highPass]
            guard let type = up.lazy.compactMap({ kinds[$0] }).first, let fc = value(after: "FC") else { continue }
            let defaultQ = (type == .lowShelf || type == .highShelf) ? 0.71 : 0.707
            bands.append(EQBand(type, fc, gainDb: value(after: "GAIN") ?? 0, q: value(after: "Q") ?? defaultQ))
        }
        if bands.isEmpty { throw Failure.noFilters }
        if bands.count > 32 { throw Failure.tooManyFilters(bands.count) }
        return Result(preampDb: preamp, bands: bands)
    }
}
