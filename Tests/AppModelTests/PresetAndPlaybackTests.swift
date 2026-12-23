import XCTest
import SoundCore
import DisplayCore
@testable import AppModel

@MainActor
final class PresetTests: XCTestCase {
    var sys: FakeAudioSystem!
    var disp: FakeDisplaySystem!
    var state: AppState!

    override func setUp() async throws {
        sys = FakeAudioSystem()
        disp = FakeDisplaySystem()
        let defaults = UserDefaults(suiteName: "test-\(UUID())")!
        let sound = SoundModel(system: sys, engine: FakeSoundEngine(), resolver: FakeAppResolver(), defaults: defaults,
                               permission: { .granted }, ownBundleID: "me")
        state = AppState(sound: sound, display: DisplayModel(system: disp, defaults: defaults), media: FakeMediaController(), defaults: defaults)
    }

    func testSaveAndApplyRestoresTheScene() {
        let s = state.sound, p = state.presets
        s.toggle("BT-Speaker")
        s.setVolume("BT-Speaker", 0.3)
        s.edit("BT-Speaker") { $0.delayMs = 40; $0.role = 2 }
        s.setAppVolume("com.apple.Music", 0.5)
        state.display.setLevel("DELL", 0.25)
        let movie = p.save(name: "Movie Night")
        XCTAssertEqual(p.currentID, movie.id)

        s.selectOnly("BuiltInHeadphones")
        s.setAppVolume("com.apple.Music", 1)
        s.setAppVolume("com.apple.Safari", 0.2)
        state.display.setLevel("DELL", 0.9)
        XCTAssertNil(p.currentID, "the scene no longer matches")

        let r = p.apply(movie.id)
        XCTAssertEqual(r?.isPartial, false)
        XCTAssertEqual(s.activeGroup, ["BuiltInSpeakers", "BT-Speaker"])
        XCTAssertEqual(s.volume("BT-Speaker")!, 0.3, accuracy: 0.001)
        XCTAssertEqual(s.deviceSettings("BT-Speaker").delayMs, 40)
        XCTAssertEqual(s.settings.apps["com.apple.Music"]?.volume, 0.5)
        XCTAssertNil(s.settings.apps["com.apple.Safari"].flatMap { $0.isCustom ? $0 : nil }, "apps not in the preset go back to normal")
        XCTAssertEqual(state.display.level("DELL"), 0.25, accuracy: 0.001)
        XCTAssertEqual(p.currentID, movie.id)
    }

    func testMissingMembersAreReportedAndRejoinLater() {
        let s = state.sound, p = state.presets
        s.toggle("BT-Speaker")
        let party = p.save(name: "Party")
        s.selectOnly("BuiltInSpeakers")
        sys.unplug("BT-Speaker")
        let r = p.apply(party.id)
        XCTAssertEqual(r?.missingOutputs, ["BT-Speaker"])
        XCTAssertEqual(s.activeGroup, ["BuiltInSpeakers"])
        sys.plug(FakeAudioSystem.sample.first { $0.uid == "BT-Speaker" }!)
        XCTAssertEqual(s.activeGroup, ["BuiltInSpeakers", "BT-Speaker"])
    }

    func testAPresetWithNothingConnectedCantBeApplied() {
        let p = state.presets
        p.edit(p.save(name: "Desk").id) { $0.outputs = ["Gone"]; $0.displayGroup = ["GONE"] }
        let desk = p.presets[0]
        XCTAssertFalse(p.canApply(desk))
        XCTAssertNil(p.apply(desk.id))
    }

    func testEditingCanBeUndone() {
        let p = state.presets
        let a = p.save(name: "A")
        p.rename(a.id, "Alpha")
        p.removeOutput(a.id, "BuiltInSpeakers")
        XCTAssertEqual(p.presets[0].outputs, [])
        p.undo()
        XCTAssertEqual(p.presets[0].outputs, ["BuiltInSpeakers"])
        p.undo()
        XCTAssertEqual(p.presets[0].name, "A")
        XCTAssertFalse(p.canUndo)
    }

    func testFindByNameAndToggle() {
        let p = state.presets, s = state.sound
        let a = p.save(name: "Desk")
        s.toggle("BT-Speaker")
        let b = p.save(name: "Desk and Kitchen")
        XCTAssertEqual(p.find("desk").map(\.id), [a.id], "an exact name wins")
        XCTAssertEqual(p.find("kitchen").map(\.id), [b.id])
        p.toggle(a.id, b.id)
        XCTAssertEqual(p.currentID, a.id)
        p.toggle(a.id, b.id)
        XCTAssertEqual(p.currentID, b.id)
    }
}

@MainActor
final class PlaybackTests: XCTestCase {
    var sys: FakeAudioSystem!
    var media: FakeMediaController!
    var model: PlaybackModel!
    var sound: SoundModel!

