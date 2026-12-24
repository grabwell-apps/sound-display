import XCTest
import SoundCore
import DisplayCore
@testable import AppModel

/// M11: alert output (B-20), offline outputs (B-21), layouts (B-22), channel tools (B-23), fallback (B-24) and
/// automatic alignment (B-25). Fakes only: nothing here touches the Mac's sound.
@MainActor
final class SoundOutputsTests: XCTestCase {
    var sys: FakeAudioSystem!
    var eng: FakeSoundEngine!
    var defaults: UserDefaults!

    func make(permission: AudioCapturePermission.State = .granted, devices: [AudioDevice] = FakeAudioSystem.sample) -> SoundModel {
        sys = FakeAudioSystem(devices: devices)
        eng = FakeSoundEngine()
        defaults = UserDefaults(suiteName: "outputs-\(UUID())")!
        return SoundModel(system: sys, engine: eng, resolver: FakeAppResolver(), defaults: defaults,
                          permission: { permission }, ownBundleID: "me")
    }

    static let sixChannel = AudioDevice(uid: "USB-6", name: "Six Channel Interface", transport: .usb, outputChannels: 6)

    // MARK: B-20

    func testAlertOutputCanBeChosenAndComesBack() {
        let m = make()
        XCTAssertEqual(m.alertTarget, .followSound)
        m.setAlertTarget(.device("BuiltInHeadphones"))
        XCTAssertEqual(sys.defaultDevice(.systemOutput), "BuiltInHeadphones")
        // Changing the speakers doesn't move alerts any more.
        m.selectOnly("BT-Speaker")
        XCTAssertEqual(sys.defaultDevice(.systemOutput), "BuiltInHeadphones")
        // Unplugged: macOS moves alerts elsewhere; plugged back: they return, and the choice was kept.
        sys.unplug("BuiltInHeadphones")
        XCTAssertNotEqual(sys.defaultDevice(.systemOutput), "BuiltInHeadphones")
        XCTAssertEqual(m.alertTarget, .device("BuiltInHeadphones"))
        sys.plug(FakeAudioSystem.sample[1])
        XCTAssertEqual(sys.defaultDevice(.systemOutput), "BuiltInHeadphones")
        // A choice made in System Settings becomes the new choice.
        sys.externalDefault(.systemOutput, "BuiltInSpeakers")
        XCTAssertEqual(m.alertTarget, .device("BuiltInSpeakers"))
        // macOS's choice: the app leaves alerts alone.
        m.setAlertTarget(.system)
        m.selectOnly("BuiltInHeadphones")
        XCTAssertEqual(sys.defaultDevice(.systemOutput), "BuiltInSpeakers")
        // Following again moves them with the sound.
        m.setAlertTarget(.followSound)
        XCTAssertEqual(sys.defaultDevice(.systemOutput), "BuiltInHeadphones")
    }

    func testAlertVolume() {
        let m = make()
        XCTAssertEqual(m.alertVolume ?? 0, 0.75, accuracy: 0.001)
        m.setAlertVolume(1.4)
        XCTAssertEqual(sys.alertLevel ?? 0, 1, accuracy: 0.001)
        XCTAssertTrue(sys.log.contains("alert volume 1.00"))
    }

    // MARK: B-21

    func testOfflineOutputsStayListedWithTheirLastRate() {
        let m = make()
        m.toggle("BT-Speaker")
        m.settings.guardSettings.priority = ["BT-Speaker", "BuiltInSpeakers"]
        sys.setSampleRate("BuiltInHeadphones", 44_100)
        sys.unplug("BuiltInHeadphones")
        sys.unplug("BT-Speaker")
        XCTAssertEqual(Set(m.offlineOutputs), ["BuiltInHeadphones", "BT-Speaker"])
        XCTAssertEqual(m.lastSampleRate("BuiltInHeadphones"), 44_100)
        XCTAssertEqual(m.name("BT-Speaker"), "Kitchen Speaker")
        XCTAssertEqual(m.settings.group, ["BuiltInSpeakers", "BT-Speaker"], "group keeps its offline member")
        XCTAssertEqual(m.settings.guardSettings.priority, ["BT-Speaker", "BuiltInSpeakers"], "priority keeps its place")
        XCTAssertEqual(m.offlineSummary(["BuiltInSpeakers", "BT-Speaker", "BuiltInHeadphones"]), "2 offline outputs")
        XCTAssertEqual(m.offlineSummary(["BT-Speaker"]), "All offline")
        XCTAssertNil(m.offlineSummary(["BuiltInSpeakers"]))
        // Remembered across launches.
        let again = SoundModel(system: sys, engine: FakeSoundEngine(), resolver: FakeAppResolver(), defaults: defaults,
                               permission: { .granted }, ownBundleID: "me")
        XCTAssertEqual(Set(again.offlineOutputs), ["BuiltInHeadphones", "BT-Speaker"])
        // Forgetting removes it everywhere; a connected device can't be forgotten.
        m.forgetDevice("BT-Speaker")
        m.forgetDevice("BuiltInSpeakers")
        XCTAssertEqual(m.offlineOutputs, ["BuiltInHeadphones"])
        XCTAssertEqual(m.settings.group, ["BuiltInSpeakers"])
        XCTAssertEqual(m.settings.guardSettings.priority, ["BuiltInSpeakers"])
    }

