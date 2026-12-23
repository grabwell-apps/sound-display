import XCTest
import SoundCore
import DisplayCore
@testable import AppModel

@MainActor
final class CommandTests: XCTestCase {
    var sys: FakeAudioSystem!
    var state: AppState!
    var cc: CommandCenter!

    override func setUp() async throws {
        sys = FakeAudioSystem()
        let defaults = UserDefaults(suiteName: "test-\(UUID())")!
        let sound = SoundModel(system: sys, engine: FakeSoundEngine(), resolver: FakeAppResolver([
            7: AppIdentity(bundleID: "com.apple.Safari", name: "Safari", pid: 7),
        ]), defaults: defaults, permission: { .granted }, ownBundleID: "me")
        state = AppState(sound: sound, display: DisplayModel(system: FakeDisplaySystem(), defaults: defaults),
                         media: FakeMediaController(), defaults: defaults)
        cc = CommandCenter(state: state)
    }

    func testVolumeAbsoluteRelativeAndBadValues() {
        XCTAssertEqual(cc.run(["volume", "40"]).code, .ok)
        XCTAssertEqual(state.sound.masterVolume, 0.4, accuracy: 0.001)
        XCTAssertEqual(cc.run(["volume", "+10"]).json["volume"]?.number, 50)
        XCTAssertEqual(cc.run(["volume", "-5%"]).json["volume"]?.number, 45)
        XCTAssertEqual(cc.run(["volume", "150"]).code, .invalidArguments)
        XCTAssertEqual(cc.run(["volume"]).code, .invalidArguments)
    }

    func testDryRunChangesNothing() {
        let r = cc.run(CommandRequest(["volume", "10"], dryRun: true))
        XCTAssertEqual(r.json["dryRun"]?.bool, true)
        XCTAssertEqual(state.sound.masterVolume, 0.5, accuracy: 0.001)
    }

    func testTargetsByIdNameAndAmbiguity() {
        XCTAssertEqual(cc.run(["output", "toggle", "Kitchen Speaker"]).code, .ok)
        XCTAssertTrue(state.sound.isSelected("BT-Speaker"))
        let amb = cc.run(["output", "volume", "e", "30"])
        XCTAssertEqual(amb.code, .ambiguousTarget)
        XCTAssertEqual(amb.json["candidates"]?.array?.count, 3)
        XCTAssertEqual(cc.run(["output", "volume", "BuiltInSpeakers", "30"]).code, .ok)
        XCTAssertEqual(cc.run(["output", "mute", "nothing"]).code, .notFound)
    }

    func testMuteAppsInputAndBrightness() {
        XCTAssertEqual(cc.run(["mute"]).json["muted"]?.bool, true)
        XCTAssertTrue(state.sound.masterMuted)
        XCTAssertEqual(cc.run(["mute", "off"]).json["muted"]?.bool, false)
        XCTAssertEqual(cc.run(["app", "volume", "com.example.NotRunning", "20"]).code, .ok)
        XCTAssertEqual(state.sound.settings.apps["com.example.NotRunning"]?.volume ?? 0, 0.2, accuracy: 0.001)
        XCTAssertEqual(cc.run(["input", "select", "USB"]).code, .ok)
        XCTAssertEqual(state.sound.defaultInput, "USB-Mic")
        XCTAssertEqual(cc.run(["brightness", "display", "dell", "30"]).code, .ok)
        XCTAssertEqual(state.display.level("DELL"), 0.3, accuracy: 0.001)
        state.display.edit("BUILTIN") { $0.upscale = true }
        _ = cc.run(["brightness", "display", "built-in", "+50"])
        XCTAssertLessThanOrEqual(state.display.level("BUILTIN"), 1, "outside controls stop at 100%")
    }

