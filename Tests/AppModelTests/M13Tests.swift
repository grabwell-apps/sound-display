import XCTest
import SoundCore
import DisplayCore
@testable import AppModel

/// M13: Input Mix meters and mode (E-06, E-07), next/previous input (E-08), the Bluetooth lock conflict (G-06),
/// preset hint setting, overwrite and stepping (H-08…H-10), and key takeover (J-14, Q-23).
@MainActor
final class M13Tests: XCTestCase {
    var sys: FakeAudioSystem!
    var state: AppState!
    var cc: CommandCenter!
    var mixEngine: FakeInputMix!

    static let headset = AudioDevice(uid: "AirPods", name: "AirPods", transport: .bluetooth, outputChannels: 2, inputChannels: 1,
                                     volume: 0.5, muted: false, inputVolume: 0.5, inputMuted: false)

    override func setUp() async throws {
        sys = FakeAudioSystem()
        sys.processes = [AudioProcess(pid: 5, bundleID: "us.zoom.xos", isPlaying: true)]
        let defaults = UserDefaults(suiteName: "m13-\(UUID())")!
        let sound = SoundModel(system: sys, engine: FakeSoundEngine(), resolver: FakeAppResolver([5: AppIdentity(bundleID: "us.zoom.xos", name: "zoom.us", pid: 5)]),
                               defaults: defaults, permission: { .granted }, ownBundleID: "me")
        mixEngine = FakeInputMix()
        state = AppState(sound: sound, display: DisplayModel(system: FakeDisplaySystem(), defaults: defaults),
                         media: FakeMediaController(), inputMix: mixEngine, defaults: defaults)
        cc = CommandCenter(state: state)
    }

    // MARK: E-06 meters and clip history

    func testMetersHoldPeaksLatchClipsAndClear() {
        let m = state.inputMix
        m.toggleMic("USB-Mic")
        XCTAssertTrue(m.start())
        m.toggleApp("us.zoom.xos")
        let t0 = Date()
        mixEngine.fakeLevels = ["apps": 0.5, "activity:apps": 0.5, "USB-Mic": 1.4, "activity:USB-Mic": 0.7,
                                "group:apps": 0.5, "group:mics": 1.4, "group:combined": 0.9]
        m.readMeters(now: t0)
        XCTAssertTrue(m.meter("USB-Mic").clipped, "over 0 dBFS flags the source")
        XCTAssertTrue(m.meter(MixMeters.micsGroup).clipped, "and its group")
        XCTAssertFalse(m.meter(MixMeters.combined).clipped, "the combined input stayed under 0 dBFS")
        XCTAssertFalse(m.meter("apps").clipped)
        XCTAssertNil(m.meter(MixMeters.appsGroup).activity, "groups have no separate activity")

        // Levels fall: the clip flag stays, the held peak stays for a while, then follows the level.
        mixEngine.fakeLevels = ["apps": 0.1, "USB-Mic": 0.2, "group:mics": 0.2, "group:combined": 0.3]
        m.readMeters(now: t0.addingTimeInterval(1))
        XCTAssertTrue(m.meter("USB-Mic").clipped)
        XCTAssertEqual(m.meter("USB-Mic").heldPeak, 1.4, accuracy: 0.001)
        XCTAssertEqual(m.meter("USB-Mic").level, 0.2, accuracy: 0.001)
        m.readMeters(now: t0.addingTimeInterval(1 + MixMeters.holdSeconds + 0.5))
        XCTAssertEqual(m.meter("USB-Mic").heldPeak, 0.2, accuracy: 0.001)

        XCTAssertTrue(m.anyClipped)
        let gains = m.prefs
        m.clearClipping()
        XCTAssertFalse(m.anyClipped, "Clear all clipping history resets every flag")
        XCTAssertEqual(m.prefs, gains, "and changes nothing else")
    }

    func testActivityShowsWhileMuted() {
        let m = state.inputMix
        m.toggleMic("USB-Mic")
        m.prefs.micMuted["USB-Mic"] = true
        XCTAssertTrue(m.start())
        mixEngine.fakeLevels = ["USB-Mic": 0, "activity:USB-Mic": 0.3]
        m.readMeters()
        XCTAssertEqual(m.meter("USB-Mic").level, 0)
        XCTAssertTrue(m.meter("USB-Mic").isActive, "the incoming signal is seen before mute")
        XCTAssertEqual(MixMeter.text(1), "0.0 dB")
        XCTAssertEqual(MixMeter.text(0.5), "−6.0 dB")
        XCTAssertEqual(MixMeter.text(0), "−∞")
    }