    func testOldSettingsDecodeWithDefaults() throws {
        let old = #"{"group":["A"],"devices":{"A":{"role":2,"delayMs":20}},"autoAlign":false}"#
        let s = try JSONDecoder().decode(SoundSettings.self, from: Data(old.utf8))
        XCTAssertEqual(s.group, ["A"])
        XCTAssertEqual(s.devices["A"]?.speakerRole, .frontRight)
        XCTAssertEqual(s.devices["A"]?.swapChannels, false)
        XCTAssertNil(s.devices["A"]?.leftChannel)
        XCTAssertEqual(s.layout, .stereo)
        XCTAssertNil(s.alertOutput)
        XCTAssertTrue(s.knownDevices.isEmpty)
        XCTAssertTrue(s.showOfflineOutputs)
        XCTAssertFalse(s.autoAlign)
    }

    // MARK: B-22

    func testRolesNeedBothFrontSpeakers() {
        let m = make()
        m.toggle("BuiltInHeadphones")
        m.setRole("BuiltInSpeakers", .frontLeft)
        XCTAssertTrue(m.effectiveRoles.isEmpty)
        XCTAssertNotNil(m.layoutNote)
        XCTAssertEqual(eng.current?.outputs.map(\.role), [0, 0], "until the pair is complete everyone plays full stereo")
        m.setRole("BuiltInHeadphones", .frontRight)
        XCTAssertNil(m.layoutNote)
        XCTAssertEqual(eng.current?.outputs.map(\.role), [1, 2])
        // A role belongs to one speaker.
        m.setRole("BuiltInHeadphones", .frontLeft)
        XCTAssertEqual(m.deviceSettings("BuiltInSpeakers").speakerRole, .full)
        XCTAssertTrue(m.effectiveRoles.isEmpty)
    }

    func testSurroundLayoutAndSwapping() {
        let m = make(devices: FakeAudioSystem.sample + [Self.sixChannel])
        m.setGroup(["BuiltInSpeakers", "BuiltInHeadphones", "HDMI-Monitor", "USB-6"])
        m.setRole("BuiltInSpeakers", .frontLeft)
        m.setRole("BuiltInHeadphones", .frontRight)
        m.setRole("HDMI-Monitor", .center)
        XCTAssertNil(m.effectiveRoles["HDMI-Monitor"], "stereo has no centre")
        m.setLayout(.surround51)
        m.setRole("USB-6", .subwoofer)
        XCTAssertEqual(m.effectiveRoles["HDMI-Monitor"], .center)
        let roles = Dictionary(uniqueKeysWithValues: eng.current!.outputs.map { ($0.uid, $0.role) })
        XCTAssertEqual(roles, ["BuiltInSpeakers": 1, "BuiltInHeadphones": 2, "HDMI-Monitor": 3, "USB-6": 6])
        m.swapSides()
        XCTAssertEqual(m.effectiveRoles["BuiltInSpeakers"], .frontRight)
        XCTAssertEqual(m.effectiveRoles["BuiltInHeadphones"], .frontLeft)
        // Back to stereo: centre and sub go back to full stereo.
        m.setLayout(.stereo)
        XCTAssertEqual(m.deviceSettings("HDMI-Monitor").speakerRole, .full)
        XCTAssertEqual(m.deviceSettings("USB-6").speakerRole, .full)
        XCTAssertEqual(m.effectiveRoles.count, 2)
    }

