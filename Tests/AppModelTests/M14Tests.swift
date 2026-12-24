import XCTest
import CoreGraphics
import DisplayCore
import SoundCore
@testable import AppModel

/// A clock tests move by hand: scheduled work runs in time order as it is passed.
final class ManualClock {
    var now = Date(timeIntervalSince1970: 1_000_000)
    private var items: [(at: Date, seq: Int, item: ScheduledWork, run: @MainActor () -> Void)] = []
    private var seq = 0

    var scheduler: DisplayScheduler {
        DisplayScheduler(now: { [unowned self] in self.now }) { [unowned self] seconds, work in
            let item = ScheduledWork()
            self.seq += 1
            self.items.append((self.now.addingTimeInterval(seconds), self.seq, item, work))
            return item
        }
    }

    @MainActor func advance(_ seconds: TimeInterval) {
        let end = now.addingTimeInterval(seconds)
        while let next = items.filter({ !$0.item.isCancelled && $0.at <= end }).min(by: { ($0.at, $0.seq) < ($1.at, $1.seq) }) {
            items.removeAll { $0.seq == next.seq }
            now = next.at
            next.run()
        }
        now = end
    }
}

@MainActor
final class M14Tests: XCTestCase {
    var sys: FakeDisplaySystem!
    var defaults: UserDefaults!
    var clock: ManualClock!

    func make(_ system: FakeDisplaySystem? = nil) -> DisplayModel {
        sys = system ?? FakeDisplaySystem()
        if defaults == nil { defaults = UserDefaults(suiteName: "m14-\(UUID())")! }
        if clock == nil { clock = ManualClock() }
        return DisplayModel(system: sys, defaults: defaults, scheduler: clock.scheduler)
    }

    func offDell() -> Int { sys.off.firstIndex { $0.uuid == "DELL" }! }
    let fourK = FakeDisplaySystem.dellModes[1]
    let qhd = FakeDisplaySystem.dellModes[0]

    // MARK: F-14 adjustment method

    func testTogetherMovesTheWholeGroupAndIndividuallyTheSelectedDisplayUnderThePointer() {
        let m = make()
        m.setLevel("BUILTIN", 0.5); m.setLevel("DELL", 0.5); m.setLevel("TV", 0.5)
        m.nudgeKeys(up: true)
        XCTAssertEqual(m.level("BUILTIN"), 0.5625, accuracy: 0.001)
        XCTAssertEqual(m.level("TV"), 0.5625, accuracy: 0.001)

        m.prefs.adjustment = .individually
        m.pointerDisplay = { 2 }
        XCTAssertEqual(m.keyTargets, ["DELL"])
        m.nudgeKeys(up: false)
        XCTAssertEqual(m.level("DELL"), 0.5, accuracy: 0.001)
        XCTAssertEqual(m.level("BUILTIN"), 0.5625, accuracy: 0.001, "the others stay")
        XCTAssertEqual(m.keysLevel, 0.5, accuracy: 0.001)

        // The pointer on a display left out of the group: the main display (selected) instead; never the left-out one.
        m.toggleGroup("TV")
        m.pointerDisplay = { 3 }
        XCTAssertEqual(m.keyTargets, ["BUILTIN"])
        // Main not selected either: the first selected display in the panel's order.
        m.toggleGroup("BUILTIN")
        XCTAssertEqual(m.keyTargets, ["DELL"])
        m.pointerDisplay = { nil }
        XCTAssertEqual(m.keyTargets, ["DELL"])
    }

