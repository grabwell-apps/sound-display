import Foundation

/// One of a plug-in's own presets (D-13): a factory preset (number ≥ 0) or a user preset saved as an `.aupreset` file.
public struct UnitPreset: Equatable, Hashable, Identifiable, Sendable {
    public var number: Int32
    public var name: String
    /// The `.aupreset` file of a user preset; nil for factory presets.
    public var file: String?
    public init(number: Int32, name: String, file: String? = nil) { self.number = number; self.name = name; self.file = file }
    public var id: String { file ?? "factory-\(number)" }
    public var isFactory: Bool { file == nil }
}

/// One adjustable setting of a plug-in, for the parameter view (D-13).
public struct UnitParameter: Equatable, Identifiable, Sendable {
    public var id: UInt32
    public var name: String
    public var min: Float
    public var max: Float
    public var value: Float
    /// The unit shown after the value ("dB", "Hz", "%", "ms"…), may be empty.
    public var unit: String
    public init(id: UInt32, name: String, min: Float, max: Float, value: Float, unit: String = "") {
        self.id = id; self.name = name; self.min = min; self.max = max; self.value = value; self.unit = unit
    }
}

public extension Array where Element == UnitParameter {
    /// Parameters whose name contains every word of the search (any case); all of them for an empty search.
    func matching(_ search: String) -> [UnitParameter] {
        let words = search.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return self }
        return filter { p in let n = p.name.lowercased(); return words.allSatisfy { n.contains($0) } }
    }
}

/// An installed Audio Unit effect, as listed in Add Effect.
public struct UnitChoice: Equatable, Sendable {
    public var ref: UnitRef
    public var name: String
    public var manufacturer: String
    public init(ref: UnitRef, name: String, manufacturer: String) { self.ref = ref; self.name = name; self.manufacturer = manufacturer }
}

public extension Array where Element == UnitChoice {
    /// Plug-ins whose name or manufacturer contains every word of the search (D-13), names first.
    func matching(_ search: String) -> [UnitChoice] {
        let words = search.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return self }
        let hits = filter { c in
            let text = (c.name + " " + c.manufacturer).lowercased()
            return words.allSatisfy { text.contains($0) }
        }
        let byName = hits.filter { c in words.allSatisfy { c.name.lowercased().contains($0) } }
        return byName + hits.filter { h in !byName.contains(h) }
    }
}

/// The live Audio Unit instances of the running engine, one per plug-in slot. `TapEngine` hosts real plug-ins;
/// `FakeAudioUnitHost` stands in for them in tests (real plug-ins are never loaded there).
public protocol AudioUnitHost: AnyObject {
    /// True when the slot's plug-in is loaded (the engine runs and the plug-in could be created).
    func isLoaded(slot: UUID) -> Bool
    /// Factory presets, then user presets.
    func presets(slot: UUID) -> [UnitPreset]
    /// The preset the plug-in says it uses now.
    func currentPreset(slot: UUID) -> UnitPreset?
    /// Asks the plug-in to use a preset; false when it refused outright.
    func setPreset(_ preset: UnitPreset, slot: UUID) -> Bool
    func parameters(slot: UUID) -> [UnitParameter]
    func setParameter(_ id: UInt32, _ value: Float, slot: UUID)
    /// The plug-in's full state ("class info"), as a property list.
    func state(slot: UUID) -> Data?
    /// Restores a saved state; nil puts back the state the plug-in had when it was created (its defaults).
    @discardableResult func setState(_ state: Data?, slot: UUID) -> Bool
}

/// Plug-ins for tests: plain values, no Audio Units.
public final class FakeAudioUnitHost: AudioUnitHost {
    public struct Unit: Equatable {
        public var presets: [UnitPreset]
        public var parameters: [UnitParameter]
        public var current: UnitPreset?
        public var defaultParameters: [UnitParameter]
        /// The plug-in reports this preset whatever is chosen (a plug-in that ignores the choice).
        public var stuckPreset: UnitPreset?
        public init(presets: [UnitPreset] = [], parameters: [UnitParameter] = [], current: UnitPreset? = nil, stuckPreset: UnitPreset? = nil) {
            self.presets = presets; self.parameters = parameters; self.current = current; self.defaultParameters = parameters
            self.stuckPreset = stuckPreset
        }
    }
    public var units: [UUID: Unit] = [:]
    public private(set) var log: [String] = []
    public init() {}

    public func isLoaded(slot: UUID) -> Bool { units[slot] != nil }
    public func presets(slot: UUID) -> [UnitPreset] { units[slot]?.presets ?? [] }
    public func currentPreset(slot: UUID) -> UnitPreset? { units[slot].flatMap { $0.stuckPreset ?? $0.current } }
    public func setPreset(_ preset: UnitPreset, slot: UUID) -> Bool {
        guard var u = units[slot], u.presets.contains(preset) else { return false }
        log.append("preset \(preset.name)")
        if u.stuckPreset == nil {
            u.current = preset
            // A preset moves the first parameter to its number, so tests can see it applied.
            if !u.parameters.isEmpty { u.parameters[0].value = Float(preset.number) }
        }
        units[slot] = u
        return true
    }
    public func parameters(slot: UUID) -> [UnitParameter] { units[slot]?.parameters ?? [] }
    public func setParameter(_ id: UInt32, _ value: Float, slot: UUID) {
        guard var u = units[slot], let i = u.parameters.firstIndex(where: { $0.id == id }) else { return }
        u.parameters[i].value = Swift.max(u.parameters[i].min, Swift.min(u.parameters[i].max, value))
        u.current = nil
        units[slot] = u
    }
    public func state(slot: UUID) -> Data? {
        guard let u = units[slot] else { return nil }
        let dict = Dictionary(uniqueKeysWithValues: u.parameters.map { (String($0.id), Double($0.value)) })
        return try? JSONSerialization.data(withJSONObject: ["p": dict, "preset": u.current?.name ?? ""], options: .sortedKeys)
    }
    public func setState(_ state: Data?, slot: UUID) -> Bool {
        guard var u = units[slot] else { return false }
        log.append(state == nil ? "defaults" : "state")
        if let state {
            guard let o = try? JSONSerialization.jsonObject(with: state) as? [String: Any], let p = o["p"] as? [String: Double] else { return false }
            for i in u.parameters.indices { if let v = p[String(u.parameters[i].id)] { u.parameters[i].value = Float(v) } }
            let name = o["preset"] as? String ?? ""
            u.current = u.presets.first { $0.name == name }
        } else {
            u.parameters = u.defaultParameters
            u.current = nil
        }
        units[slot] = u
        return true
    }
}
