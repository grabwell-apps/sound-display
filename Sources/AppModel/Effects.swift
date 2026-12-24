import Foundation
import Combine
import SoundCore

/// The bundled headphone correction catalogue (D-03), read only when first needed: when the browser opens or a
/// search runs. The app passes the file inside its bundle; tests pass a fixture.
@MainActor
public final class CorrectionLibrary: ObservableObject {
    public let url: URL?
    @Published public private(set) var catalog: HeadphoneCatalog?
    /// Why the catalogue couldn't be read (the user can still import a file).
    @Published public private(set) var error: String?
    /// How many times the file was read (tests check it's read lazily, once).
    public private(set) var reads = 0

    public init(url: URL?) { self.url = url }

    /// Reads the catalogue if it hasn't been read yet; nil (with `error` set) when it can't be.
    @discardableResult public func load() -> HeadphoneCatalog? {
        if let catalog { return catalog }
        if error != nil { return nil }
        guard let url else { error = HeadphoneCatalog.Failure.unreadable("no file").description; return nil }
        reads += 1
        do { catalog = try HeadphoneCatalog.load(from: url) } catch { self.error = "\(error)" }
        return catalog
    }

    /// Reads the catalogue off the main thread (the browser calls this when it opens).
    public func loadInBackground() async {
        guard catalog == nil, error == nil else { return }
        guard let url else { _ = load(); return }
        reads += 1
        let result = await Task.detached(priority: .userInitiated) { Result { try HeadphoneCatalog.load(from: url) } }.value
        guard catalog == nil else { return }
        switch result {
        case .success(let c): catalog = c
        case .failure(let e): error = "\(e)"
        }
    }

    public func search(_ text: String, limit: Int = 200) -> [HeadphoneCatalog.Group] { load()?.search(text, limit: limit) ?? [] }
}

public extension SoundModel {
    // MARK: Headphone correction (D-03)

    /// The output's headphone correction, if it has one.
    func correctionSlot(_ uid: String) -> EffectSlot? {
        deviceSettings(uid).effects.slots.first { if case .correction = $0.effect { return true } else { return false } }
    }

    /// Makes a correction the output's correction: replaces the one it has (switched on, with a new as-added
    /// snapshot, since it's a different profile) or adds one at the end of the chain.
    func applyCorrection(_ effect: Effect, to uid: String) {
        guard case .correction = effect else { return }
        var c = deviceSettings(uid).effects
        if let i = c.slots.firstIndex(where: { if case .correction = $0.effect { return true } else { return false } }) {
            c.slots[i].effect = effect
            c.slots[i].added = effect
            c.slots[i].bypass = false
        } else {
            c.slots.append(EffectSlot(effect))
        }
        setEffects(.output(uid), c)
    }

    func removeCorrection(_ uid: String) {
        var c = deviceSettings(uid).effects
        c.slots.removeAll { if case .correction = $0.effect { return true } else { return false } }
        setEffects(.output(uid), c)
    }

    // MARK: Prepare Audio Processing (D-10)

    /// Connected outputs with Prepare Audio Processing on (they stay in the engine).
    var preparedOutputs: [String] { outputs.filter { deviceSettings($0.uid).prepareProcessing }.map(\.uid) }

    func setPrepareProcessing(_ uid: String, _ on: Bool) { edit(uid) { $0.prepareProcessing = on } }

    /// Shown when several outputs play with effects and some of them aren't prepared: changing effects there can
    /// cause a short gap.
    var prepareHint: String? {
        let g = activeGroup
        guard g.count > 1, canProcess else { return nil }
        let effects = g.contains { !deviceSettings($0).effects.slots.isEmpty } || apps.contains { !$0.settings.effects.slots.isEmpty }
        let missing = g.filter { !deviceSettings($0).prepareProcessing }
        guard effects, !missing.isEmpty else { return nil }
        return "For effects while several outputs play, turn on Prepare Audio Processing for every output in the group "
            + "(Settings › Control). Not yet: \(missing.map(name).joined(separator: ", "))."
    }