    func testKeysControllersAndTheCommandLineFollowTheMethod() {
        let m = make()
        let state = AppState(sound: SoundModel(system: FakeAudioSystem(), engine: FakeSoundEngine(), resolver: FakeAppResolver([:]),
                                               defaults: defaults, permission: { .granted }, ownBundleID: "test"),
                             display: m, media: FakeMediaController(), defaults: defaults)
        let center = CommandCenter(state: state)
        m.setLevel("BUILTIN", 0.5); m.setLevel("DELL", 0.5)
        XCTAssertEqual(center.run(["brightness", "method", "individually"]).code, .ok)
        XCTAssertEqual(m.prefs.adjustment, .individually)
        m.pointerDisplay = { 2 }
        XCTAssertEqual(center.perform(ControlAction(.brightnessUp)), "brightness")
        XCTAssertEqual(m.level("DELL"), 0.5625, accuracy: 0.001)
        XCTAssertEqual(m.level("BUILTIN"), 0.5, accuracy: 0.001)
        m.setKeysLevel(1.7)
        XCTAssertEqual(m.level("DELL"), 1, "controllers stop at 100%")
        // Scripts don't depend on the pointer: `brightness 30` moves the group.
        XCTAssertEqual(center.run(["brightness", "30"]).code, .ok)
        XCTAssertLessThan(m.level("BUILTIN"), 0.5)
        XCTAssertLessThan(m.level("DELL"), 1)
        XCTAssertLessThan(m.level("TV"), 1)
        XCTAssertTrue(center.run(["status"]).text.contains("one display at a time"))
        XCTAssertEqual(center.run(["brightness", "method", "sideways"]).code, .invalidArguments)
        XCTAssertEqual(center.run(["brightness", "method", "together"]).code, .ok)
        XCTAssertEqual(m.prefs.adjustment, .together)
    }

    func testOlderDisplaySettingsDecodeWithTogether() throws {
        let old = #"{"enabled":true,"displays":{},"group":["BUILTIN"],"followBuiltIn":false,"extraDim":true,"technique":"gamma","step":0.0625,"virtuals":[],"order":[]}"#
        let p = try JSONDecoder().decode(DisplayPrefs.self, from: Data(old.utf8))
        XCTAssertEqual(p.adjustment, .together)
        XCTAssertEqual(p.group, ["BUILTIN"])
    }

    // MARK: F-15 restoring

    func testTurnedOffDisplayComesBackWithModePlaceBrightnessAndGroup() {
        let m = make()
        m.setLevel("DELL", 0.4)
        m.toggleGroup("TV"); m.toggleGroup("BUILTIN")
        XCTAssertEqual(m.activeGroup, ["DELL"])
        XCTAssertTrue(m.disconnect("DELL"))
        XCTAssertNil(m.display("DELL"))
        XCTAssertFalse(m.isInGroup("DELL"), "the group falls back to the others while it's off")
        // While off, the monitor forgets: another mode, another place, its own brightness.
        let i = offDell()
        sys.off[i].currentMode = fourK
        sys.off[i].bounds = CGRect(x: 0, y: 982, width: 3840, height: 2160)
        sys.hardware[2] = 0.9
        XCTAssertTrue(m.reconnect("DELL"))
        let d = m.display("DELL")!
        XCTAssertEqual(d.currentMode, qhd)
        XCTAssertEqual(d.bounds.origin, CGPoint(x: 1512, y: 0))
        XCTAssertEqual(sys.hardware[2]!, (0.4 - 0.15) / 0.85, accuracy: 0.001)
        XCTAssertEqual(m.level("DELL"), 0.4, accuracy: 0.001)
        XCTAssertTrue(m.isInGroup("DELL"))
        XCTAssertTrue(m.recoveryIssues.isEmpty)
        XCTAssertTrue(m.restoring.isEmpty)
    }

