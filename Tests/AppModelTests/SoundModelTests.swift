import XCTest
import SoundCore
@testable import AppModel

@MainActor
final class SoundModelTests: XCTestCase {
    var sys: FakeAudioSystem!
    var eng: FakeSoundEngine!
    var defaults: UserDefaults!

    func make(permission: AudioCapturePermission.State = .denied) -> SoundModel {
        sys = FakeAudioSystem()
        eng = FakeSoundEngine()
        defaults = UserDefaults(suiteName: "test-\(UUID())")!
        return SoundModel(system: sys, engine: eng, resolver: FakeAppResolver(), defaults: defaults,
                          permission: { permission }, ownBundleID: "app.grabwell.sound-display")
    }

    func testStartsOnTheMacsDefaultSpeaker() {
        let m = make()
        XCTAssertEqual(m.activeGroup, ["BuiltInSpeakers"])
        XCTAssertEqual(m.mode, .direct)
    }

    func testTwoSpeakersWithoutPermissionUseACombinedDevice() {
        let m = make()
        m.toggle("BT-Speaker")
        XCTAssertEqual(m.mode, .multiOutput)
        XCTAssertEqual(sys.defaultDevice(.output), m.multiUID)
        XCTAssertTrue(sys.log.contains("multi BuiltInSpeakers,BT-Speaker clock BuiltInSpeakers"))
        // Alerts stay on a real speaker.
        XCTAssertEqual(sys.defaultDevice(.systemOutput), "BuiltInSpeakers")
    }

    func testTwoSpeakersWithPermissionUseTheEngineAndLineUpLatency() {
        let m = make(permission: .granted)
        m.toggle("BT-Speaker")
        XCTAssertEqual(m.mode, .engine)
        let plan = try! XCTUnwrap(eng.current)
        XCTAssertEqual(plan.outputs.map(\.uid), ["BuiltInSpeakers", "BT-Speaker"])
        XCTAssertEqual(plan.clock, "BuiltInSpeakers")
        // The Bluetooth speaker is 200 ms late (9600 frames at 48 kHz): the built-in one waits for it.
        XCTAssertEqual(plan.outputs[0].delayMs, 200, accuracy: 0.5)
        XCTAssertEqual(plan.outputs[1].delayMs, 0, accuracy: 0.5)
        XCTAssertEqual(sys.defaultDevice(.output), "BuiltInSpeakers")
    }

    func testAtLeastOneSpeakerStaysSelected() {
        let m = make()
        m.toggle("BuiltInSpeakers")
        XCTAssertEqual(m.activeGroup, ["BuiltInSpeakers"])
    }

    func testMasterVolumeKeepsDifferences() {
        let m = make()
        m.toggle("BuiltInHeadphones")      // 0.5 and 0.4
        m.setMasterVolume(0.55)            // +0.1
        XCTAssertEqual(m.volume("BuiltInSpeakers")!, 0.6, accuracy: 0.001)
        XCTAssertEqual(m.volume("BuiltInHeadphones")!, 0.5, accuracy: 0.001)
        m.setMasterVolume(0)
        XCTAssertEqual(m.volume("BuiltInHeadphones")!, 0, accuracy: 0.001)
    }

    func testSpeakerWithoutVolumeIsLockedUnlessTheEngineCanRun() {
        XCTAssertNil(make().volume("HDMI-Monitor"))
        let m = make(permission: .granted)
        XCTAssertEqual(m.volume("HDMI-Monitor"), 1)
        m.selectOnly("HDMI-Monitor")
        m.setVolume("HDMI-Monitor", 0.3)
        XCTAssertEqual(m.mode, .engine)
        XCTAssertEqual(eng.current?.outputs.first?.gain ?? 0, 0.3, accuracy: 0.001)
    }

    func testControlCenterChoiceIsFollowedAndPreviousGroupComesBack() {
        let m = make()
        m.toggle("BT-Speaker")
        sys.plug(AudioDevice(uid: "AirPods", name: "AirPods Pro", transport: .bluetooth))
        sys.externalDefault(.output, "AirPods")
        XCTAssertEqual(m.activeGroup, ["AirPods"])
        sys.unplug("AirPods")
        XCTAssertEqual(m.activeGroup, ["BuiltInSpeakers", "BT-Speaker"])
    }