    override func setUp() async throws {
        sys = FakeAudioSystem()
        media = FakeMediaController(NowPlaying(player: .spotify, title: "Song", artist: "Band", isPlaying: true, position: 10, duration: 200))
        let defaults = UserDefaults(suiteName: "test-\(UUID())")!
        sound = SoundModel(system: sys, engine: FakeSoundEngine(), resolver: FakeAppResolver([
            1: AppIdentity(bundleID: "com.spotify.client", name: "Spotify", pid: 1),
            2: AppIdentity(bundleID: "us.zoom.xos", name: "zoom.us", pid: 2),
        ]), defaults: defaults, permission: { .granted }, ownBundleID: "me")
        model = PlaybackModel(sound: sound, media: media, defaults: defaults)
    }

    func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

    func testCommandsGoToThePlayerOrTheMediaKeys() {
        model.refresh()
        model.command(.next)
        XCTAssertEqual(media.log.last, "next Spotify")
        media.current = nil
        model.refresh()
        model.command(.playPause)
        XCTAssertEqual(media.log.last, "key play-pause")
    }

    func testStepsAsideForACallAndComesBack() {
        model.prefs.stepAside = true
        sys.setProcesses([AudioProcess(pid: 1, bundleID: "com.spotify.client", isPlaying: true),
                          AudioProcess(pid: 2, bundleID: "us.zoom.xos", isPlaying: true)])
        wait(1.4)
        XCTAssertEqual(media.current?.isPlaying, false)
        XCTAssertEqual(media.volumes[.spotify], 0)
        sys.setProcesses([AudioProcess(pid: 1, bundleID: "com.spotify.client", isPlaying: false)])
        wait(PlaybackModel.resumeDelay + 2)
        XCTAssertEqual(media.current?.isPlaying, true)
        XCTAssertEqual(media.volumes[.spotify], 80)
    }

    func testSleepTimerFadesOutThenMutesKeepingLevels() {
        model.prefs.sleepFade = 0.4
        sound.setVolume("BuiltInSpeakers", 0.6)
        model.startSleep(minutes: 30)
        XCTAssertEqual(model.sleepRemaining()!, 1800, accuracy: 2)
        model.sleepNow()
        XCTAssertNil(model.sleepEnd)
        wait(0.8)
        XCTAssertTrue(sound.masterMuted)
        XCTAssertEqual(sound.volume("BuiltInSpeakers")!, 0.6, accuracy: 0.001)
        XCTAssertEqual(media.current?.isPlaying, false)
    }
}

@MainActor
final class InputMixTests: XCTestCase {
    func make(permission: AudioCapturePermission.State = .granted) -> (InputMixModel, FakeInputMix, FakeAudioSystem) {
        let sys = FakeAudioSystem()
        sys.processes = [AudioProcess(pid: 5, bundleID: "us.zoom.xos", isPlaying: true)]
        let sound = SoundModel(system: sys, engine: FakeSoundEngine(), resolver: FakeAppResolver([5: AppIdentity(bundleID: "us.zoom.xos", name: "zoom.us", pid: 5)]),
                               defaults: UserDefaults(suiteName: "t-\(UUID())")!, permission: { permission }, ownBundleID: "me")
        let eng = FakeInputMix()
        return (InputMixModel(sound: sound, engine: eng, defaults: UserDefaults(suiteName: "t-\(UUID())")!, permission: { permission }), eng, sys)
    }

    func testStartsWithTickedSourcesAndPushesLevelChanges() {
        let (m, eng, _) = make()
        XCTAssertFalse(m.canStart)
        XCTAssertFalse(m.start())
        m.toggleApp("us.zoom.xos")
        m.toggleMic("USB-Mic")
        XCTAssertTrue(m.start())
        XCTAssertEqual(eng.plans.last?.appPIDs, [5])
        XCTAssertEqual(eng.plans.last?.mics, ["USB-Mic"])
        m.prefs.micGains["USB-Mic"] = 0.5
        XCTAssertEqual(eng.plans.last?.micGains["USB-Mic"], 0.5)
        m.stop()
        XCTAssertFalse(eng.isRunning)
        XCTAssertEqual(m.prefs.apps, ["us.zoom.xos"], "ticks are kept")
    }

    func testAppsNeedThePermissionMicsDont() {
        let (m, _, _) = make(permission: .denied)
        m.toggleApp("us.zoom.xos")
        XCTAssertFalse(m.start())
        XCTAssertNotNil(m.problem)
        m.toggleApp("us.zoom.xos")
        m.toggleMic("BuiltInMic")
        XCTAssertTrue(m.start())
    }

    func testSetupsSaveAndLoad() {
        let (m, _, _) = make()
        m.toggleMic("BuiltInMic")
        m.saveSetup("Podcast")
        m.toggleMic("BuiltInMic"); m.toggleMic("USB-Mic")
        m.loadSetup("Podcast")
        XCTAssertEqual(m.prefs.mics, ["BuiltInMic"])
        XCTAssertFalse(m.availableMics.contains { $0.isOurs })
    }
}