    // MARK: Restore added settings (D-11)

    /// Puts an effect back the way it was when it was added (a plug-in's state and preset too), keeping its on/off
    /// choice. Returns a message when it can't.
    @discardableResult func restoreAddedSettings(_ t: EffectTarget, slot id: UUID) -> String? {
        var c = effects(t)
        guard let i = c.slots.firstIndex(where: { $0.id == id }) else { return "That effect isn't there any more." }
        guard let added = c.slots[i].added else {
            return "“\(c.slots[i].effect.title)” was added before effects kept their first settings, so there's nothing to restore."
        }
        c.slots[i].effect = added
        setEffects(t, c)
        // A running plug-in gets its first state back now (nil = its defaults); otherwise it starts with it.
        if case .unit(let ref) = added, let units, units.isLoaded(slot: id) { units.setState(ref.state, slot: id) }
        return nil
    }

    // MARK: Bypass all plug-ins (D-12)

    func setUnitsBypassed(_ t: EffectTarget, _ on: Bool) {
        var c = effects(t)
        guard c.unitsBypassed != on else { return }
        c.unitsBypassed = on
        setEffects(t, c)
    }

    // MARK: Plug-in presets and parameters (D-13)

    /// "instance N of M" when the same plug-in is in this chain more than once (nil otherwise).
    func unitInstance(_ t: EffectTarget, slot id: UUID) -> (number: Int, count: Int)? {
        let slots = effects(t).slots
        guard let me = slots.first(where: { $0.id == id }), case .unit(let ref) = me.effect else { return nil }
        let same = slots.filter { if case .unit(let r) = $0.effect { return r.isSamePlugin(as: ref) } else { return false } }
        guard same.count > 1, let n = same.firstIndex(where: { $0.id == id }) else { return nil }
        return (n + 1, same.count)
    }

    func unitPresets(slot id: UUID) -> [UnitPreset] { units?.presets(slot: id) ?? [] }

    static let pluginNotRunning = "The plug-in isn't running. It starts with the sound engine."

    /// Asks the plug-in to use one of its presets and saves the result. Returns a message when the plug-in refused it
    /// or kept another preset (naming the one it uses).
    @discardableResult func chooseUnitPreset(_ t: EffectTarget, slot id: UUID, _ preset: UnitPreset) -> String? {
        var c = effects(t)
        guard let i = c.slots.firstIndex(where: { $0.id == id }), case .unit(var ref) = c.slots[i].effect else { return "That effect isn't there any more." }
        guard let units, units.isLoaded(slot: id) else { return Self.pluginNotRunning }
        guard units.setPreset(preset, slot: id) else { return "\(ref.name) didn't accept the preset “\(preset.name)”." }
        let now = units.currentPreset(slot: id)
        ref.state = units.state(slot: id) ?? ref.state
        ref.preset = now?.name ?? preset.name
        c.slots[i].effect = .unit(ref)
        setEffects(t, c)
        if let now, now.name != preset.name { return "\(ref.name) ignored “\(preset.name)” and uses “\(now.name)”." }
        return nil
    }

    func unitParameters(slot id: UUID) -> [UnitParameter] { units?.parameters(slot: id) ?? [] }

    func setUnitParameter(slot id: UUID, _ parameter: UInt32, _ value: Float) { units?.setParameter(parameter, value, slot: id) }

    /// Saves a running plug-in's current state into its slot (when its window closes, after a parameter change).
    func saveUnitState(_ t: EffectTarget, slot id: UUID) {
        guard let data = units?.state(slot: id) else { return }
        var c = effects(t)
        guard let i = c.slots.firstIndex(where: { $0.id == id }), case .unit(var ref) = c.slots[i].effect, ref.state != data else { return }
        ref.state = data
        if let p = units?.currentPreset(slot: id) { ref.preset = p.name }
        c.slots[i].effect = .unit(ref)
        setEffects(t, c)
    }
}