    func testFailuresBecomeIssuesWithRetryAndKeepCurrentMode() {
        let m = make()
        XCTAssertTrue(m.disconnect("DELL"))
        let i = offDell()
        sys.off[i].modes = [fourK]           // its old mode is no longer offered
        sys.off[i].currentMode = fourK
        sys.off[i].bounds.size = CGSize(width: 3840, height: 2160)
        sys.refuse = ["brightness"]
        XCTAssertTrue(m.reconnect("DELL"))
        XCTAssertEqual(m.recoverySummary, "1 / 3 displays need attention")
        let problems = m.recoveryIssues["DELL"]!.problems
        XCTAssertEqual(problems.count, 2)
        XCTAssertTrue(problems.contains(.modeGone("2560 × 1440 HiDPI at 60 Hz")))
        XCTAssertTrue(problems.contains(.brightness))
        XCTAssertTrue(problems[0].text.contains("2560 × 1440"))

        // Retry once the display offers the mode again and brightness works.
        sys.refuse = []
        sys.list[sys.list.firstIndex { $0.uuid == "DELL" }!].modes = FakeDisplaySystem.dellModes
        m.refresh()
        m.retryRestore("DELL")
        XCTAssertNil(m.recoverySummary)
        XCTAssertEqual(m.display("DELL")?.currentMode, qhd)

        // Keep Current Mode stops trying, also at the next reconnect.
        m.setLevel("DELL", 0.5)
        XCTAssertTrue(m.disconnect("DELL"))
        sys.off[offDell()].modes = [fourK]; sys.off[offDell()].currentMode = fourK
        XCTAssertTrue(m.reconnect("DELL"))
        XCTAssertNotNil(m.recoveryIssues["DELL"])
        m.keepCurrent("DELL")
        XCTAssertNil(m.recoverySummary)
        let modesBefore = sys.log.filter { $0.hasPrefix("mode 2") }.count
        sys.unplug(2)
        var back = FakeDisplaySystem.sample[1]; back.modes = FakeDisplaySystem.dellModes; back.currentMode = fourK
        sys.plug(back)
        XCTAssertEqual(m.display("DELL")?.currentMode, fourK, "kept")
        XCTAssertEqual(sys.log.filter { $0.hasPrefix("mode 2") }.count, modesBefore)
        XCTAssertNil(m.recoveryIssues["DELL"])
        // After that one reconnect, restoring is back on: it now holds the kept mode.
        sys.unplug(2)
        back.currentMode = qhd
        sys.plug(back)
        XCTAssertEqual(m.display("DELL")?.currentMode, fourK)
    }

    func testPlaceIsKeptWhenItNoLongerFits() {
        let m = make()
        XCTAssertTrue(m.disconnect("DELL"))
        sys.off[offDell()].bounds.origin = CGPoint(x: 0, y: 982)
        // The TV now sits where the Dell was.
        sys.list[sys.list.firstIndex { $0.uuid == "TV" }!].bounds.origin = CGPoint(x: 1512, y: 0)
        XCTAssertTrue(m.reconnect("DELL"))
        XCTAssertEqual(m.display("DELL")?.bounds.origin, CGPoint(x: 0, y: 982))
        XCTAssertEqual(m.recoveryIssues["DELL"]?.problems, [.positionKept])
        XCTAssertTrue(RecoveryProblem.positionKept.text.contains("kept"))
    }

    func testModeControlsAreLockedWhileARestoreRuns() {
        let m = make()
        XCTAssertTrue(m.disconnect("DELL"))
        sys.off[offDell()].currentMode = fourK
        sys.stall = ["mode"]
        XCTAssertTrue(m.reconnect("DELL"))
        XCTAssertTrue(m.restoring.contains("DELL"))
        XCTAssertEqual(m.modeLock("DELL"), "Restoring this display's settings…")
        m.setMode("DELL", qhd)
        XCTAssertNil(m.pendingMode, "refused while restoring")
        XCTAssertFalse(m.disconnect("DELL"))
        XCTAssertNotNil(m.displayMessage)
        sys.settle()
        XCTAssertTrue(m.restoring.isEmpty)
        XCTAssertNil(m.modeLock("DELL"))
        XCTAssertEqual(m.display("DELL")?.currentMode, qhd)
        XCTAssertTrue(m.recoveryIssues.isEmpty)
    }

    func testADisplayThatDropsOutDuringAModeTrialGetsItsOldModeBack() {
        let m = make()
        m.setMode("DELL", fourK)
        XCTAssertNotNil(m.pendingMode)
        sys.unplug(2)
        XCTAssertNil(m.pendingMode)
        var back = FakeDisplaySystem.sample[1]; back.currentMode = fourK
        sys.plug(back)
        XCTAssertEqual(m.display("DELL")?.currentMode, qhd)
        XCTAssertTrue(m.recoveryIssues.isEmpty)
    }