    func testSurroundPresetsKeepTheirMembers() {
        let disp = FakeDisplaySystem()
        let m = make()
        let state = AppState(sound: m, display: DisplayModel(system: disp, defaults: defaults), media: FakeMediaController(), defaults: defaults)
        m.toggle("BuiltInHeadphones")
        m.setLayout(.quad)
        m.setRole("BuiltInSpeakers", .frontLeft)
        m.setRole("BuiltInHeadphones", .frontRight)
        let p = state.presets.save(name: "Room")
        XCTAssertTrue(p.hasLayout)
        XCTAssertEqual(p.layoutLabel, "4.0")
        state.presets.addOutput(p.id, "BT-Speaker")
        state.presets.removeOutput(p.id, "BuiltInSpeakers")
        XCTAssertEqual(state.presets.preset(p.id)?.outputs, ["BuiltInSpeakers", "BuiltInHeadphones"], "members are read-only")
        m.setLayout(.stereo)
        m.clearRoles()
        state.presets.apply(p.id)
        XCTAssertEqual(m.settings.layout, .quad)
        XCTAssertEqual(m.effectiveRoles.count, 2)
        let plain = state.presets.save(name: "Plain")
        state.presets.edit(plain.id) { $0.outputStates = $0.outputStates.mapValues { var o = $0; o.role = 0; return o } }
        state.presets.addOutput(plain.id, "BT-Speaker")
        XCTAssertTrue(state.presets.preset(plain.id)!.outputs.contains("BT-Speaker"))
    }

    // MARK: B-23

    func testSwapAndPhysicalChannels() {
        let m = make(devices: FakeAudioSystem.sample + [Self.sixChannel])
        m.selectOnly("USB-6")
        m.setSwapChannels("USB-6", true)
        XCTAssertEqual(m.mode, .engine, "swapping needs the engine even for one speaker")
        XCTAssertEqual(eng.current?.outputs.first?.swap, true)
        let before = eng.rebuilds
        m.setPhysicalChannels("USB-6", left: 3, right: 4)
        XCTAssertEqual(eng.current?.outputs.first?.leftChannel, 3)
        XCTAssertEqual(eng.current?.outputs.first?.rightChannel, 4)
        XCTAssertEqual(eng.rebuilds, before + 1, "channel choices are set when the engine starts")
        m.setPhysicalChannels("USB-6", left: 9, right: 2)
        XCTAssertNil(m.deviceSettings("USB-6").leftChannel, "a channel the device doesn't have is refused")
        m.resetChannels("USB-6")
        XCTAssertFalse(m.deviceSettings("USB-6").hasChannelChanges)
        XCTAssertEqual(m.mode, .direct)
    }

    func testChannelTestWalksLeftThenRight() {
        let m = make()
        XCTAssertNil(m.startChannelTest("BuiltInSpeakers"))
        XCTAssertEqual(m.mode, .engine)
        XCTAssertEqual(eng.current?.testTone, EnginePlan.TestTone(uid: "BuiltInSpeakers", side: .left))
        m.advanceChannelTest()
        XCTAssertEqual(eng.current?.testTone, EnginePlan.TestTone(uid: "BuiltInSpeakers", side: .right))
        m.advanceChannelTest()
        XCTAssertNil(m.channelTest)
        XCTAssertEqual(m.mode, .direct, "the engine stops again when nothing else needs it")
        // A speaker outside the group can be tested too (it gets only the tone).
        XCTAssertNil(m.startChannelTest("BuiltInHeadphones"))
        XCTAssertTrue(eng.current!.outputs.contains { $0.uid == "BuiltInHeadphones" })
        XCTAssertFalse(eng.current!.sources[0].routes.contains("BuiltInHeadphones"))
        m.stopChannelTest()
        XCTAssertNil(eng.current)
    }

    func testLayoutTestAndPermission() {
        let m = make()
        XCTAssertNotNil(m.startChannelTest(nil), "no layout yet")
        m.toggle("BuiltInHeadphones")
        m.setRole("BuiltInSpeakers", .frontLeft)
        m.setRole("BuiltInHeadphones", .frontRight)
        XCTAssertNil(m.startChannelTest(nil))
        XCTAssertEqual(m.channelTest?.steps.map(\.label), ["Front Left", "Front Right"])
        XCTAssertEqual(eng.current?.testTone, EnginePlan.TestTone(uid: "BuiltInSpeakers", side: .both))
        m.stopChannelTest()
        let denied = make(permission: .denied)
        XCTAssertNotNil(denied.startChannelTest("BuiltInSpeakers"))
        XCTAssertNil(denied.channelTest)
    }

    // MARK: B-24