    func testDeviceGuardKeepsTheOutput() {
        let m = make()
        m.settings.guardSettings.lockOutput = true
        sys.externalDefault(.output, "BuiltInHeadphones")
        XCTAssertEqual(sys.defaultDevice(.output), "BuiltInSpeakers")
        XCTAssertEqual(m.notice, "Kept sound on MacBook Pro Speakers (Device Guard)")
    }

    func testDeviceGuardPrefersHigherPriorityWhenItArrives() {
        let m = make()
        m.settings.guardSettings.lockOutput = true
        m.settings.guardSettings.priority = ["USB-DAC", "BuiltInSpeakers"]
        sys.plug(AudioDevice(uid: "USB-DAC", name: "USB DAC", transport: .usb))
        XCTAssertEqual(m.activeGroup, ["USB-DAC"])
        XCTAssertEqual(sys.defaultDevice(.output), "USB-DAC")
    }

    func testDeviceGuardKeepsVolume() {
        let m = make()
        m.settings.guardSettings.lockVolume = true
        sys.externalVolume("BuiltInSpeakers", 0.9)
        XCTAssertEqual(m.volume("BuiltInSpeakers")!, 0.5, accuracy: 0.001)
    }

    func testUnpluggedMemberRejoins() {
        let m = make()
        m.toggle("BT-Speaker")
        let bt = sys.devices().first { $0.uid == "BT-Speaker" }!
        sys.unplug("BT-Speaker")
        XCTAssertEqual(m.activeGroup, ["BuiltInSpeakers"])
        XCTAssertEqual(m.settings.group, ["BuiltInSpeakers", "BT-Speaker"])
        sys.plug(bt)
        XCTAssertEqual(m.activeGroup, ["BuiltInSpeakers", "BT-Speaker"])
        XCTAssertEqual(m.mode, .multiOutput)
    }

    func testPerAppVolumeAndRouteGoThroughTheEngine() {
        let m = make(permission: .granted)
        sys.processes = [AudioProcess(pid: 501, bundleID: "com.spotify.client", isPlaying: true)]
        sys.onChange?()
        XCTAssertEqual(m.apps.map(\.bundleID), ["com.spotify.client"])
        m.setAppVolume("com.spotify.client", 0.5)
        m.setAppBoost("com.spotify.client", true)
        m.setAppRoute("com.spotify.client", "BuiltInHeadphones")
        let plan = try! XCTUnwrap(eng.current)
        let src = try! XCTUnwrap(plan.sources.first { $0.key == "com.spotify.client" })
        XCTAssertEqual(src.gain, 1.0, accuracy: 0.001)
        XCTAssertTrue(src.limit)
        XCTAssertEqual(src.routes, ["BuiltInHeadphones"])
        XCTAssertEqual(Set(plan.outputs.map(\.uid)), ["BuiltInSpeakers", "BuiltInHeadphones"])
        m.resetApp("com.spotify.client")
        XCTAssertEqual(m.mode, .direct)
        XCTAssertNil(eng.current)
    }

    func testIgnoredAppsLeaveTheList() {
        let m = make()
        sys.processes = [AudioProcess(pid: 7, bundleID: "com.apple.Music", isPlaying: true)]
        sys.onChange?()
        m.setIgnored("com.apple.Music", true)
        XCTAssertTrue(m.apps.isEmpty)
        XCTAssertEqual(m.ignoredApps.map(\.bundleID), ["com.apple.Music"])
    }

    func testSettingsSurviveRestart() {
        let m = make()
        m.edit("BT-Speaker") { $0.name = "Kitchen" }
        let again = SoundModel(system: sys, engine: eng, resolver: FakeAppResolver(), defaults: defaults, permission: { .denied })
        XCTAssertEqual(again.name("BT-Speaker"), "Kitchen")
    }