    func testRestoresDueAtLaunchAfterACrashMidTrialOrAQuitWithADisplayOff() {
        let m = make()
        m.setMode("DELL", fourK)
        // The app dies mid-trial: the next launch puts the old mode back.
        sys.onChange = nil
        let again = make(sys)
        XCTAssertEqual(again.display("DELL")?.currentMode, qhd)
        XCTAssertNil(again.pendingMode)

        // Quit with the Dell turned off: macOS turns it back on (on another mode), the next launch restores it.
        again.setLevel("DELL", 0.3)
        XCTAssertTrue(again.disconnect("DELL"))
        again.shutdown()
        sys.onChange = nil
        sys.off[offDell()].currentMode = fourK
        sys.hardware[2] = 1
        XCTAssertTrue(sys.reconnect(uuid: "DELL"))
        let third = make(sys)
        XCTAssertEqual(third.display("DELL")?.currentMode, qhd)
        XCTAssertEqual(sys.hardware[2]!, (0.3 - 0.15) / 0.85, accuracy: 0.001)
        XCTAssertTrue(third.recoveryIssues.isEmpty)
    }

    func testAFailedGoingBackIsAnIssue() {
        let m = make()
        m.setMode("DELL", fourK)
        sys.refuse = ["mode"]
        m.revertMode()
        XCTAssertEqual(m.recoveryIssues["DELL"]?.problems, [.mode("2560 × 1440 HiDPI at 60 Hz")])
        sys.refuse = []
        m.retryRestore("DELL")
        XCTAssertEqual(m.display("DELL")?.currentMode, qhd)
        XCTAssertTrue(m.recoveryIssues.isEmpty)
    }

    func testOnlyOneModeTrialAtATime() {
        let m = make()
        m.setMode("DELL", fourK)
        m.setMode("BUILTIN", FakeDisplaySystem.sampleModes[1])
        XCTAssertEqual(m.pendingMode?.uuid, "DELL")
        XCTAssertNotNil(m.displayMessage)
        clock.advance(15)
        XCTAssertNil(m.pendingMode)
        XCTAssertEqual(m.display("DELL")?.currentMode, qhd, "went back by itself after 15 s")
    }

    func testDisplayGainingHardwareControlGetsItsSavedLevel() {
        let m = make()
        m.setLevel("DELL", 0.4)
        let i = sys.list.firstIndex { $0.uuid == "DELL" }!
        sys.list[i].control = .software
        sys.onChange?()
        XCTAssertEqual(sys.dims[2]!, 0.4, accuracy: 0.001)
        sys.list[i].control = .ddc
        sys.hardware[2] = 0.9
        sys.onChange?()
        XCTAssertEqual(sys.hardware[2]!, (0.4 - 0.15) / 0.85, accuracy: 0.001, "the saved level, not the monitor's own")
        XCTAssertEqual(sys.dims[2], 1)
    }

    // MARK: Records (F-15, like O-05)

    func testAnUnreadableRecordIsLeftUntouchedUntilKeepCurrentMode() {
        defaults = UserDefaults(suiteName: "m14-\(UUID())")!
        let garbage = Data("not json".utf8)
        defaults.set(["DELL": garbage], forKey: DisplayRecordStore.key)
        let m = make()
        m.setLevel("BUILTIN", 0.3)
        m.refresh()
        let stored = defaults.dictionary(forKey: DisplayRecordStore.key) as? [String: Data]
        XCTAssertEqual(stored?["DELL"], garbage, "kept byte for byte")
        XCTAssertNotNil(stored?["BUILTIN"], "the others are saved")
        sys.unplug(2); sys.plug(FakeDisplaySystem.sample[1])
        XCTAssertEqual(m.recoveryIssues["DELL"]?.problems, [.unreadable])
        m.keepCurrent("DELL")
        let after = defaults.dictionary(forKey: DisplayRecordStore.key) as? [String: Data]
        XCTAssertNotEqual(after?["DELL"], garbage)
        XCTAssertNotNil(try? JSONDecoder().decode(DisplayRecord.self, from: after!["DELL"]!))
    }