    func testEngineThatCannotStartFallsBackAndKeepsSettings() {
        let m = make()
        eng.failToStart = "Couldn't combine the speakers (-1)."
        m.toggle("BT-Speaker")
        m.edit("BT-Speaker") { $0.delayMs = 30 }
        XCTAssertEqual(m.fallback, .couldNotStart("Couldn't combine the speakers (-1)."))
        XCTAssertEqual(m.mode, .multiOutput, "playback goes the normal way")
        XCTAssertTrue(m.waitingForSupportedAudio)
        XCTAssertEqual(m.deviceSettings("BT-Speaker").delayMs, 30, "settings are kept")
        XCTAssertNotNil(m.problem)
        // No new try on every change…
        let tries = eng.plans.count
        m.setVolume("BuiltInSpeakers", 0.3)
        XCTAssertEqual(eng.plans.filter { $0 != nil }.count, eng.plans.prefix(tries).filter { $0 != nil }.count)
        // …but Retry tries again.
        eng.failToStart = nil
        m.retryProcessing()
        XCTAssertNil(m.fallback)
        XCTAssertEqual(m.mode, .engine)
        XCTAssertEqual(eng.current?.outputs.first { $0.uid == "BT-Speaker" }?.delayMs ?? 0, 30, accuracy: 0.5)
    }

    func testEngineThatStopsFallsBackAndRetriesWhenDevicesChange() {
        let m = make()
        m.toggle("BT-Speaker")
        XCTAssertEqual(m.mode, .engine)
        eng.nextHealth = .stopped("The speakers stopped taking sound.")
        m.checkEngineHealth()
        XCTAssertEqual(m.fallback, .stopped("The speakers stopped taking sound."))
        XCTAssertEqual(m.mode, .multiOutput)
        XCTAssertNil(eng.current)
        // A plain refresh (nothing changed) keeps waiting.
        sys.externalVolume("BuiltInSpeakers", 0.2)
        XCTAssertNotNil(m.fallback)
        // A device arriving is a reason to try again.
        sys.plug(AudioDevice(uid: "USB-DAC", name: "USB DAC", transport: .usb))
        XCTAssertNil(m.fallback)
        XCTAssertEqual(m.mode, .engine)
        // No sound from apps also falls back.
        eng.nextHealth = .noAudio
        m.checkEngineHealth()
        XCTAssertEqual(m.fallback, .noAudio)
    }

    func testUnsupportedFormatWaitsForASupportedOne() {
        let m = make()
        m.toggle("BT-Speaker")
        sys.setSampleRate("BT-Speaker", 16_000)
        XCTAssertEqual(m.fallback, .unsupported("BT-Speaker"))
        XCTAssertEqual(m.mode, .multiOutput)
        XCTAssertTrue(m.fallback!.text(m).contains("16 kHz"))
        sys.setSampleRate("BT-Speaker", 48_000)
        XCTAssertNil(m.fallback)
        XCTAssertEqual(m.mode, .engine)
    }

    func testFallbackClearsWhenProcessingIsNoLongerNeeded() {
        let m = make()
        eng.failToStart = "no"
        m.toggle("BT-Speaker")
        XCTAssertNotNil(m.fallback)
        m.toggle("BT-Speaker")
        XCTAssertNil(m.fallback)
        XCTAssertNil(m.problem)
        XCTAssertEqual(m.mode, .direct)
    }

    // MARK: B-25

    func testUnknownDelayTurnsAutomaticCompensationOff() {
        var devices = FakeAudioSystem.sample
        devices[2].latencyKnown = false   // the Bluetooth speaker
        let m = make(devices: devices)
        m.toggle("BT-Speaker")
        m.edit("BuiltInSpeakers") { $0.delayMs = 50 }
        XCTAssertTrue(m.alignmentNote?.contains("Kitchen Speaker") ?? false)
        let plan = eng.current!
        XCTAssertEqual(plan.outputs.first { $0.uid == "BuiltInSpeakers" }?.delayMs ?? 0, 50, accuracy: 0.5, "manual delay still applies")
        XCTAssertEqual(plan.outputs.first { $0.uid == "BT-Speaker" }?.delayMs ?? 0, 0, accuracy: 0.5)
    }

    func testGapOverOneSecondTurnsItOffButAirPlayIsLinedUp() {
        let far = AudioDevice(uid: "Far", name: "Far Speaker", transport: .bluetooth, outputLatencyFrames: 72_000)   // 1.5 s
        let m = make(devices: FakeAudioSystem.sample + [far])
        m.toggle("Far")
        XCTAssertTrue(m.alignmentNote?.contains("more than 1 second") ?? false)
        XCTAssertEqual(eng.current?.outputs.first { $0.uid == "BuiltInSpeakers" }?.delayMs ?? -1, 0, accuracy: 0.5)
        m.toggle("Far")
        sys.addAirPlay()
        m.toggle("AirPlay-Device")
        XCTAssertNil(m.alignmentNote)
        XCTAssertGreaterThan(eng.current?.outputs.first { $0.uid == "BuiltInSpeakers" }?.delayMs ?? 0, 1500)
        XCTAssertGreaterThan(m.autoDelay("BuiltInSpeakers"), 1500)
    }

