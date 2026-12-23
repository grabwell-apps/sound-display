import XCTest
import DisplayCore
@testable import AppModel

@MainActor
final class DisplayModelTests: XCTestCase {
    var sys: FakeDisplaySystem!
    var defaults: UserDefaults!

    func make() -> DisplayModel {
        sys = FakeDisplaySystem()
        defaults = UserDefaults(suiteName: "test-\(UUID())")!
        return DisplayModel(system: sys, defaults: defaults)
    }

    func testStartsWithEveryControllableDisplayInTheGroupAndReadsHardware() {
        let m = make()
        XCTAssertEqual(Set(m.activeGroup), ["BUILTIN", "DELL", "TV"])
        XCTAssertEqual(m.level("BUILTIN"), 0.15 + 0.6 * 0.85, accuracy: 0.001)
        XCTAssertEqual(m.level("TV"), 1)
    }

    func testExtraDimGoesBelowTheHardwareMinimumInSoftware() {
        let m = make()
        m.setLevel("BUILTIN", 0.075)
        XCTAssertEqual(sys.hardware[1], 0)
        XCTAssertEqual(sys.dims[1]!, 0.5, accuracy: 0.001)
        m.setLevel("BUILTIN", 0.575)
        XCTAssertEqual(sys.hardware[1]!, 0.5, accuracy: 0.001)
        XCTAssertEqual(sys.dims[1], 1)
    }

    func testWithoutExtraDimTheSliderStopsAtTheHardwareMinimum() {
        let m = make()
        m.prefs.extraDim = false
        m.setLevel("DELL", 0)
        XCTAssertEqual(m.level("DELL"), 0.15)
        XCTAssertEqual(sys.hardware[2], 0)
    }

    func testSoftwareOnlyDisplaysAreDimmedByThePicture() {
        let m = make()
        m.setLevel("TV", 0.4)
        XCTAssertEqual(sys.dims[3]!, 0.4, accuracy: 0.001)
        XCTAssertFalse(sys.log.contains { $0.hasPrefix("brightness 3") })
    }

    func testUpscalingOnlyWhenTurnedOnAndSupported() {
        let m = make()
        m.setLevel("BUILTIN", 1.5)
        XCTAssertEqual(m.level("BUILTIN"), 1, "off by default")
        m.edit("BUILTIN") { $0.upscale = true }
        XCTAssertEqual(m.maxLevel("BUILTIN"), 2)
        m.setLevel("BUILTIN", 1.5)
        XCTAssertEqual(sys.upscales[1]!, 1.5, accuracy: 0.001)
        XCTAssertTrue(sys.log.contains("upscale 1 1.50 gamma"))
        m.edit("DELL") { $0.upscale = true }
        XCTAssertEqual(m.maxLevel("DELL"), 1, "the Dell has no headroom")
    }

    func testGroupSliderMovesMembersTogetherAndKeysNeverUpscale() {
        let m = make()
        m.setLevel("BUILTIN", 0.8); m.setLevel("DELL", 0.4)
        m.toggleGroup("TV")
        m.setGroupLevel(0.7)
        XCTAssertEqual(m.level("BUILTIN"), 0.9, accuracy: 0.001)
        XCTAssertEqual(m.level("DELL"), 0.5, accuracy: 0.001)
        m.edit("BUILTIN") { $0.upscale = true }
        for _ in 0..<10 { m.nudgeGroup(up: true) }
        XCTAssertEqual(m.level("BUILTIN"), 1)
        m.setGroupLevel(0)
        XCTAssertEqual(m.level("DELL"), 0)
    }

    func testTheLastGroupMemberStays() {
        let m = make()
        m.toggleGroup("TV"); m.toggleGroup("DELL"); m.toggleGroup("BUILTIN")
        XCTAssertEqual(m.activeGroup, ["BUILTIN"])
    }

    func testFollowingTheBuiltInKeepsEachOffset() {
        let m = make()
        m.setLevel("BUILTIN", 0.6); m.setLevel("DELL", 0.4)
        m.setFollowBuiltIn(true)
        sys.hardware[1] = (0.8 - 0.15) / 0.85
        m.pollBuiltIn()
        XCTAssertEqual(m.level("BUILTIN"), 0.8, accuracy: 0.001)
        XCTAssertEqual(m.level("DELL"), 0.6, accuracy: 0.001)
        m.setLevel("DELL", 0.5)
        XCTAssertEqual(m.settings("DELL").followOffset, -0.3, accuracy: 0.001)
        m.setFollowBuiltIn(false)
    }

    func testModeChangeGoesBackUnlessKept() {
        let m = make()
        let big = FakeDisplaySystem.sampleModes[1]
        m.setMode("BUILTIN", big)
        XCTAssertEqual(m.display("BUILTIN")?.currentMode, big)
        XCTAssertNotNil(m.pendingMode)
        m.revertMode()
        XCTAssertEqual(m.display("BUILTIN")?.currentMode, FakeDisplaySystem.sampleModes[0])
        m.setMode("BUILTIN", big)
        m.keepMode()
        XCTAssertNil(m.pendingMode)
        XCTAssertEqual(m.display("BUILTIN")?.currentMode, big)
    }

    func testSizesAndRates() {
        let m = make()
        XCTAssertEqual(m.sizes("BUILTIN").map(\.id), [4, 2, 1])
        XCTAssertEqual(m.rates("BUILTIN").map(\.refreshRate), [120, 60])
        XCTAssertEqual(m.mode("BUILTIN", size: FakeDisplaySystem.sampleModes[2]).id, 1, "keeps 120 Hz")
    }

    func testDisconnectAndReconnectNeverTheMainDisplay() {
        let m = make()
        XCTAssertFalse(m.disconnect("BUILTIN"))
        XCTAssertTrue(m.disconnect("DELL"))
        XCTAssertNil(m.display("DELL"))
        XCTAssertEqual(m.disconnected.map(\.uuid), ["DELL"])
        XCTAssertTrue(m.reconnect("DELL"))
        XCTAssertNotNil(m.display("DELL"))
    }

    func testVirtualDisplaysAreRememberedAndRemoved() {
        let m = make()
        XCTAssertTrue(m.addVirtual(VirtualDisplaySpec(name: "Test 4K", width: 3840, height: 2160)))
        XCTAssertEqual(m.displays.filter(\.isOurVirtual).count, 1)
        m.removeVirtual(m.prefs.virtuals[0])
        XCTAssertTrue(m.prefs.virtuals.isEmpty)
        XCTAssertEqual(m.displays.filter(\.isOurVirtual).count, 0)
    }

    func testSettingsSurviveARestartAndDimmingIsReapplied() {
        let m = make()
        m.setLevel("BUILTIN", 0.05)
        let again = DisplayModel(system: sys, defaults: defaults)
        XCTAssertEqual(again.level("BUILTIN"), 0.05, accuracy: 0.001)
        XCTAssertEqual(sys.dims[1]!, 0.05 / 0.15, accuracy: 0.001)
    }

    func testMonitorSpeakersMatchByName() {
        let m = make()
        let dev = AudioDeviceStub.hdmi(name: "DELL U2723QE")
        XCTAssertEqual(m.displayForSpeaker(dev)?.uuid, "DELL")
    }
}

import SoundCore
enum AudioDeviceStub {
    static func hdmi(name: String) -> AudioDevice {
        var d = FakeAudioSystem().devices().first { $0.uid == "HDMI-Monitor" }!
        d.name = name
        return d
    }
}
