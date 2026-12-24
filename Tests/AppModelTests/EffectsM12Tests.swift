import XCTest
import SoundCore
import DisplayCore
@testable import AppModel

/// M12: headphone catalogue (D-03), Prepare Audio Processing (D-10), restore added settings (D-11), bypass all
/// plug-ins (D-12), plug-in presets and parameters (D-13). Fakes only: no real devices or Audio Units.
@MainActor
final class EffectsM12Tests: XCTestCase {
    var sys: FakeAudioSystem!
    var eng: FakeSoundEngine!
    var host: FakeAudioUnitHost!
    var defaults: UserDefaults!
    var catalogURL: URL!

    override func setUp() async throws {
        catalogURL = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-\(UUID()).json")
        try Data(Self.fixture.utf8).write(to: catalogURL)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: catalogURL) }

    static let fixture = """
    {"source":{"name":"OPRA","url":"https://github.com/opra-project/OPRA","commit":"abc","license":"CC BY-SA 4.0"},
     "vendors":{"sennheiser":"Sennheiser","sony":"Sony"},
     "products":[["sennheiser::hd_600","HD 600","sennheiser","over_the_ear"],["sony::wh_1000xm4","WH-1000XM4","sony","over_the_ear"]],
     "presets":[[0,"oratory1990","Harman Target","https://example.org/hd600.pdf",-6.5,[["ls",105,5.5,0.71],["p",2300,-3.2,1.41]]],
                [0,"AutoEQ","Measured by oratory1990","",-5.1,[["p",20,4,0.5]]],
                [1,"Rtings/AutoEQ","","",-4,[["p",120,-3,1]]]]}
    """

    func make(permission: AudioCapturePermission.State = .granted) -> SoundModel {
        sys = FakeAudioSystem()
        eng = FakeSoundEngine()
        host = FakeAudioUnitHost()
        defaults = UserDefaults(suiteName: "m12-\(UUID())")!
        return SoundModel(system: sys, engine: eng, resolver: FakeAppResolver(), defaults: defaults,
                          permission: { permission }, ownBundleID: "me", units: host)
    }

    func makeState() -> (AppState, CommandCenter) {
        let m = make()
        let st = AppState(sound: m, display: DisplayModel(system: FakeDisplaySystem(), defaults: defaults),
                          media: FakeMediaController(), defaults: defaults, correctionCatalog: catalogURL)
        return (st, CommandCenter(state: st))
    }

    static let delay = UnitRef(type: 1, subtype: 2, manufacturer: 3, name: "Apple: AUDelay")
    static let presets = [UnitPreset(number: 0, name: "Short"), UnitPreset(number: 1, name: "Long"), UnitPreset(number: -1, name: "Mine", file: "/x/Mine.aupreset")]
    static func params() -> [UnitParameter] {
        [UnitParameter(id: 1, name: "Delay Time", min: 0, max: 2, value: 0.5, unit: "s"),
         UnitParameter(id: 2, name: "Feedback", min: -100, max: 100, value: 50, unit: "%")]
    }

    // MARK: D-03

    func testCatalogueIsReadOnlyWhenNeededAndOnce() {
        let lib = CorrectionLibrary(url: catalogURL)
        XCTAssertEqual(lib.reads, 0)
        XCTAssertNil(lib.catalog)
        XCTAssertEqual(lib.search("sony").map(\.product.name), ["WH-1000XM4"])
        XCTAssertEqual(lib.search("hd 600").count, 1)
        XCTAssertEqual(lib.reads, 1)
        let missing = CorrectionLibrary(url: URL(fileURLWithPath: "/nonexistent/catalog.json"))
        XCTAssertNil(missing.load())
        XCTAssertEqual(missing.error, "The bundled headphone catalogue couldn't be read. Import a correction file instead.")
        XCTAssertTrue(missing.search("x").isEmpty)
    }

    func testCatalogueLoadsInBackground() async {
        let lib = CorrectionLibrary(url: catalogURL)
        await lib.loadInBackground()
        XCTAssertEqual(lib.catalog?.presets.count, 3)
        await lib.loadInBackground()
        XCTAssertEqual(lib.reads, 1)
    }

    func testApplyingAPresetMakesItTheOutputsOneCorrection() throws {
        let m = make()
        let cat = try XCTUnwrap(CorrectionLibrary(url: catalogURL).load())
        m.selectOnly("BuiltInHeadphones")
        m.setEffects(.output("BuiltInHeadphones"), EffectChain([EffectSlot(EffectChain.defaultEqualizer)]))
        m.applyCorrection(cat.effect(for: cat.presets[0]), to: "BuiltInHeadphones")
        var slot = try XCTUnwrap(m.correctionSlot("BuiltInHeadphones"))
        guard case .correction(let name, _, _, let src) = slot.effect else { return XCTFail() }
        XCTAssertEqual(name, "Sennheiser HD 600")
        XCTAssertEqual(src?.creator, "oratory1990")
        // Switched off, then another preset: it replaces the first, switched on, with its own snapshot.
        var c = m.effects(.output("BuiltInHeadphones")); c.slots[1].bypass = true; m.setEffects(.output("BuiltInHeadphones"), c)
        m.applyCorrection(cat.effect(for: cat.presets[1]), to: "BuiltInHeadphones")
        XCTAssertEqual(m.effects(.output("BuiltInHeadphones")).slots.count, 2)
        slot = try XCTUnwrap(m.correctionSlot("BuiltInHeadphones"))
        XCTAssertFalse(slot.bypass)
        guard case .correction(_, _, _, let src2) = slot.effect, case .correction(_, _, _, let src3) = slot.added else { return XCTFail() }
        XCTAssertEqual(src2?.creator, "AutoEQ")
        XCTAssertEqual(src3?.creator, "AutoEQ")
        XCTAssertEqual(eng.current?.outputs.first?.effects.slots.count, 2, "the engine plays it")
        m.removeCorrection("BuiltInHeadphones")
        XCTAssertNil(m.correctionSlot("BuiltInHeadphones"))
        XCTAssertEqual(m.effects(.output("BuiltInHeadphones")).slots.count, 1)
    }

    func testCorrectionCommands() {
        let (st, cc) = makeState()
        let r = cc.run(["correction", "search", "oratory1990"])
        XCTAssertEqual(r.code, .ok)
        XCTAssertTrue(r.text.contains("sennheiser::hd_600/1"))
        XCTAssertTrue(r.text.contains("CC BY-SA 4.0"))
        XCTAssertEqual(cc.run(["correction", "search", "zzz"]).json["results"]?.array?.count, 0)
        XCTAssertEqual(cc.run(CommandRequest(["correction", "apply", "External Headphones", "2"], dryRun: true)).code, .ok)
        XCTAssertNil(st.sound.correctionSlot("BuiltInHeadphones"))
        XCTAssertEqual(cc.run(["correction", "apply", "External Headphones", "sennheiser::hd_600/1"]).code, .ok)
        XCTAssertNotNil(st.sound.correctionSlot("BuiltInHeadphones"))
        // A removed or wrong entry keeps the saved correction.
        let bad = cc.run(["correction", "apply", "External Headphones", "gone::model/4"])
        XCTAssertEqual(bad.code, .notFound)
        XCTAssertTrue(bad.text.contains("keeps its current correction"))
        guard case .correction(_, _, _, let src)? = st.sound.correctionSlot("BuiltInHeadphones")?.effect else { return XCTFail() }
        XCTAssertEqual(src?.presetID, "sennheiser::hd_600/1")
        XCTAssertEqual(cc.run(["correction", "remove", "External Headphones"]).code, .ok)
        XCTAssertNil(st.sound.correctionSlot("BuiltInHeadphones"))
        XCTAssertEqual(cc.run(["correction", "apply", "Nowhere", "1"]).code, .notFound)
        XCTAssertEqual(cc.run(["correction"]).code, .invalidArguments)
    }

    func testUnreadableCatalogueFromTheCommandLine() {
        let m = make()
        let st = AppState(sound: m, display: DisplayModel(system: FakeDisplaySystem(), defaults: defaults), media: FakeMediaController(),
                          defaults: defaults, correctionCatalog: nil)
        let r = CommandCenter(state: st).run(["correction", "search", "hd"])
        XCTAssertEqual(r.code, .unavailable)
        XCTAssertTrue(r.text.contains("Import a correction file instead"))
    }

    // MARK: D-10

    func testPreparedOutputKeepsTheEngineRunning() {
        let m = make()
        XCTAssertEqual(m.mode, .direct)
        m.setPrepareProcessing("BuiltInSpeakers", true)
        XCTAssertEqual(m.mode, .engine, "ready in advance")
        // Turning effects on now changes the running engine without rebuilding it.
        let rebuilds = eng.rebuilds
        m.setEffects(.output("BuiltInSpeakers"), EffectChain([EffectSlot(EffectChain.defaultEqualizer)]))
        XCTAssertEqual(eng.rebuilds, rebuilds)
        XCTAssertEqual(eng.current?.outputs.first?.effects.slots.count, 1)
        m.setPrepareProcessing("BuiltInSpeakers", false)
        m.setEffects(.output("BuiltInSpeakers"), EffectChain())
        XCTAssertEqual(m.mode, .direct)
    }

    func testPreparedOutputOutsideTheGroupJoinsWithoutARebuild() {
        let m = make()
        m.setPrepareProcessing("BuiltInHeadphones", true)
        let plan = eng.current
        XCTAssertEqual(Set(plan?.outputs.map(\.uid) ?? []), ["BuiltInSpeakers", "BuiltInHeadphones"])
        XCTAssertEqual(plan?.sources.first?.routes, ["BuiltInSpeakers"], "silent until it joins")
        let rebuilds = eng.rebuilds
        m.toggle("BuiltInHeadphones")
        XCTAssertEqual(eng.rebuilds, rebuilds, "joining the group only changes routes")
        XCTAssertEqual(Set(eng.current?.sources.first?.routes ?? []), ["BuiltInSpeakers", "BuiltInHeadphones"])
        // Unplugged: it leaves the engine, which isn't needed any more.
        sys.unplug("BuiltInHeadphones")
        XCTAssertNil(eng.current)
        XCTAssertEqual(m.mode, .direct)
    }

    func testPrepareNeedsThePermissionAndIsSavedLikeOtherSettings() throws {
        let m = make(permission: .denied)
        m.setPrepareProcessing("BuiltInSpeakers", true)
        XCTAssertEqual(m.mode, .direct)
        XCTAssertTrue(m.deviceSettings("BuiltInSpeakers").prepareProcessing)
        let old = try JSONDecoder().decode(DeviceSettings.self, from: Data(#"{"delayMs":20}"#.utf8))
        XCTAssertFalse(old.prepareProcessing)
        XCTAssertEqual(old.delayMs, 20)
    }

    func testPrepareHintForGroupsWithEffects() {
        let m = make()
        m.setGroup(["BuiltInSpeakers", "BT-Speaker"])
        XCTAssertNil(m.prepareHint, "no effects, no hint")
        m.setEffects(.output("BT-Speaker"), EffectChain([EffectSlot(.balance(0.2))]))
        XCTAssertTrue(m.prepareHint?.contains("MacBook Pro Speakers, Kitchen Speaker") ?? false)
        m.setPrepareProcessing("BuiltInSpeakers", true)
        XCTAssertTrue(m.prepareHint?.hasSuffix("Not yet: Kitchen Speaker.") ?? false)
        m.setPrepareProcessing("BT-Speaker", true)
        XCTAssertNil(m.prepareHint)
    }

    func testPrepareCommand() {
        let (st, cc) = makeState()
        XCTAssertEqual(cc.run(["output", "prepare", "Kitchen Speaker", "on"]).json["prepared"]?.bool, true)
        XCTAssertTrue(st.sound.deviceSettings("BT-Speaker").prepareProcessing)
        XCTAssertEqual(cc.run(["output", "prepare", "Kitchen Speaker"]).json["prepared"]?.bool, false, "toggles")
        XCTAssertEqual(cc.run(["output", "prepare", "Kitchen Speaker", "maybe"]).code, .invalidArguments)
    }

    // MARK: D-11

    func testRestoreAddedSettingsKeepsOnOff() throws {
        let m = make()
        let t = SoundModel.EffectTarget.output("BuiltInSpeakers")
        let eq = EffectSlot(EffectChain.defaultEqualizer)
        m.setEffects(t, EffectChain([eq]))
        var c = m.effects(t)
        guard case .equalizer(var bands, _) = c.slots[0].effect else { return XCTFail() }
        bands[2].gainDb = 6
        c.slots[0].effect = .equalizer(bands: bands, preampDb: -3)
        c.slots[0].bypass = true
        m.setEffects(t, c)
        XCTAssertNil(m.restoreAddedSettings(t, slot: eq.id))
        XCTAssertEqual(m.effects(t).slots[0].effect, EffectChain.defaultEqualizer)
        XCTAssertTrue(m.effects(t).slots[0].bypass, "its on/off choice is kept")
    }

    func testEffectsSavedBeforeSnapshotsSayThereIsNothingToRestore() throws {
        let m = make()
        let t = SoundModel.EffectTarget.output("BuiltInSpeakers")
        var slot = EffectSlot(.balance(0.4))
        slot.added = nil
        m.setEffects(t, EffectChain([slot]))
        let msg = try XCTUnwrap(m.restoreAddedSettings(t, slot: slot.id))
        XCTAssertTrue(msg.contains("nothing to restore"))
        XCTAssertEqual(m.effects(t).slots[0].effect, .balance(0.4))
    }

    func testRestoringAPluginPutsBackItsFirstStateAndPreset() throws {
        let m = make()
        let t = SoundModel.EffectTarget.output("BuiltInSpeakers")
        let slot = EffectSlot(.unit(Self.delay))
        m.setEffects(t, EffectChain([slot]))
        host.units[slot.id] = .init(presets: Self.presets, parameters: Self.params())
        XCTAssertNil(m.chooseUnitPreset(t, slot: slot.id, Self.presets[1]))
        guard case .unit(let changed) = m.effects(t).slots[0].effect else { return XCTFail() }
        XCTAssertEqual(changed.preset, "Long")
        XCTAssertNotNil(changed.state)
        XCTAssertEqual(host.parameters(slot: slot.id)[0].value, 1)
        XCTAssertNil(m.restoreAddedSettings(t, slot: slot.id))
        guard case .unit(let back) = m.effects(t).slots[0].effect else { return XCTFail() }
        XCTAssertNil(back.preset)
        XCTAssertNil(back.state)
        XCTAssertEqual(host.parameters(slot: slot.id), Self.params(), "the running plug-in is back at its defaults")
        XCTAssertEqual(host.log.last, "defaults")
    }

    // MARK: D-12

    func testBypassAllPluginsKeepsThemRunningAndEditable() {
        let m = make()
        let t = SoundModel.EffectTarget.app("com.example.Music")
        let unit = EffectSlot(.unit(Self.delay)), eq = EffectSlot(EffectChain.defaultEqualizer)
        m.setEffects(t, EffectChain([eq, unit]))
        let rebuilds = eng.rebuilds
        m.setUnitsBypassed(t, true)
        XCTAssertTrue(m.effects(t).unitsBypassed)
        XCTAssertEqual(eng.rebuilds, rebuilds, "plug-ins stay loaded")
        XCTAssertFalse(m.effects(t).slots[1].bypass, "each keeps its own switch")
        XCTAssertTrue(m.settings.apps["com.example.Music"]?.isCustom ?? false)
        m.setUnitsBypassed(t, false)
        XCTAssertFalse(m.effects(t).unitsBypassed)
    }

    func testEffectsCommands() {
        let (st, cc) = makeState()
        let t = SoundModel.EffectTarget.output("BuiltInSpeakers")
        let unit = EffectSlot(.unit(Self.delay))
        var balance = EffectSlot(.balance(0.1)); balance.effect = .balance(0.5)
        st.sound.setEffects(t, EffectChain([balance, unit]))
        let list = cc.run(["effects", "list", "MacBook Pro Speakers"])
        XCTAssertTrue(list.text.contains("1. Balance: on"))
        XCTAssertTrue(list.text.contains("2. Apple: AUDelay: on"))
        XCTAssertEqual(cc.run(["effects", "bypass-plugins", "MacBook Pro Speakers", "on"]).code, .ok)
        XCTAssertTrue(st.sound.effects(t).unitsBypassed)
        XCTAssertTrue(cc.run(["effects", "list", "MacBook Pro Speakers"]).text.contains("AUDelay: bypassed"))
        XCTAssertEqual(cc.run(["effects", "bypass-plugins", "MacBook Pro Speakers", "off"]).code, .ok)
        XCTAssertEqual(cc.run(["effects", "restore", "MacBook Pro Speakers", "1"]).code, .ok)
        XCTAssertEqual(st.sound.effects(t).slots[0].effect, .balance(0.1))
        XCTAssertEqual(cc.run(["effects", "restore", "MacBook Pro Speakers", "9"]).code, .invalidArguments)
        XCTAssertEqual(cc.run(["effects", "bypass-plugins", "Kitchen Speaker"]).code, .unavailable, "no plug-ins there")
        XCTAssertEqual(cc.run(["effects", "list", "Nothing"]).code, .notFound)
    }

    // MARK: D-13

    func testPluginPresetsAndAPluginThatIgnoresTheChoice() throws {
        let m = make()
        let t = SoundModel.EffectTarget.output("BuiltInSpeakers")
        let slot = EffectSlot(.unit(Self.delay))
        m.setEffects(t, EffectChain([slot]))
        XCTAssertEqual(m.chooseUnitPreset(t, slot: slot.id, Self.presets[0]), SoundModel.pluginNotRunning)
        host.units[slot.id] = .init(presets: Self.presets, parameters: Self.params(), stuckPreset: Self.presets[0])
        XCTAssertEqual(m.unitPresets(slot: slot.id).map(\.name), ["Short", "Long", "Mine"])
        XCTAssertTrue(m.unitPresets(slot: slot.id)[2].file != nil, "user presets are listed too")
        let msg = try XCTUnwrap(m.chooseUnitPreset(t, slot: slot.id, Self.presets[1]))
        XCTAssertEqual(msg, "Apple: AUDelay ignored “Long” and uses “Short”.")
        guard case .unit(let ref) = m.effects(t).slots[0].effect else { return XCTFail() }
        XCTAssertEqual(ref.preset, "Short")
        XCTAssertNotNil(m.chooseUnitPreset(t, slot: slot.id, UnitPreset(number: 7, name: "Unknown")), "refused")
    }

    func testParametersAndSavingState() {
        let m = make()
        let t = SoundModel.EffectTarget.output("BuiltInSpeakers")
        let slot = EffectSlot(.unit(Self.delay))
        m.setEffects(t, EffectChain([slot]))
        host.units[slot.id] = .init(presets: Self.presets, parameters: Self.params())
        XCTAssertEqual(m.unitParameters(slot: slot.id).matching("feed").map(\.id), [2])
        m.setUnitParameter(slot: slot.id, 2, 500)
        XCTAssertEqual(m.unitParameters(slot: slot.id)[1].value, 100, "kept in range")
        m.saveUnitState(t, slot: slot.id)
        guard case .unit(let ref) = m.effects(t).slots[0].effect else { return XCTFail() }
        XCTAssertNotNil(ref.state)
        // A plug-in with no parameters.
        let bare = EffectSlot(.unit(UnitRef(type: 9, subtype: 9, manufacturer: 9, name: "Bare")))
        host.units[bare.id] = .init()
        XCTAssertTrue(m.unitParameters(slot: bare.id).isEmpty)
    }

    func testInstanceNumbersForTheSamePluginUsedTwice() {
        let m = make()
        let t = SoundModel.EffectTarget.output("BuiltInSpeakers")
        let a = EffectSlot(.unit(Self.delay)), b = EffectSlot(.unit(Self.delay))
        let other = EffectSlot(.unit(UnitRef(type: 1, subtype: 9, manufacturer: 3, name: "Apple: AUReverb")))
        m.setEffects(t, EffectChain([a, other, b]))
        XCTAssertEqual(m.unitInstance(t, slot: a.id)?.number, 1)
        XCTAssertEqual(m.unitInstance(t, slot: b.id)?.number, 2)
        XCTAssertEqual(m.unitInstance(t, slot: b.id)?.count, 2)
        XCTAssertNil(m.unitInstance(t, slot: other.id), "used once: no instance number")
    }
}