    func testOnlyOutputsPlayingTheSameSoundAreLinedUp() {
        let m = make()
        sys.processes = [AudioProcess(pid: 501, bundleID: "com.spotify.client", isPlaying: true)]
        sys.onChange?()
        m.toggle("BT-Speaker")
        m.setAppRoute("com.spotify.client", "BuiltInHeadphones")
        let plan = eng.current!
        XCTAssertEqual(plan.outputs.first { $0.uid == "BuiltInSpeakers" }?.delayMs ?? 0, 200, accuracy: 0.5)
        XCTAssertEqual(plan.outputs.first { $0.uid == "BuiltInHeadphones" }?.delayMs ?? -1, 0, accuracy: 0.5,
                       "an app's own speaker plays other sound, so it isn't delayed")
    }
}

@MainActor
final class OutputCommandTests: XCTestCase {
    func testLayoutChannelAlertOfflineAndRetryCommands() {
        let sys = FakeAudioSystem(devices: FakeAudioSystem.sample + [SoundOutputsTests.sixChannel])
        let eng = FakeSoundEngine()
        let defaults = UserDefaults(suiteName: "outcmd-\(UUID())")!
        let sound = SoundModel(system: sys, engine: eng, resolver: FakeAppResolver(), defaults: defaults, permission: { .granted }, ownBundleID: "me")
        let state = AppState(sound: sound, display: DisplayModel(system: FakeDisplaySystem(), defaults: defaults), media: FakeMediaController(), defaults: defaults)
        let cc = CommandCenter(state: state)

        sound.toggle("BuiltInHeadphones")
        XCTAssertEqual(cc.run(["layout", "5.1"]).code, .ok)
        XCTAssertEqual(cc.run(["output", "role", "MacBook Pro Speakers", "fl"]).code, .ok)
        XCTAssertEqual(cc.run(["output", "role", "External Headphones", "fr"]).json["active"]?.bool, true)
        XCTAssertEqual(cc.run(["layout"]).json["roles"]?["Front Left"]?.string, "BuiltInSpeakers")
        XCTAssertEqual(cc.run(["layout", "stereo"]).code, .ok)
        XCTAssertEqual(cc.run(["output", "role", "External Headphones", "sub"]).code, .invalidArguments, "stereo has no sub")
        XCTAssertEqual(cc.run(["output", "swap", "Six", "on"]).code, .ok)
        XCTAssertTrue(sound.deviceSettings("USB-6").swapChannels)
        XCTAssertEqual(cc.run(["output", "channels", "Six", "5", "6"]).json["left"]?.number, 5)
        XCTAssertEqual(cc.run(["output", "channels", "Six", "7"]).code, .invalidArguments)
        XCTAssertEqual(cc.run(["output", "channels", "Six", "reset"]).code, .ok)
        XCTAssertEqual(cc.run(["output", "test", "Six"]).code, .ok)
        XCTAssertEqual(sound.channelTest?.current.uid, "USB-6")
        sound.stopChannelTest()

        XCTAssertEqual(cc.run(["alert", "output", "External Headphones", "volume", "40"]).code, .ok)
        XCTAssertEqual(sys.defaultDevice(.systemOutput), "BuiltInHeadphones")
        XCTAssertEqual(sys.alertLevel ?? 0, 0.4, accuracy: 0.001)
        XCTAssertEqual(cc.run(CommandRequest(["alert", "volume", "+10"], dryRun: true)).json["dryRun"]?.bool, true)
        XCTAssertEqual(sys.alertLevel ?? 0, 0.4, accuracy: 0.001)
        XCTAssertEqual(cc.run(["alert", "output", "follow"]).json["target"]?.string, "follows the sound output")

        sys.unplug("BT-Speaker")
        XCTAssertTrue(cc.run(["offline"]).text.contains("Kitchen Speaker (Offline output, last 48 kHz)"))
        XCTAssertEqual(cc.run(["status"]).json["offlineOutputs"]?.array?.count, 1)
        XCTAssertEqual(cc.run(["offline", "forget", "Kitchen"]).code, .ok)
        XCTAssertTrue(sound.offlineOutputs.isEmpty)

        XCTAssertEqual(cc.run(["retry"]).code, .ok)
        eng.failToStart = "no"
        sound.retryProcessing()
        XCTAssertNotNil(cc.run(["status"]).json["processing"])
        XCTAssertEqual(cc.run(["retry"]).code, .unavailable)
        eng.failToStart = nil
        XCTAssertEqual(cc.run(["retry"]).code, .ok)
        XCTAssertNil(sound.fallback)
    }
}
