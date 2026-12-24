import XCTest
@testable import SoundCore

/// M12: the headphone catalogue (D-03), effect snapshots (D-11), plug-in bypass (D-12) and plug-in search (D-13).
final class CatalogAndUnitTests: XCTestCase {
    /// A tiny catalogue in the bundled file's format (the real one has 12,594 presets).
    static let fixture = """
    {"source":{"name":"OPRA","url":"https://github.com/opra-project/OPRA","commit":"abc","license":"CC BY-SA 4.0"},
     "vendors":{"sennheiser":"Sennheiser","sony":"Sony","akg":"AKG"},
     "products":[["sennheiser::hd_600","HD 600","sennheiser","over_the_ear"],
                 ["sony::wh_1000xm4","WH-1000XM4","sony","over_the_ear"],
                 ["akg::k371","K371","akg","over_the_ear"]],
     "presets":[[0,"oratory1990","Harman Target","https://example.org/hd600.pdf",-6.5,[["ls",105,5.5,0.71],["p",2300,-3.2,1.41],["hs",10000,-2,0.71]]],
                [0,"AutoEQ","Measured by oratory1990","",-5.1,[["p",20,4,0.5],["lp",18000,0,0.7]]],
                [1,"Rtings/AutoEQ","","",-4,[["p",120,-3,1]]],
                [2,"AutoEQ","Measured by Crinacle","",-3,[["p",3000,2,2]]],
                [1,"Nobody","bad filter","",0,[["zz",1,1,1]]]]}
    """

    func catalog() throws -> HeadphoneCatalog { try HeadphoneCatalog.parse(Data(Self.fixture.utf8)) }

    func testCatalogueReadsProductsPresetsAndSkipsBadEntries() throws {
        let c = try catalog()
        XCTAssertEqual(c.source.license, "CC BY-SA 4.0")
        XCTAssertEqual(c.products.count, 3)
        XCTAssertEqual(c.presets.count, 4, "the preset with an unknown filter type is left out")
        XCTAssertEqual(c.products[0].fullName, "Sennheiser HD 600")
        XCTAssertEqual(c.products[0].presets, [0, 1])
        let p = c.presets[0]
        XCTAssertEqual(p.id, "sennheiser::hd_600/1")
        XCTAssertEqual(p.bands.map(\.type), [.lowShelf, .peak, .highShelf])
        XCTAssertEqual(p.preampDb, -6.5)
        XCTAssertEqual(c.presets[1].bands.last?.type, .lowPass)
        XCTAssertEqual(c.preset("sennheiser::hd_600/2")?.creator, "AutoEQ")
        XCTAssertEqual(c.preset("2")?.creator, "Rtings/AutoEQ")
        XCTAssertNil(c.preset("sennheiser::hd_600/9"))
        XCTAssertNil(c.preset("99"))
        XCTAssertThrowsError(try HeadphoneCatalog.parse(Data("{}".utf8)))
        XCTAssertThrowsError(try HeadphoneCatalog.load(from: URL(fileURLWithPath: "/nonexistent/catalog.json")))
    }

    func testSearchByBrandModelCreatorAndTarget() throws {
        let c = try catalog()
        XCTAssertEqual(c.search("sennheiser").map(\.product.name), ["HD 600"])
        XCTAssertEqual(c.search("hd 600").first?.presets.count, 2, "a model match lists all its presets")
        XCTAssertEqual(c.search("WH-1000").map(\.product.name), ["WH-1000XM4"])
        // By creator: only the matching presets are listed for each headphone.
        let ora = c.search("oratory1990")
        XCTAssertEqual(ora.map(\.product.name), ["HD 600"])
        XCTAssertEqual(ora.first?.presets.count, 2, "both name oratory1990 (creator, or 'measured by')")
        XCTAssertEqual(c.search("crinacle").map(\.product.name), ["K371"])
        XCTAssertEqual(c.search("harman").first?.presets.map(\.creator), ["oratory1990"])
        // Words may match different fields.
        XCTAssertEqual(c.search("sennheiser harman").first?.presets.count, 1)
        XCTAssertTrue(c.search("nothing like this").isEmpty)
        XCTAssertTrue(c.search("  ").isEmpty)
    }

    func testCatalogueEffectCarriesItsSource() throws {
        let c = try catalog()
        guard case .correction(let name, let bands, let pre, let src) = c.effect(for: c.presets[0]) else { return XCTFail() }
        XCTAssertEqual(name, "Sennheiser HD 600")
        XCTAssertEqual(bands.count, 3)
        XCTAssertEqual(pre, -6.5)
        XCTAssertEqual(src?.creator, "oratory1990")
        XCTAssertEqual(src?.details, "Harman Target")
        XCTAssertEqual(src?.catalogue, "OPRA")
        XCTAssertEqual(src?.license, "CC BY-SA 4.0")
        XCTAssertEqual(src?.presetID, "sennheiser::hd_600/1")
    }