    func testDoubleClickResetsGainToZeroDB() {
        let m = state.inputMix
        m.prefs.appGain = 1.7; m.prefs.micGains["USB-Mic"] = 0.3
        m.resetGain("apps"); m.resetGain("USB-Mic")
        XCTAssertEqual(m.prefs.appGain, 1)
        XCTAssertEqual(m.prefs.micGains["USB-Mic"], 1)
    }

    // MARK: E-07 mode

    func testModeDecidesTheSplitInputAndRestarts() throws {
        let m = state.inputMix
        XCTAssertEqual(m.prefs.mode, .combinedAndSeparate, "default keeps both inputs, as before")
        m.toggleMic("BuiltInMic")
        XCTAssertTrue(m.start())
        XCTAssertEqual(mixEngine.plans.last?.split, true)
        let before = mixEngine.plans.count
        m.setMode(.stereo)
        XCTAssertGreaterThan(mixEngine.plans.count, before, "a running mix starts again")
        XCTAssertEqual(mixEngine.plans.last?.split, false)
        XCTAssertTrue(m.running)
        // Saved before E-07: no mode key, so the default.
        let old = try JSONDecoder().decode(InputMixPrefs.self, from: Data(#"{"apps":["a"],"mics":[]}"#.utf8))
        XCTAssertEqual(old.mode, .combinedAndSeparate)
        XCTAssertEqual(old.apps, ["a"])
    }

    // MARK: E-08 next / previous input

    func testInputStepsWrapSkipHiddenAndBluetoothWithHighQuality() {
        let s = state.sound
        sys.plug(Self.headset)
        XCTAssertEqual(s.visibleInputs.map(\.uid), ["AirPods", "BuiltInMic", "USB-Mic"])
        XCTAssertEqual(s.defaultInput, "BuiltInMic")
        XCTAssertEqual(s.stepInput(forward: true), "USB-Mic")
        XCTAssertEqual(s.stepInput(forward: true), "AirPods", "wraps around")
        XCTAssertEqual(s.stepInput(forward: false), "USB-Mic")
        s.edit("BuiltInMic") { $0.hidden = true }
        XCTAssertEqual(s.stepInput(forward: false), "AirPods", "hidden inputs are skipped")
        s.settings.keepHeadphonesHQ = true
        XCTAssertEqual(s.peekStepInput(forward: true), "USB-Mic", "a Bluetooth mic is skipped while headphones stay in high quality")
    }

    func testInputStepAsActionCommandAndDryRun() {
        XCTAssertEqual(cc.perform(ControlAction(.nextInput)), "input")
        XCTAssertEqual(state.sound.defaultInput, "USB-Mic")
        let dry = cc.run(CommandRequest(["input", "previous"], dryRun: true))
        XCTAssertEqual(dry.code, .ok)
        XCTAssertEqual(dry.json["id"]?.string, "BuiltInMic")
        XCTAssertEqual(state.sound.defaultInput, "USB-Mic", "dry run changes nothing")
        XCTAssertEqual(cc.run(["input", "previous"]).code, .ok)
        XCTAssertEqual(state.sound.defaultInput, "BuiltInMic")
        XCTAssertEqual(ControlAction(id: "previousInput")?.kind, .previousInput, "shortcuts and MIDI bindings save the id")
        XCTAssertEqual(state.title(ControlAction(.nextInput)), "Next input device")
    }

    // MARK: G-06

    func testLockedBluetoothMicConflictsWithHighQuality() {
        let s = state.sound
        sys.plug(Self.headset)
        s.settings.guardSettings.lockInput = true
        s.selectInput("AirPods")
        XCTAssertNil(s.bluetoothLockConflict, "no conflict while high quality is off")
        XCTAssertEqual(sys.defaultDevice(.input), "AirPods")

        s.settings.keepHeadphonesHQ = true
        sys.onChange?()   // the next change macOS reports
        XCTAssertEqual(s.bluetoothLockConflict, "AirPods")
        XCTAssertNotEqual(sys.defaultDevice(.input), "AirPods", "high quality switched away from the headset mic")
        XCTAssertEqual(s.notice, SoundModel.conflictText, "the user is told once")

        s.resolveBluetoothLockConflict()
        XCTAssertFalse(s.settings.keepHeadphonesHQ)
        XCTAssertNil(s.bluetoothLockConflict)
        XCTAssertEqual(sys.defaultDevice(.input), "AirPods", "the locked microphone is back")
    }

    func testPriorityListDecidesTheLockedMic() {
        let s = state.sound
        sys.plug(Self.headset)
        s.settings.keepHeadphonesHQ = true
        s.settings.guardSettings.inputPriority = ["AirPods", "BuiltInMic"]
        XCTAssertNil(s.bluetoothLockConflict, "no lock, no conflict")
        s.settings.guardSettings.lockInput = true
        XCTAssertEqual(s.lockedInput, "AirPods")
        XCTAssertEqual(s.bluetoothLockConflict, "AirPods")
        s.settings.guardSettings.inputPriority = ["USB-Mic"]
        XCTAssertNil(s.bluetoothLockConflict)
    }

    // MARK: H-08 … H-10

    func testPresetHintSettingDefaultsOnAndDecodesFromOlderSettings() throws {
        XCTAssertTrue(UISettings().presetHint)
        var off = UISettings(); off.presetHint = false
        let back = try JSONDecoder().decode(UISettings.self, from: JSONEncoder().encode(off))
        XCTAssertFalse(back.presetHint)
        let old = try JSONDecoder().decode(UISettings.self, from: Data(#"{"hudEnabled":false}"#.utf8))
        XCTAssertTrue(old.presetHint)
        XCTAssertFalse(old.hudEnabled)
    }

    func testOverwriteReplacesContentsKeepsIdentityAndCanBeUndone() {
        let s = state.sound, pm = state.presets
        let p = pm.save(name: "Desk")
        pm.setEmoji(p.id, "💼")
        let before = pm.preset(p.id)!
        s.toggle("BT-Speaker")
        s.setVolume("BT-Speaker", 0.2)
        XCTAssertNil(pm.currentID)
        XCTAssertTrue(pm.overwrite(p.id))
        let after = pm.preset(p.id)!
        XCTAssertEqual(after.name, "Desk"); XCTAssertEqual(after.emoji, "💼"); XCTAssertEqual(after.id, p.id)
        XCTAssertEqual(after.outputs, ["BuiltInSpeakers", "BT-Speaker"])
        XCTAssertEqual(pm.currentID, p.id, "it matches the scene now")
        pm.undo()
        XCTAssertEqual(pm.preset(p.id), before)
        XCTAssertFalse(pm.overwrite(UUID()))
    }

    func testPresetStepsWrapAndSkipUnavailable() {
        let s = state.sound, pm = state.presets
        let a = pm.save(name: "A")
        s.selectOnly("BT-Speaker")
        let b = pm.save(name: "B")
        s.selectOnly("BuiltInHeadphones")
        let c = pm.save(name: "C")
        XCTAssertEqual(pm.currentID, c.id)
        XCTAssertEqual(pm.stepTarget(forward: true)?.id, a.id, "wraps after the last")
        XCTAssertEqual(pm.stepTarget(forward: false)?.id, b.id)
        pm.edit(b.id) { $0.displayGroup = [] }
        sys.unplug("BT-Speaker")
        XCTAssertEqual(pm.stepTarget(forward: false)?.id, a.id, "a preset with nothing connected is skipped")

        XCTAssertEqual(cc.perform(ControlAction(.nextPreset)), "preset")
        XCTAssertEqual(pm.list.lastApplied, a.id)
        XCTAssertEqual(cc.run(["preset", "next"]).json["id"]?.string, c.id.uuidString)
        XCTAssertEqual(cc.run(["preset", "previous"]).json["id"]?.string, a.id.uuidString)
    }

    func testPresetStepWithNoneAppliedStartsAtTheEnds() {
        let pm = state.presets
        XCTAssertNil(pm.stepTarget(forward: true))
        XCTAssertEqual(cc.run(["preset", "next"]).code, .unavailable)
        let a = pm.save(name: "A"); let b = pm.save(name: "B")
        pm.list.lastApplied = nil
        XCTAssertEqual(pm.stepTarget(forward: true)?.id, a.id)
        XCTAssertEqual(pm.stepTarget(forward: false)?.id, b.id)
    }

    func testPresetOverwriteCommandAndAPresetCalledNext() {
        let pm = state.presets
        let next = pm.save(name: "Next")
        let other = pm.save(name: "Other")
        XCTAssertEqual(cc.run(["preset", "next"]).json["id"]?.string, next.id.uuidString, "a preset really called next wins")
        state.sound.setVolume("BuiltInSpeakers", 0.11)
        let dry = cc.run(CommandRequest(["preset", "overwrite", "Other"], dryRun: true))
        XCTAssertEqual(dry.json["dryRun"]?.bool, true)
        XCTAssertNotEqual(pm.preset(other.id)?.outputStates["BuiltInSpeakers"]?.volume ?? 0, 0.11, accuracy: 0.001)
        XCTAssertEqual(cc.run(["preset", "overwrite", "Other"]).code, .ok)
        XCTAssertEqual(pm.preset(other.id)?.outputStates["BuiltInSpeakers"]?.volume ?? 0, 0.11, accuracy: 0.001)
        XCTAssertEqual(cc.run(["preset", "overwrite", "Nope"]).code, .notFound)
    }

    // MARK: J-14 what a key does

    func testMediaKeysActOnlyWhenTheyCan() {
        XCTAssertTrue(cc.canHandle(.volumeUp))
        XCTAssertEqual(cc.press(.volumeUp, fine: false), "volume")
        XCTAssertEqual(state.sound.masterVolume, 0.5625, accuracy: 0.001)
        XCTAssertEqual(cc.canHandle(.brightnessUp), state.display.keysCanAdjust)
        // Without System Audio Recording a speaker with no volume of its own can't be adjusted here.
        let defaults = UserDefaults(suiteName: "m13b-\(UUID())")!
        let sound = SoundModel(system: FakeAudioSystem(), engine: FakeSoundEngine(), resolver: FakeAppResolver(), defaults: defaults,
                               permission: { .denied }, ownBundleID: "me")
        let other = CommandCenter(state: AppState(sound: sound, display: DisplayModel(system: FakeDisplaySystem(), defaults: defaults),
                                                  media: FakeMediaController(), defaults: defaults))
        sound.selectOnly("HDMI-Monitor")
        XCTAssertFalse(other.canHandle(.volumeUp), "nothing to adjust: the key stays with macOS")
        XCTAssertTrue(other.canHandle(.mute))
        XCTAssertFalse(other.availableMediaKeys.contains(.volumeDown))
    }

    func testKeyPrefsDecodeFromOlderSettings() throws {
        let old = try JSONDecoder().decode(AutomationPrefs.self, from: Data(#"{"localControl":true}"#.utf8))
        XCTAssertEqual(old.keys, KeyTakeoverPrefs())
        XCTAssertEqual(old.keys.mode, .fullCompatibility)
        XCTAssertEqual(old.keys.keys, Set(MediaKey.allCases))
        let partial = try JSONDecoder().decode(KeyTakeoverPrefs.self, from: Data(#"{"brightnessKeys":false}"#.utf8))
        XCTAssertEqual(partial.keys, MediaKey.volumeKeys)
    }
}

// MARK: - Key takeover rules (J-14, Q-23)

@MainActor
final class FakeKeyBackend: KeyTakeoverBackend {
    var onKey: ((MediaKey, Bool, Bool) -> Bool)?
    var onReady: (() -> Void)?
    var repeatsKeys: Bool
    var needsPermission = false
    private(set) var engaged: Set<MediaKey> = []
    private(set) var engageCount = 0
    private(set) var releaseCount = 0
    init(repeats: Bool) { repeatsKeys = repeats }
    func engage(_ keys: Set<MediaKey>) -> KeyEngagement {
        engageCount += 1
        var r = KeyEngagement()
        if needsPermission { r.needsPermission = true; engaged = []; return r }
        engaged = keys; r.active = keys
        return r
    }
    func release() { releaseCount += 1; engaged = [] }
    @discardableResult func press(_ k: MediaKey, down: Bool = true, fine: Bool = false) -> Bool { onKey?(k, down, fine) ?? false }
}

@MainActor
final class KeyTakeoverTests: XCTestCase {
    var tap: FakeKeyBackend!
    var remap: FakeKeyBackend!
    var t: KeyTakeover!
    var pressed: [MediaKey] = []
    var canHandle: Set<MediaKey> = Set(MediaKey.allCases)

    override func setUp() async throws {
        tap = FakeKeyBackend(repeats: true)
        remap = FakeKeyBackend(repeats: false)
        t = KeyTakeover(backends: [.fullCompatibility: tap, .noPermission: remap])
        pressed = []
        t.canHandle = { [unowned self] in self.canHandle.contains($0) }
        t.perform = { [unowned self] k, _ in self.pressed.append(k) }
        t.repeatDelay = 60   // repeats never fire during a test; only their start and stop are checked
    }

    func testSwitchesAndAvailabilityDecideTheKeys() {
        var p = KeyTakeoverPrefs()
        t.apply(p, available: Set(MediaKey.allCases))
        XCTAssertEqual(tap.engaged, Set(MediaKey.allCases))
        XCTAssertEqual(t.statusLines.prefix(2), ["Volume keys active", "Brightness keys active"])
        p.brightnessKeys = false
        t.apply(p, available: Set(MediaKey.allCases))
        XCTAssertEqual(tap.engaged, MediaKey.volumeKeys, "brightness keys left to another tool")
        p.brightnessKeys = true
        t.apply(p, available: MediaKey.volumeKeys)
        XCTAssertEqual(tap.engaged, MediaKey.volumeKeys, "no adjustable display: brightness keys stay with macOS")
        XCTAssertTrue(t.statusLines.contains { $0.hasPrefix("Brightness keys stay with macOS") })
        let n = tap.engageCount
        t.apply(p, available: MediaKey.volumeKeys)
        XCTAssertEqual(tap.engageCount, n, "nothing changed, nothing redone")
        p.volumeKeys = false; p.brightnessKeys = false
        t.apply(p, available: Set(MediaKey.allCases))
        XCTAssertTrue(tap.engaged.isEmpty)
        XCTAssertEqual(t.statusLines, ["No keys currently controlled: both switches are off."])
    }

    func testModeSwitchReleasesTheOtherWay() {
        var p = KeyTakeoverPrefs()
        t.apply(p, available: Set(MediaKey.allCases))
        p.mode = .noPermission
        t.apply(p, available: Set(MediaKey.allCases))
        XCTAssertTrue(tap.engaged.isEmpty)
        XCTAssertGreaterThan(tap.releaseCount, 0)
        XCTAssertEqual(remap.engaged, Set(MediaKey.allCases))
    }

    func testHandBackOnLockSleepAndRecordingThenResume() {
        t.apply(KeyTakeoverPrefs(), available: Set(MediaKey.allCases))
        for reason in KeyHandBack.allCases {
            t.setHandBack(reason, true)
            XCTAssertTrue(tap.engaged.isEmpty, "\(reason): keys go back at once")
            XCTAssertFalse(tap.press(.volumeUp), "\(reason): a key that still arrives goes to macOS")
            XCTAssertTrue(t.statusLines[0].contains(reason.text))
            t.setHandBack(reason, false)
            XCTAssertEqual(tap.engaged, Set(MediaKey.allCases), "\(reason): control resumes")
        }
        t.setHandBack(.screenLocked, true); t.setHandBack(.recordingShortcut, true)
        t.setHandBack(.screenLocked, false)
        XCTAssertTrue(tap.engaged.isEmpty, "still recording a shortcut")
        t.setHandBack(.recordingShortcut, false)
        XCTAssertFalse(tap.engaged.isEmpty)
    }

    func testKeysRouteOnlyWhenTakenAndUsable() {
        t.apply(KeyTakeoverPrefs(), available: Set(MediaKey.allCases))
        XCTAssertTrue(tap.press(.volumeUp))
        XCTAssertTrue(tap.press(.volumeUp, down: false), "the release of a used key is used too")
        XCTAssertEqual(pressed, [.volumeUp], "only presses act")
        canHandle.remove(.brightnessUp)
        XCTAssertFalse(tap.press(.brightnessUp), "can't act now: macOS gets it, down and up alike")
        XCTAssertFalse(tap.press(.brightnessUp, down: false))
        XCTAssertEqual(pressed, [.volumeUp])
    }

    func testRepeatsStopOnReleaseHandBackAndKeyboardChange() {
        var p = KeyTakeoverPrefs(); p.mode = .noPermission
        t.apply(p, available: Set(MediaKey.allCases))
        remap.press(.volumeDown)
        XCTAssertEqual(t.held, .volumeDown, "the app repeats held keys for the key-mapping way")
        remap.press(.volumeDown)
        XCTAssertEqual(pressed, [.volumeDown], "a second down while held isn't a second step")
        remap.press(.volumeDown, down: false)
        XCTAssertNil(t.held)
        remap.press(.mute)
        XCTAssertNil(t.held, "mute doesn't repeat")

        remap.press(.volumeUp)
        t.keyboardsChanged()
        XCTAssertNil(t.held, "a keyboard dropping stops the repeat at once")
        XCTAssertEqual(remap.engaged, Set(MediaKey.allCases), "and the keys are taken again on the keyboards left")
        remap.press(.volumeUp)
        t.setHandBack(.asleep, true)
        XCTAssertNil(t.held)

        t.setHandBack(.asleep, false)
        var full = p; full.mode = .fullCompatibility
        t.apply(full, available: Set(MediaKey.allCases))
        tap.press(.volumeUp)
        XCTAssertNil(t.held, "macOS repeats keys itself in Full Compatibility")
    }

    func testPermissionWaitAndStatusLines() {
        tap.needsPermission = true
        t.apply(KeyTakeoverPrefs(), available: Set(MediaKey.allCases))
        XCTAssertTrue(t.statusLines[0].hasPrefix("Needs Accessibility"))
        tap.needsPermission = false
        tap.onReady?()
        XCTAssertEqual(tap.engaged, Set(MediaKey.allCases), "allowing Accessibility takes the keys without a restart")
        XCTAssertFalse(t.suggestFullCompatibility)
    }

    func testReleaseAllOnQuit() {
        var p = KeyTakeoverPrefs(); p.mode = .noPermission
        t.apply(p, available: Set(MediaKey.allCases))
        t.releaseAll()
        XCTAssertTrue(remap.engaged.isEmpty)
        XCTAssertTrue(t.engagement.active.isEmpty)
    }
}

// MARK: - No Permission Needed: key mappings (J-14)

@MainActor
final class FakeKeyboards: HIDKeyboardSystem {
    var boards: [HIDKeyboardInfo] = [HIDKeyboardInfo(id: 1, name: "Built-in"), HIDKeyboardInfo(id: 2, name: "USB Keyboard")]
    var maps: [UInt64: [HIDKeyMapEntry]] = [:]
    var refuses: Set<UInt64> = []
    var guarded = false
    func keyboards() -> [HIDKeyboardInfo] { boards }
    func mapping(_ id: UInt64) -> [HIDKeyMapEntry]? { boards.contains { $0.id == id } ? maps[id] ?? [] : nil }
    func setMapping(_ id: UInt64, _ m: [HIDKeyMapEntry]) -> Bool {
        guard !refuses.contains(id) else { return false }
        maps[id] = m; return true
    }
    func guardAgainstCrash(_ on: Bool) { guarded = on }
}

@MainActor
final class FakeFunctionKeys: FunctionKeyHotKeys {
    var onKey: ((Int, Bool, Bool) -> Void)?
    var taken: Set<Int> = []
    private(set) var registered: [Int] = []
    func isFree(_ f: Int) -> Bool { !taken.contains(f) && !registered.contains(f) }
    func register(_ fKeys: [Int]) -> [Int] { let ok = fKeys.filter { !taken.contains($0) }; registered += ok; return ok }
    func unregisterAll() { registered = [] }
}

@MainActor
final class HIDRemapTests: XCTestCase {
    var kb: FakeKeyboards!
    var fk: FakeFunctionKeys!
    var backend: HIDRemapBackend!

    override func setUp() async throws {
        kb = FakeKeyboards(); fk = FakeFunctionKeys()
        backend = HIDRemapBackend(system: kb, hotKeys: fk)
    }

    let capsToEscape = HIDKeyMapEntry(src: HIDUsage.usage(7, 0x39), dst: HIDUsage.usage(7, 0x29))

    func testMapsMediaKeysToFreeFKeysKeepingTheUsersOwnMapping() {
        kb.maps[1] = [capsToEscape]
        let r = backend.engage(Set(MediaKey.allCases))
        XCTAssertEqual(r.active, Set(MediaKey.allCases))
        XCTAssertFalse(r.notEnoughFreeKeys || r.keyboardsRejected)
        XCTAssertEqual(backend.assigned[.volumeUp], 16, "F16 first; F14 and F15 are never used")
        XCTAssertEqual(Set(backend.assigned.values), [16, 17, 18, 19, 20])
        XCTAssertTrue(kb.maps[1]!.contains(capsToEscape), "the user's caps lock mapping stays")
        XCTAssertTrue(kb.maps[1]!.contains(HIDKeyMapEntry(src: HIDUsage.usage(0x0C, 0xE9), dst: HIDUsage.functionKey(16))))
        XCTAssertEqual(kb.maps[2]!.count, 3 + 6, "three volume usages, three of each brightness key")
        XCTAssertEqual(Set(fk.registered), [16, 17, 18, 19, 20])
        XCTAssertTrue(kb.guarded, "a watchdog undoes the mapping after a crash")

        backend.release()
        XCTAssertEqual(kb.maps[1], [capsToEscape], "only our entries are taken out")
        XCTAssertEqual(kb.maps[2], [])
        XCTAssertTrue(fk.registered.isEmpty)
        XCTAssertFalse(kb.guarded)
    }

    func testFKeyPressesComeBackAsMediaKeys() {
        var got: [(MediaKey, Bool, Bool)] = []
        backend.onKey = { k, d, f in got.append((k, d, f)); return true }
        _ = backend.engage([.mute, .brightnessDown])
        XCTAssertEqual(backend.assigned, [.mute: 16, .brightnessDown: 17])
        fk.onKey?(17, true, true)
        fk.onKey?(17, false, true)
        fk.onKey?(19, true, false)   // not ours now
        XCTAssertEqual(got.map(\.0), [.brightnessDown, .brightnessDown])
        XCTAssertEqual(got.map(\.1), [true, false])
        XCTAssertTrue(got[0].2, "Shift-Option arrives as a fine step")
    }

    func testBusyFKeysAndTooFewFree() {
        fk.taken = [16, 18]                                      // another app's hotkeys
        kb.maps[2] = [HIDKeyMapEntry(src: HIDUsage.usage(7, 0x39), dst: HIDUsage.functionKey(19))]   // the user's own F19
        let r = backend.engage(Set(MediaKey.allCases))
        XCTAssertTrue(r.notEnoughFreeKeys)
        XCTAssertEqual(Set(backend.assigned.values), [17, 20, 13])
        XCTAssertEqual(r.active, [.volumeUp, .volumeDown, .mute], "volume keys come first")
    }

    func testAKeyAlreadyMappedByAnotherToolIsLeftAlone() {
        let mine = HIDKeyMapEntry(src: HIDUsage.usage(0x0C, 0xE2), dst: HIDUsage.usage(7, 0x3A))   // mute → F1, someone else's
        kb.maps[1] = [mine]
        let r = backend.engage(MediaKey.volumeKeys)
        XCTAssertEqual(r.inUseElsewhere, [.mute])
        XCTAssertTrue(r.active.contains(.mute), "still taken on the other keyboard")
        XCTAssertEqual(kb.maps[1]!.filter { $0.src == mine.src }, [mine])
    }

    func testRejectingKeyboardsAndLeftovers() {
        kb.refuses = [2]
        let r = backend.engage(MediaKey.volumeKeys)
        XCTAssertTrue(r.keyboardsRejected)
        XCTAssertEqual(r.active, MediaKey.volumeKeys, "the other keyboard took it")
        kb.refuses = [1, 2]
        _ = backend.engage(MediaKey.volumeKeys)
        kb.refuses = []
        // A crash left our entries behind: the next launch takes them out, and nothing else.
        kb.maps[1]! += [capsToEscape]
        XCTAssertEqual(HIDRemapBackend.removeLeftovers(kb), 1)
        XCTAssertEqual(kb.maps[1], [capsToEscape])
        XCTAssertEqual(HIDRemapBackend.removeLeftovers(kb), 0, "nothing to do the second time")

        kb.refuses = [1, 2]
        let none = backend.engage(MediaKey.volumeKeys)
        XCTAssertTrue(none.active.isEmpty)
        XCTAssertTrue(fk.registered.isEmpty || none.active.isEmpty)
        XCTAssertFalse(kb.guarded)
    }

    func testTakeoverSuggestsFullCompatibilityWhenMappingFails() {
        kb.refuses = [1, 2]
        let t = KeyTakeover(backends: [.noPermission: backend])
        var p = KeyTakeoverPrefs(); p.mode = .noPermission
        t.apply(p, available: Set(MediaKey.allCases))
        XCTAssertTrue(t.suggestFullCompatibility)
        XCTAssertTrue(t.statusLines.contains("Some keyboards rejected the mapping. Try Full Compatibility."))
        XCTAssertTrue(t.statusLines.contains("No keys currently controlled"))
    }
}