    func testLeftoverDevicesAreRemovedAtLaunch() {
        sys = FakeAudioSystem()
        sys.plug(AudioDevice(uid: ourDevicePrefix + "multi", name: "old", transport: .aggregate, isOurs: true))
        _ = SoundModel(system: sys, engine: FakeSoundEngine(), resolver: FakeAppResolver(),
                       defaults: UserDefaults(suiteName: "t-\(UUID())")!, permission: { .denied })
        XCTAssertFalse(sys.devices().contains { $0.uid.hasPrefix(ourDevicePrefix) })
    }
}

@MainActor
final class BluetoothTests: XCTestCase {
    func testCallModeIsDetectedAndFixed() {
        let sys = FakeAudioSystem()
        sys.plug(AudioDevice(uid: "AirPods", name: "AirPods", transport: .bluetooth, inputChannels: 1, inputVolume: 0.5, inputMuted: false, sampleRate: 16_000))
        let m = SoundModel(system: sys, engine: FakeSoundEngine(), resolver: FakeAppResolver(), defaults: UserDefaults(suiteName: "bt-\(UUID())")!, permission: { .denied })
        m.selectOnly("AirPods")
        m.selectInput("AirPods")
        XCTAssertEqual(m.callModeOutputs, ["AirPods"])
        XCTAssertTrue(m.fixCallMode())
        XCTAssertEqual(sys.defaultDevice(.input), "BuiltInMic")
    }

    func testKeepHeadphonesHighQualityMovesTheMicrophone() {
        let sys = FakeAudioSystem()
        let m = SoundModel(system: sys, engine: FakeSoundEngine(), resolver: FakeAppResolver(), defaults: UserDefaults(suiteName: "bt-\(UUID())")!, permission: { .denied })
        m.settings.keepHeadphonesHQ = true
        sys.plug(AudioDevice(uid: "Headset", name: "Headset", transport: .bluetooth, inputChannels: 1, inputVolume: 0.5, inputMuted: false))
        sys.externalDefault(.input, "Headset")
        XCTAssertEqual(sys.defaultDevice(.input), "BuiltInMic")
    }

    func testBatteryParsing() {
        let json = """
        {"SPBluetoothDataType":[{"device_connected":[{"AirPods Pro":{"device_batteryLevelLeft":"80%","device_batteryLevelRight":"75%","device_batteryLevelCase":"40%"}},{"Speaker":{"device_batteryLevelMain":"55%"}}]}]}
        """
        let r = BatteryMonitor.parse(Data(json.utf8))
        XCTAssertEqual(r["AirPods Pro"], "L 80% R 75% Case 40%")
        XCTAssertEqual(r["Speaker"], "55%")
    }
}

@MainActor
final class AirPlayTests: XCTestCase {
    func testReceiversJoinTheGroupAndAreLinedUp() {
        let sys = FakeAudioSystem()
        sys.addAirPlay()
        let eng = FakeSoundEngine()
        let m = SoundModel(system: sys, engine: eng, resolver: FakeAppResolver(), defaults: UserDefaults(suiteName: "t-\(UUID())")!,
                           permission: { .granted }, ownBundleID: "me")
        XCTAssertEqual(m.name("AirPlay-Device"), "Living Room")
        XCTAssertEqual(m.sources("AirPlay-Device").map(\.name), ["Living Room", "Bedroom TV"])
        m.toggle("AirPlay-Device")
        XCTAssertEqual(m.mode, .engine)
        let plan = eng.plans.last!!
        XCTAssertEqual(plan.clock, "BuiltInSpeakers", "never clock from AirPlay")
        let local = plan.outputs.first { $0.uid == "BuiltInSpeakers" }!
        let air = plan.outputs.first { $0.uid == "AirPlay-Device" }!
        XCTAssertGreaterThan(local.delayMs, 1500, "the local speaker waits for AirPlay")
        XCTAssertEqual(air.delayMs, 0)
        m.selectSource("AirPlay-Device", 2)
        XCTAssertEqual(m.name("AirPlay-Device"), "Bedroom TV")
        XCTAssertTrue(sys.log.contains("source AirPlay-Device 2"))
    }
}