    func testPresetStatusAndProtocol() {
        let p = state.presets.save(name: "Desk")
        state.sound.toggle("BT-Speaker")
        XCTAssertEqual(cc.run(["preset", "desk"]).code, .ok)
        XCTAssertEqual(state.sound.activeGroup, ["BuiltInSpeakers"])
        let st = cc.run(["status"])
        XCTAssertEqual(st.json["presets"]?.array?.first?["id"]?.string, p.id.uuidString)
        XCTAssertTrue(st.text.contains("Volume"))
        var old = CommandRequest(["status"]); old.protocolVersion = 0
        XCTAssertEqual(cc.run(old).code, .protocolMismatch)
        XCTAssertEqual(cc.run(["fly"]).code, .invalidArguments)
    }

    func testJSONRoundTrip() throws {
        let r = cc.run(["status"])
        let data = try JSONEncoder().encode(r)
        XCTAssertEqual(try JSONDecoder().decode(CommandResult.self, from: data), r)
    }
}

@MainActor
final class LocalControlTests: XCTestCase {
    func testRequestAndWatchOverTheSocket() throws {
        let defaults = UserDefaults(suiteName: "test-\(UUID())")!
        let sound = SoundModel(system: FakeAudioSystem(), engine: FakeSoundEngine(), resolver: FakeAppResolver(), defaults: defaults,
                               permission: { .granted }, ownBundleID: "me")
        let state = AppState(sound: sound, display: DisplayModel(system: FakeDisplaySystem(), defaults: defaults), media: FakeMediaController(), defaults: defaults)
        let path = "/tmp/gsd-test-\(getpid()).sock"
        let server = LocalControlServer(center: CommandCenter(state: state), state: state, path: path)
        XCTAssertTrue(server.start())
        defer { server.stop() }
        var attrs = try FileManager.default.attributesOfItem(atPath: path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        var result: CommandResult?
        DispatchQueue.global().async { result = try? LocalControlClient.request(CommandRequest(["volume", "30"]), path: path) }
        let until = Date().addingTimeInterval(3)
        while result == nil && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(result?.code, .ok)
        XCTAssertEqual(sound.masterVolume, 0.3, accuracy: 0.001)

        // watch: a snapshot at once, then one after a change
        var lines: [Data] = []
        let lock = NSLock()
        DispatchQueue.global().async {
            guard let fd = try? LocalControlClient.connect(path), LocalControlClient.send(CommandRequest(["watch"]), fd: fd) else { return }
            var buf = Data()
            for _ in 0..<2 { if let l = LocalControlClient.readLine(fd: fd, buffer: &buf) { lock.lock(); lines.append(l); lock.unlock() } }
            close(fd)
        }
        let t1 = Date().addingTimeInterval(2)
        while (lock.withLock { lines.count }) < 1 && Date() < t1 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        sound.setMasterVolume(0.8)
        let t2 = Date().addingTimeInterval(3)
        while (lock.withLock { lines.count }) < 2 && Date() < t2 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(lines.count, 2)
        let last = try JSONDecoder().decode(JSON.self, from: lines[1])
        XCTAssertEqual(last["volume"]?.number, 80)

        server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        attrs = [:]
    }
}

@MainActor
final class MIDITests: XCTestCase {
    var state: AppState!
    var midi: MIDIModel!

    override func setUp() async throws {
        let defaults = UserDefaults(suiteName: "test-\(UUID())")!
        let sound = SoundModel(system: FakeAudioSystem(), engine: FakeSoundEngine(), resolver: FakeAppResolver(), defaults: defaults,
                               permission: { .granted }, ownBundleID: "me")
        state = AppState(sound: sound, display: DisplayModel(system: FakeDisplaySystem(), defaults: defaults), media: FakeMediaController(), defaults: defaults)
        midi = MIDIModel(center: CommandCenter(state: state))
        midi.prefs.enabled = true
    }

    let fader = MIDIControlKey(.cc, channel: 0, number: 0)
    func cc(_ n: UInt8, _ v: UInt8, dev: String = "nanoKONTROL2") { midi.handle(device: dev, status: 0xB0, data1: n, data2: v) }