    /// The real bundled file, when it's there: every preset readable, counts as the notice says.
    func testBundledCatalogueReads() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/OPRA/catalog.json")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("no bundled catalogue") }
        let c = try HeadphoneCatalog.load(from: url)
        XCTAssertEqual(c.presets.count, 12_594)
        XCTAssertEqual(c.products.count, 6_229)
        XCTAssertFalse(c.search("hd 600").isEmpty)
        XCTAssertLessThanOrEqual(c.presets.map(\.bands.count).max() ?? 0, 40, "fits the engine's band limit")
    }

    func testSettingsSavedBeforeM12StillRead() throws {
        // An effect chain as 0.1.0 saved it: no source, no snapshot, no bypass-all.
        let old = """
        {"slots":[{"id":"8D3F0C4E-0D7A-4B53-9F43-4E8B2B8A0C11","effect":{"correction":{"name":"HD 600","bands":[{"type":"peak","frequency":100,"gainDb":-2,"q":1,"enabled":true}],"preampDb":-3}},"bypass":true},
                  {"id":"8D3F0C4E-0D7A-4B53-9F43-4E8B2B8A0C12","effect":{"unit":{"_0":{"type":1635083896,"subtype":1,"manufacturer":2,"name":"Apple: AUDelay"}}},"bypass":false}]}
        """
        let chain = try JSONDecoder().decode(EffectChain.self, from: Data(old.utf8))
        XCTAssertFalse(chain.unitsBypassed)
        XCTAssertEqual(chain.slots.count, 2)
        XCTAssertNil(chain.slots[0].added, "no snapshot for effects saved before")
        XCTAssertTrue(chain.slots[0].bypass)
        guard case .correction(_, _, -3, nil) = chain.slots[0].effect else { return XCTFail("\(chain.slots[0].effect)") }
        guard case .unit(let ref) = chain.slots[1].effect else { return XCTFail() }
        XCTAssertNil(ref.preset)
        // A round trip keeps everything new.
        var c2 = chain
        c2.unitsBypassed = true
        c2.slots.append(EffectSlot(.balance(0.3)))
        let back = try JSONDecoder().decode(EffectChain.self, from: JSONEncoder().encode(c2))
        XCTAssertEqual(back, c2)
        XCTAssertEqual(back.slots[2].added, .balance(0.3))
    }

    func testNewSlotsSnapshotAndBypassAllSkipsOnlyPlugins() {
        let unit = EffectSlot(.unit(UnitRef(type: 1, subtype: 2, manufacturer: 3, name: "X")))
        let eq = EffectSlot(EffectChain.defaultEqualizer)
        XCTAssertEqual(eq.added, EffectChain.defaultEqualizer)
        var c = EffectChain([eq, unit])
        XCTAssertTrue(c.hasUnits)
        XCTAssertFalse(c.isSkipped(unit))
        c.unitsBypassed = true
        XCTAssertTrue(c.isSkipped(unit))
        XCTAssertFalse(c.isSkipped(eq))
        XCTAssertFalse(c.isEmpty, "bypassed plug-ins keep running so they stay editable")
    }

    func testPluginSearchByNameOrManufacturer() {
        func choice(_ n: String, _ m: String) -> UnitChoice { UnitChoice(ref: UnitRef(type: 0, subtype: 0, manufacturer: 0, name: "\(m): \(n)"), name: n, manufacturer: m) }
        let list = [choice("AUDelay", "Apple"), choice("AUPeakLimiter", "Apple"), choice("Pro-Q 3", "FabFilter"), choice("Apple Verb", "Someone")]
        XCTAssertEqual(list.matching("delay").map(\.name), ["AUDelay"])
        XCTAssertEqual(list.matching("fabfilter").map(\.name), ["Pro-Q 3"])
        XCTAssertEqual(list.matching("apple").map(\.name), ["Apple Verb", "AUDelay", "AUPeakLimiter"], "name matches first")
        XCTAssertEqual(list.matching("").count, 4)
        XCTAssertTrue(list.matching("reverb 9000").isEmpty)
    }

    func testParameterSearch() {
        let ps = [UnitParameter(id: 1, name: "Delay Time", min: 0, max: 2, value: 1, unit: "s"),
                  UnitParameter(id: 2, name: "Feedback", min: -100, max: 100, value: 50, unit: "%"),
                  UnitParameter(id: 3, name: "Dry/Wet Mix", min: 0, max: 100, value: 50, unit: "%")]
        XCTAssertEqual(ps.matching("time").map(\.id), [1])
        XCTAssertEqual(ps.matching("MIX wet").map(\.id), [3])
        XCTAssertEqual(ps.matching("").count, 3)
    }

    func testEngineStructureIgnoresOutputOrder() {
        let a = EnginePlan(sources: [], outputs: [.init(uid: "A"), .init(uid: "B")], clock: "A")
        let b = EnginePlan(sources: [], outputs: [.init(uid: "B"), .init(uid: "A")], clock: "A")
        XCTAssertEqual(a.structure, b.structure, "a prepared output joining the group needs no rebuild")
    }
}