    func testRecordsThatCantBeReadOrSavedAreReportedAndBlockTurningOff() {
        defaults = UserDefaults(suiteName: "m14-\(UUID())")!
        defaults.set("something else", forKey: DisplayRecordStore.key)
        let m = make()
        XCTAssertNotNil(m.recordsProblem)
        XCTAssertTrue(m.recordsBlocked)
        XCTAssertFalse(m.disconnect("DELL"))
        XCTAssertTrue(m.displayMessage!.contains("couldn't be saved"))
        XCTAssertEqual(defaults.string(forKey: DisplayRecordStore.key), "something else", "left untouched")
        m.startRecordsFresh()
        XCTAssertNil(m.recordsProblem)
        XCTAssertNotNil(defaults.dictionary(forKey: DisplayRecordStore.key)?["DELL"])

        m.records.writeOverride = { _ in false }
        m.setLevel("DELL", 0.33)
        XCTAssertFalse(m.disconnect("DELL"))
        XCTAssertTrue(m.recordsProblem!.contains("can't be saved"))
        XCTAssertNotNil(m.display("DELL"), "stays on")
    }

    func testOlderRecordsDecodeWithDefaults() throws {
        let r = try JSONDecoder().decode(DisplayRecord.self, from: Data(#"{"x":10,"y":0}"#.utf8))
        XCTAssertEqual(r.x, 10)
        XCTAssertFalse(r.restorePending)
        XCTAssertNil(r.mode)
    }

    // MARK: Q-27 timeouts

    func testDisplayOperationsTimeOutWithAClearMessage() {
        let m = make()
        sys.stall = ["disconnect"]
        XCTAssertTrue(m.disconnect("DELL"))
        XCTAssertEqual(m.operations["DELL"], .disconnect)
        XCTAssertEqual(m.modeLock("DELL"), "Changing display connection…")
        clock.advance(9.9)
        XCTAssertNil(m.displayMessage)
        clock.advance(0.2)
        XCTAssertEqual(m.displayMessage, "The display operation timed out: “DELL U2723QE” is still on.")
        XCTAssertTrue(m.operations.isEmpty)
        XCTAssertEqual(m.records.records["DELL"]?.restorePending, false)
        sys.settle()   // it went off after all
        m.dismissDisplayMessage()

        sys.stall = ["reconnect"]
        XCTAssertTrue(m.reconnect("DELL"))
        clock.advance(15.1)
        XCTAssertTrue(m.displayMessage!.contains("hasn't come back on"))
        sys.stall = []
        sys.settle()
        XCTAssertNotNil(m.display("DELL"))

        sys.stall = ["mode"]
        m.setMode("DELL", fourK)
        XCTAssertNotNil(m.pendingMode)
        clock.advance(10.1)
        XCTAssertTrue(m.displayMessage!.contains("didn't switch to 3840 × 2160 at 60 Hz"))
        XCTAssertNil(m.pendingMode, "went back")
        XCTAssertEqual(m.display("DELL")?.currentMode, qhd)
    }

    func testARestoreStepThatTimesOutIsAnIssue() {
        let m = make()
        XCTAssertTrue(m.disconnect("DELL"))
        sys.off[offDell()].currentMode = fourK
        sys.stall = ["mode"]
        XCTAssertTrue(m.reconnect("DELL"))
        clock.advance(10.1)
        XCTAssertTrue(m.restoring.isEmpty)
        XCTAssertEqual(m.recoveryIssues["DELL"]?.problems, [.timedOut("2560 × 1440 HiDPI at 60 Hz didn't take effect")])
        XCTAssertTrue(m.recoveryIssues["DELL"]!.problems[0].text.hasPrefix("The display operation timed out"))
    }

    // MARK: Q-20, Q-21 brightness above 100%

    func testWaitingForEDRRetriesThenTimesOutKeepingStandardBrightness() {
        let m = make()
        m.edit("BUILTIN") { $0.upscale = true }
        sys.upscaleReady[1] = .waitingForEDR
        m.setLevel("BUILTIN", 1.5)
        guard case .waitingForEDR(1, _)? = m.upscaleStatus["BUILTIN"] else { return XCTFail("\(String(describing: m.upscaleStatus))") }
        XCTAssertEqual(m.upscaleStatus["BUILTIN"]!.text(now: clock.now), "Waiting for EDR (attempt 1); trying again in about 2 s.")
        clock.advance(2)
        guard case .waitingForEDR(2, _)? = m.upscaleStatus["BUILTIN"] else { return XCTFail() }
        // Ready now: applied, status gone.
        sys.upscaleReady[1] = .ready
        clock.advance(2)
        XCTAssertNil(m.upscaleStatus["BUILTIN"])
        XCTAssertEqual(sys.upscales[1]!, 1.5, accuracy: 0.001)

        // Never ready: gives up after 10 attempts (about 20 s) and keeps 100%.
        m.setLevel("BUILTIN", 1)
        sys.upscaleReady[1] = .waitingForEDR
        m.setLevel("BUILTIN", 1.8)
        clock.advance(17.9)
        guard case .waitingForEDR(9, _)? = m.upscaleStatus["BUILTIN"] else { return XCTFail("\(String(describing: m.upscaleStatus))") }
        clock.advance(2.2)
        XCTAssertEqual(m.upscaleStatus["BUILTIN"], .timedOut)
        XCTAssertEqual(m.level("BUILTIN"), 1)
        XCTAssertEqual(sys.upscales[1], 1)
        XCTAssertTrue(m.upscaleStatus["BUILTIN"]!.text(now: clock.now).contains("Timed out waiting for HDR"))
        // Moving the slider clears it.
        m.setLevel("BUILTIN", 0.9)
        XCTAssertNil(m.upscaleStatus["BUILTIN"])
    }

    func testTemporarilyUnavailableUpscalingIsRetriedAutomatically() {
        let m = make()
        m.edit("BUILTIN") { $0.upscale = true }
        sys.upscaleReady[1] = .unavailable
        m.setLevel("BUILTIN", 1.4)
        XCTAssertEqual(sys.upscales[1], 1, "standard brightness meanwhile")
        XCTAssertEqual(m.level("BUILTIN"), 1.4, accuracy: 0.001, "the wish is kept")
        guard case .unavailable(1, _)? = m.upscaleStatus["BUILTIN"] else { return XCTFail() }
        clock.advance(2)
        guard case .unavailable(2, let at)? = m.upscaleStatus["BUILTIN"] else { return XCTFail() }
        XCTAssertEqual(at.timeIntervalSince(clock.now), 4, accuracy: 0.01)
        clock.advance(4 + 8)
        guard case .unavailable(4, let at4)? = m.upscaleStatus["BUILTIN"] else { return XCTFail() }
        XCTAssertEqual(at4.timeIntervalSince(clock.now), 15, accuracy: 0.01)
        sys.upscaleReady[1] = .ready
        clock.advance(15)
        XCTAssertNil(m.upscaleStatus["BUILTIN"])
        XCTAssertEqual(sys.upscales[1]!, 1.4, accuracy: 0.001)
    }

    // MARK: Commands

    func testDisplayCommandsListRetryAndKeep() {
        let m = make()
        let state = AppState(sound: SoundModel(system: FakeAudioSystem(), engine: FakeSoundEngine(), resolver: FakeAppResolver([:]),
                                               defaults: defaults, permission: { .granted }, ownBundleID: "test"),
                             display: m, media: FakeMediaController(), defaults: defaults)
        let center = CommandCenter(state: state)
        XCTAssertTrue(center.run(["display", "issues"]).text.contains("Every display"))
        XCTAssertTrue(m.disconnect("DELL"))
        sys.refuse = ["brightness"]
        XCTAssertTrue(m.reconnect("DELL"))
        let issues = center.run(["display", "issues"])
        XCTAssertTrue(issues.text.contains("1 / 3 displays need attention"))
        XCTAssertTrue(issues.text.contains("Brightness couldn't be restored."))
        XCTAssertTrue(center.run(["status"]).text.contains("display issues"))
        XCTAssertEqual(center.run(["display", "retry", "DELL"]).code, .unavailable)
        XCTAssertEqual(center.run(CommandRequest(["display", "keep", "DELL"], dryRun: true)).code, .ok)
        XCTAssertNotNil(m.recoveryIssues["DELL"])
        XCTAssertEqual(center.run(["display", "keep", "DELL"]).code, .ok)
        XCTAssertTrue(m.recoveryIssues.isEmpty)
        XCTAssertEqual(center.run(["display", "keep", "DELL"]).code, .notFound)
    }
}