    func testNothingHappensUntilEnabledAndAssigned() {
        midi.prefs.enabled = false
        midi.bind("nanoKONTROL2", fader, MIDIBinding(target: .masterVolume))
        cc(0, 127)
        XCTAssertEqual(state.sound.masterVolume, 0.5, accuracy: 0.001)
        midi.prefs.enabled = true
        cc(1, 127)
        XCTAssertEqual(state.sound.masterVolume, 0.5, accuracy: 0.001, "unassigned")
        XCTAssertEqual(midi.settings("nanoKONTROL2").template, "Korg nanoKONTROL2")
    }

    func testPickupWaitsForTheFaderToReachTheLevel() {
        midi.bind("nanoKONTROL2", fader, MIDIBinding(target: .masterVolume))
        cc(0, 120)
        XCTAssertEqual(state.sound.masterVolume, 0.5, accuracy: 0.001, "far from 50%: ignored")
        cc(0, 60)   // passes over 50% between messages
        XCTAssertEqual(Double(state.sound.masterVolume), 60.0 / 127, accuracy: 0.01)
        cc(0, 20)
        XCTAssertEqual(Double(state.sound.masterVolume), 20.0 / 127, accuracy: 0.01)
    }

    func testImmediateTakeoverAndRelativeKnobs() {
        midi.prefs.takeover = .immediate
        midi.bind("nanoKONTROL2", fader, MIDIBinding(target: .masterVolume))
        cc(0, 127)
        XCTAssertEqual(state.sound.masterVolume, 1, accuracy: 0.001)
        midi.bind("nanoKONTROL2", MIDIControlKey(.cc, channel: 0, number: 16), MIDIBinding(target: .brightness, relative: true))
        state.display.prefs.group = ["DELL"]
        let before = state.display.groupLevel
        cc(16, 1); cc(16, 1)
        XCTAssertEqual(state.display.groupLevel, min(1, before + 0.04), accuracy: 0.001)
        cc(16, 127)
        XCTAssertEqual(state.display.groupLevel, min(1, before + 0.04) - 0.02, accuracy: 0.001)
    }

    func testLearnButtonsAndSeveralApps() {
        midi.startLearn("Pad")
        midi.handle(device: "Pad", status: 0x99, data1: 40, data2: 100)
        let k = midi.learned!
        XCTAssertEqual(k, MIDIControlKey(.note, channel: 9, number: 40))
        XCTAssertNil(midi.learning)
        midi.bind("Pad", k, MIDIBinding(target: .muteApps(["a.one", "a.two"])))
        midi.handle(device: "Pad", status: 0x99, data1: 40, data2: 100)
        XCTAssertEqual(state.sound.settings.apps["a.one"]?.muted, true)
        XCTAssertEqual(state.sound.settings.apps["a.two"]?.muted, true)
        midi.handle(device: "Pad", status: 0x89, data1: 40, data2: 0)  // note off does nothing
        midi.handle(device: "Pad", status: 0x99, data1: 40, data2: 90)
        XCTAssertEqual(state.sound.settings.apps["a.one"]?.muted, false)
        XCTAssertTrue(midi.controls("Pad").contains { $0.key == k })
    }

    func testFocusAppFollowsTheFrontApp() {
        midi.prefs.takeover = .immediate
        var front = "com.apple.Safari"
        midi.frontApp = { front }
        midi.bind("nanoKONTROL2", fader, MIDIBinding(target: .focusApp))
        cc(0, 0)
        XCTAssertEqual(state.sound.settings.apps["com.apple.Safari"]?.volume, 0)
        front = "com.apple.Music"
        cc(0, 127)
        XCTAssertEqual(state.sound.settings.apps["com.apple.Music"]?.volume, 1)
        XCTAssertEqual(state.sound.settings.apps["com.apple.Safari"]?.volume, 0)
    }

    func testShortcutActionsRoundTrip() {
        let a = ControlAction(.appMute, "com.apple.Music")
        XCTAssertEqual(ControlAction(id: a.id), a)
        let cc = CommandCenter(state: state)
        XCTAssertEqual(cc.perform(ControlAction(.volumeUp)), "volume")
        XCTAssertEqual(state.sound.masterVolume, 0.5625, accuracy: 0.001)
        XCTAssertNil(cc.perform(ControlAction(.frontMute)), "no app is playing")
    }
}

@MainActor
final class MoreCommandTests: XCTestCase {
    func testVirtualDisplaysAndShortcutsFromTheCommandLine() {
        let defaults = UserDefaults(suiteName: "test-\(UUID())")!
        let sound = SoundModel(system: FakeAudioSystem(), engine: FakeSoundEngine(), resolver: FakeAppResolver(), defaults: defaults,
                               permission: { .granted }, ownBundleID: "me")
        let state = AppState(sound: sound, display: DisplayModel(system: FakeDisplaySystem(), defaults: defaults), media: FakeMediaController(), defaults: defaults)
        let cc = CommandCenter(state: state)
        XCTAssertEqual(cc.run(["virtual", "add", "1920x1080"]).code, .ok)
        XCTAssertEqual(state.display.displays.filter(\.isOurVirtual).count, 1)
        XCTAssertEqual(cc.run(["virtual", "remove", "1920"]).code, .ok)
        XCTAssertTrue(state.display.prefs.virtuals.isEmpty)
        XCTAssertEqual(cc.run(["virtual", "add", "big"]).code, .invalidArguments)

        let r = cc.run(["shortcut", "add", "volumeDown", "ctrl+option+down"])
        XCTAssertEqual(r.code, .ok)
        XCTAssertEqual(state.automation.shortcuts.first?.combo, KeyCombo(keyCode: 125, modifiers: 6144, display: "⌃⌥↓"))
        XCTAssertEqual(cc.run(["shortcut", "add", "volumeDown", "k"]).code, .invalidArguments, "a plain letter would take over typing")
        XCTAssertEqual(cc.run(["shortcut", "add", "appMute", "f13"]).code, .invalidArguments, "needs an app")
        XCTAssertEqual(cc.run(["shortcut", "remove", "volumeDown"]).code, .ok)
        XCTAssertTrue(state.automation.shortcuts.isEmpty)
    }

    func testMIDIFromTheCommandLine() {
        let defaults = UserDefaults(suiteName: "test-\(UUID())")!
        let sound = SoundModel(system: FakeAudioSystem(), engine: FakeSoundEngine(), resolver: FakeAppResolver(), defaults: defaults,
                               permission: { .granted }, ownBundleID: "me")
        let state = AppState(sound: sound, display: DisplayModel(system: FakeDisplaySystem(), defaults: defaults), media: FakeMediaController(), defaults: defaults)
        let cc = CommandCenter(state: state)
        XCTAssertEqual(cc.run(["midi", "on"]).code, .ok)
        XCTAssertTrue(state.automation.midi.enabled)
        XCTAssertEqual(cc.run(["midi", "bind", "Pad", "cc:1:7", "volume"]).code, .ok)
        XCTAssertEqual(state.automation.midi.devices["Pad"]?.bindings[MIDIControlKey(.cc, channel: 0, number: 7).id]?.target, .masterVolume)
        XCTAssertTrue(cc.run(["midi", "status"]).text.contains("cc:1:7 → "), "shown with channels 1…16, as typed")
        XCTAssertEqual(cc.run(["midi", "bind", "Pad", "note:10:36", "app:com.apple.Music,com.spotify.client", "relative"]).code, .ok)
        XCTAssertEqual(cc.run(["midi", "bind", "Pad", "cc:0:7", "volume"]).code, .invalidArguments, "channel 0 doesn't exist")
        XCTAssertEqual(cc.run(["midi", "bind", "Pad", "cc:1:7", "loudness"]).code, .invalidArguments)
        XCTAssertEqual(cc.run(["midi", "unbind", "Pad", "cc:1:7"]).code, .ok)
        XCTAssertEqual(cc.run(["midi", "unbind", "Pad", "cc:1:7"]).code, .notFound)
        XCTAssertEqual(cc.run(CommandRequest(["midi", "off"], dryRun: true)).code, .ok)
        XCTAssertTrue(state.automation.midi.enabled, "a dry run changes nothing")
    }
}
