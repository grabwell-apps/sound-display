import XCTest
import AppKit
import CoreGraphics
import SoundCore
import DisplayCore
@testable import AppModel

/// M15, app-wide: menu bar tidy-up and hidden-icon check (A-26, R-09), listening statistics and icons (A-27), AirPlay
/// suggestion and apps on output rows (L-10, L-11), notifications (N-10), permission news (N-11), Mark Problem Time
/// (O-04), unreadable saved data (O-05), update checks (Q-25) and Settings search (R-10). Fakes only: nothing here
/// touches the Mac's sound, notifications, settings or the network.
@MainActor
final class M15Tests: XCTestCase {
    var sys: FakeAudioSystem!
    var defaults: UserDefaults!
    var notifier: RecordingNotifier!
    var dir: URL!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: "m15-\(UUID())")!
        notifier = RecordingNotifier()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("m15-\(UUID().uuidString)")
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    func makeSound(permission: AudioCapturePermission.State = .granted, devices: [AudioDevice] = FakeAudioSystem.sample) -> SoundModel {
        sys = FakeAudioSystem(devices: devices)
        return SoundModel(system: sys, engine: FakeSoundEngine(), resolver: FakeAppResolver(), defaults: defaults,
                          permission: { permission }, ownBundleID: "me")
    }

    func makeState(_ sound: SoundModel? = nil) -> AppState {
        AppState(sound: sound ?? makeSound(), display: DisplayModel(system: FakeDisplaySystem(), defaults: defaults),
                 media: FakeMediaController(), defaults: defaults, notifier: notifier, diagnosticsDirectory: dir)
    }

    // MARK: O-05 unreadable saved data

    static let futureEffect = #"{"id":"6F0E5C9A-1111-4222-8333-944455556666","effect":{"spatial":{"room":"hall"}},"bypass":false}"#
    static let eqSlot = #"{"id":"6F0E5C9A-1111-4222-8333-000000000001","effect":{"balance":{"_0":0.25}},"bypass":false}"#

    func testAnUnreadableEffectIsSkippedKeptAndWrittenBackInItsPlace() throws {
        let json = #"{"slots":[\#(Self.eqSlot),\#(Self.futureEffect),\#(Self.eqSlot.replacingOccurrences(of: "0001", with: "0002"))],"unitsBypassed":false}"#
        let chain = try JSONDecoder().decode(EffectChain.self, from: Data(json.utf8))
        XCTAssertEqual(chain.slots.count, 2, "the readable effects load")
        XCTAssertEqual(chain.unreadable.count, 1)
        XCTAssertEqual(chain.unreadable[0].index, 1)
        // Written back: the unreadable one is still second, unchanged.
        let again = try JSONSerialization.jsonObject(with: JSONEncoder().encode(chain)) as! [String: Any]
        let slots = again["slots"] as! [[String: Any]]
        XCTAssertEqual(slots.count, 3)
        XCTAssertNotNil((slots[1]["effect"] as? [String: Any])?["spatial"])
        // Editing the readable ones keeps it too.
        var edited = chain
        edited.slots.removeFirst()
        let after = try JSONDecoder().decode(EffectChain.self, from: JSONEncoder().encode(edited))
        XCTAssertEqual(after.slots.count, 1)
        XCTAssertEqual(after.unreadable.count, 1)
        // Not a list at all: kept whole.
        let odd = try JSONDecoder().decode(EffectChain.self, from: Data(#"{"slots":{"v":2}}"#.utf8))
        XCTAssertTrue(odd.slots.isEmpty)
        let oddOut = try JSONSerialization.jsonObject(with: JSONEncoder().encode(odd)) as! [String: Any]
        XCTAssertEqual((oddOut["slots"] as? [String: Any])?["v"] as? Int, 2)
    }

    func testUnreadableEffectsInSavedSoundSettingsSurviveSavesAndAreCounted() throws {
        let chain = #"{"slots":[\#(Self.eqSlot),\#(Self.futureEffect)]}"#
        let sound = #"{"devices":{"BuiltInSpeakers":{"effects":\#(chain)}},"group":["BuiltInSpeakers"]}"#
        defaults.set(Data(sound.utf8), forKey: "Sound")
        let state = makeState(makeSound())
        let m = state.sound
        XCTAssertEqual(m.deviceSettings("BuiltInSpeakers").effects.slots.count, 1)
        XCTAssertEqual(m.unreadableEffectCount, 1)
        XCTAssertFalse(m.settingsBlocked)
        // A change elsewhere saves the settings: the unreadable effect is written back.
        m.toggle("BT-Speaker")
        let saved = String(data: defaults.data(forKey: "Sound")!, encoding: .utf8)!
        XCTAssertTrue(saved.contains("spatial"))
        XCTAssertEqual(state.savedDataIssues.count, 1)
        XCTAssertTrue(state.savedDataIssues[0].text.hasPrefix("1 saved effect couldn't be read"))
        XCTAssertFalse(state.savedDataIssues[0].canStartFresh)
    }

    func testAnUnreadablePresetIsSkippedAndKeptTheOthersLoad() throws {
        let good = #"{"id":"11111111-2222-4333-8444-555555555555","name":"Desk","outputs":["BuiltInSpeakers"]}"#
        let future = #"{"id":"11111111-2222-4333-8444-666666666666","name":"Cinema","layout":"atmos714"}"#
        let notAPreset = #""just text""#
        let good2 = #"{"name":"Kitchen"}"#
        let list = #"{"presets":[\#(good),\#(future),\#(notAPreset),\#(good2)]}"#
        defaults.set(Data(list.utf8), forKey: "Presets")
        let state = makeState()
        let p = state.presets
        XCTAssertEqual(p.presets.map(\.name), ["Desk", "Kitchen"], "a missing field takes its default; a bad one makes the preset unreadable")
        XCTAssertEqual(p.unreadableCount, 2)
        XCTAssertTrue(state.savedDataIssues[0].text.hasPrefix("2 saved presets couldn't be read"))
        // Saving a new preset writes the unreadable ones back in their places.
        p.save(name: "New")
        let saved = try JSONSerialization.jsonObject(with: defaults.data(forKey: "Presets")!) as! [String: Any]
        let arr = saved["presets"] as! [Any]
        XCTAssertEqual(arr.count, 5)
        XCTAssertEqual((arr[1] as? [String: Any])?["layout"] as? String, "atmos714")
        XCTAssertEqual(arr[2] as? String, "just text")
        // Read again: the same two are skipped, three load.
        let again = PresetModel(sound: state.sound, display: state.display, defaults: defaults)
        XCTAssertEqual(again.presets.map(\.name), ["Desk", "Kitchen", "New"])
        XCTAssertEqual(again.unreadableCount, 2)
    }

    func testSavedDataThatCantBeReadAtAllIsLeftUntouchedUntilStartFresh() {
        let junk = Data("{not json".utf8)
        defaults.set(junk, forKey: "Presets")
        defaults.set(junk, forKey: "Sound")
        let state = makeState()
        XCTAssertTrue(state.presets.isBlocked)
        XCTAssertTrue(state.sound.settingsBlocked)
        state.presets.save(name: "Desk")
        state.sound.toggle("BT-Speaker")
        XCTAssertEqual(defaults.data(forKey: "Presets"), junk, "nothing is saved over it")
        XCTAssertEqual(defaults.data(forKey: "Sound"), junk)
        XCTAssertEqual(state.savedDataIssues.filter(\.canStartFresh).count, 2)
        state.startFreshSavedData()
        XCTAssertFalse(state.presets.isBlocked)
        XCTAssertFalse(state.sound.settingsBlocked)
        XCTAssertNotEqual(defaults.data(forKey: "Presets"), junk)
        XCTAssertEqual(PresetModel(sound: state.sound, display: state.display, defaults: defaults).presets.map(\.name), ["Desk"])
        XCTAssertTrue(state.savedDataIssues.isEmpty)
        // Other settings keep the old behaviour (defaults replace what can't be read).
        defaults.set(junk, forKey: "Interface")
        let fresh = makeState()
        fresh.ui.readouts = .percent
        XCTAssertNotEqual(defaults.data(forKey: "Interface"), junk)
    }

    // MARK: A-27 statistics and icons

    func testListeningTimeTogetherPerOutputAndGaps() {
        let sound = makeSound()
        let state = makeState(sound)
        let stats = state.stats
        let t0 = Date(timeIntervalSince1970: 2_000_000)
        stats.tick(now: t0, sound: sound)
        sys.setProcesses([AudioProcess(pid: 1, bundleID: "com.apple.Music", isPlaying: true)])
        stats.tick(now: t0 + 30, sound: sound)
        XCTAssertEqual(stats.stats.listeningSeconds, 30, accuracy: 0.01)
        XCTAssertEqual(stats.stats.togetherSeconds, 0)
        XCTAssertEqual(stats.stats.secondsPerOutput["BuiltInSpeakers"] ?? 0, 30, accuracy: 0.01)
        // Two outputs at once.
        sound.toggle("BT-Speaker")
        stats.tick(now: t0 + 60, sound: sound)
        XCTAssertEqual(stats.stats.togetherSeconds, 30, accuracy: 0.01)
        XCTAssertEqual(stats.stats.secondsPerOutput["BT-Speaker"] ?? 0, 30, accuracy: 0.01)
        // A long gap (sleep) isn't counted.
        stats.tick(now: t0 + 60 + 3600, sound: sound)
        XCTAssertEqual(stats.stats.listeningSeconds, 60, accuracy: 0.01)
        // Muted: nothing plays.
        sound.setMasterMuted(true)
        stats.tick(now: t0 + 3690, sound: sound)
        XCTAssertEqual(stats.stats.listeningSeconds, 60, accuracy: 0.01)
        sound.setMasterMuted(false)
        // An app with its own output counts there, and is remembered.
        sound.setAppRoute("com.apple.Music", "BuiltInHeadphones")
        stats.tick(now: t0 + 3720, sound: sound)
        XCTAssertEqual(stats.stats.secondsPerOutput["BuiltInHeadphones"] ?? 0, 30, accuracy: 0.01)
        XCTAssertEqual(stats.stats.appsWithOwnOutput, ["com.apple.Music"])
        sound.setEffects(.output("BT-Speaker"), EffectChain([EffectSlot(.balance(0.2))]))
        stats.tick(now: t0 + 3721, sound: sound)
        XCTAssertEqual(stats.stats.outputsWithEffects, ["BT-Speaker"])
        // Shortcuts and presets.
        stats.countShortcut(); stats.countShortcut()
        state.presets.save(name: "Desk")
        XCTAssertEqual(stats.stats.shortcutUses, 2)
        XCTAssertEqual(stats.stats.presetsSaved, 1)
        let lines = stats.lines(name: sound.name)
        XCTAssertEqual(lines.first?.label, "Listening")
        XCTAssertTrue(lines.contains { $0.label == "Presets saved" && $0.value == "1" })
        // Kept across launches.
        XCTAssertEqual(StatsModel(defaults: defaults).stats.shortcutUses, 2)
    }

    func testIconsUnlockWithListeningNotifyOnceAndResetKeepsThem() {
        let sound = makeSound()
        let state = makeState(sound)
        let stats = state.stats
        XCTAssertFalse(stats.isUnlocked(.leaf))
        XCTAssertEqual(stats.hoursToUnlock(.leaf), 1)
        XCTAssertEqual(stats.progressLine, "1 more hour of listening to unlock Leaf.")
        // A locked icon chosen somehow draws the standard icon.
        state.ui.menuIcon = .leaf
        XCTAssertEqual(state.effectiveMenuIcon, .level)
        sys.setProcesses([AudioProcess(pid: 1, bundleID: "com.apple.Music", isPlaying: true)])
        var t = Date(timeIntervalSince1970: 3_000_000)
        stats.tick(now: t, sound: sound)
        for _ in 0..<120 { t += 30; stats.tick(now: t, sound: sound) }   // one hour
        XCTAssertTrue(stats.isUnlocked(.leaf))
        XCTAssertEqual(state.effectiveMenuIcon, .leaf)
        XCTAssertEqual(stats.hoursToUnlock(.drop), 4)
        // N-10: asked once, then posted.
        XCTAssertEqual(notifier.requests, 1)
        XCTAssertEqual(notifier.posted.count, 1)
        XCTAssertEqual(notifier.posted[0].title, "New menu bar icon: Leaf")
        XCTAssertEqual(notifier.posted[0].link, "settings:appearance")
        for _ in 0..<10 { t += 30; stats.tick(now: t, sound: sound) }
        XCTAssertEqual(notifier.posted.count, 1, "announced once")
        // Reset: counts start again, icons stay.
        stats.reset(now: t)
        XCTAssertEqual(stats.stats.listeningSeconds, 0)
        XCTAssertTrue(stats.isUnlocked(.leaf))
        // The switch turns the notification off.
        state.ui.notifyUnlocks = false
        stats.longestGap = 400 * 3600
        stats.tick(now: t + 30 * 3600, sound: sound)
        XCTAssertTrue(stats.isUnlocked(.flame))
        XCTAssertEqual(notifier.posted.count, 1, "no notification with the switch off")

        let all = StatsModel(defaults: UserDefaults(suiteName: "m15-all-\(UUID())")!)
        all.longestGap = 400 * 3600
        var calls: [([MenuIcon], Bool)] = []
        all.onUnlock = { calls.append(($0, $1)) }
        let tt = Date(timeIntervalSince1970: 4_000_000)
        all.tick(now: tt, sound: sound)
        all.tick(now: tt + 7 * 3600, sound: sound)
        XCTAssertEqual(calls.last?.0, [.leaf, .drop], "several at once, in order")
        all.tick(now: tt + 400 * 3600, sound: sound)
        all.tick(now: tt + 401 * 3600, sound: sound)
        XCTAssertTrue(all.allCollected)
        XCTAssertEqual(all.progressLine, "You've collected every icon. Thanks for listening!")
        XCTAssertEqual(calls.filter(\.1).count, 1, "the 'every icon' message once")
        XCTAssertEqual(calls.flatMap(\.0), MenuIcon.unlockable)
    }

    func testUnlockableIconsAreRealSymbols() {
        for i in MenuIcon.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: i.symbol, accessibilityDescription: nil), i.symbol)
        }
        XCTAssertEqual(MenuIcon.unlockable.count, 8)
        // Older settings without the new fields still read.
        let old = #"{"menuIcon":"piano","checkUpdates":false}"#
        let ui = try? JSONDecoder().decode(UISettings.self, from: Data(old.utf8))
        XCTAssertEqual(ui?.menuIcon, .piano)
        XCTAssertEqual(ui?.notifyUnlocks, true)
        XCTAssertNil(ui?.lastVersion)
    }

    // MARK: N-10 notifications

    func testNotificationsAskOnlyWhenFirstNeededAndPointToSettingsWhenOff() {
        let n = NotificationModel(notifier: notifier)
        XCTAssertEqual(notifier.requests, 0, "nothing asked at launch")
        var posted: Bool?
        n.send(id: "a", title: "T", body: "B") { posted = $0 }
        XCTAssertEqual(posted, true)
        XCTAssertEqual(notifier.requests, 1)
        n.send(id: "b", title: "T", body: "B")
        XCTAssertEqual(notifier.requests, 1, "asked once")
        XCTAssertEqual(notifier.posted.map(\.id), ["a", "b"])

        let off = RecordingNotifier(status: .notDetermined, grantOnRequest: false)
        let m = NotificationModel(notifier: off)
        m.send(id: "c", title: "T", body: "B") { posted = $0 }
        XCTAssertEqual(posted, false)
        XCTAssertTrue(off.posted.isEmpty)
        XCTAssertTrue(m.missedOne)
        XCTAssertEqual(m.authorization, .denied)
        m.send(id: "d", title: "T", body: "B")
        XCTAssertEqual(off.requests, 1, "macOS isn't asked again")
        XCTAssertTrue(NotificationModel.offHint(appName: "App").contains("System Settings › Notifications › App"))
        XCTAssertTrue(SystemSettingsLinks.notifications(bundleID: "x.y").hasSuffix("id=x.y"))
    }

    // MARK: Q-25 update checks

    func testUpdateCheckParsesAndAnnouncesEachVersionOnce() {
        let gh = UpdateInfo.parse(Data(#"{"tag_name":"v0.3.0","html_url":"https://github.com/x/y/releases/tag/v0.3.0","body":"Notes"}"#.utf8))
        XCTAssertEqual(gh, UpdateInfo(version: "0.3.0", page: "https://github.com/x/y/releases/tag/v0.3.0", notes: "Notes"))
        XCTAssertEqual(UpdateInfo.parse(Data(#"{"version":"1.10","page":"p"}"#.utf8))?.version, "1.10")
        XCTAssertNil(UpdateInfo.parse(Data("[]".utf8)))
        XCTAssertTrue(UpdateInfo(version: "0.10.0").isNewer(than: "0.9.1"))
        XCTAssertFalse(UpdateInfo(version: "0.1.0").isNewer(than: "0.1.0"))

        let state = makeState()
        notifier.status = .allowed
        var outcomes: [AppState.UpdateOutcome] = []
        let info = UpdateInfo(version: "0.3.0", page: "https://example.invalid/r")
        state.handleUpdate(info, current: "0.2.0", interactive: false) { outcomes.append($0) }
        state.handleUpdate(info, current: "0.2.0", interactive: false) { outcomes.append($0) }
        state.handleUpdate(info, current: "0.2.0", interactive: true) { outcomes.append($0) }
        state.handleUpdate(UpdateInfo(version: "0.2.0"), current: "0.2.0", interactive: true) { outcomes.append($0) }
        state.handleUpdate(UpdateInfo(version: "0.2.0"), current: "0.2.0", interactive: false) { outcomes.append($0) }
        XCTAssertEqual(outcomes, [.notified, .nothing, .show, .upToDate, .nothing])
        XCTAssertEqual(notifier.posted.count, 1)
        XCTAssertEqual(notifier.posted[0].link, "https://example.invalid/r")
        // Notifications off: the window instead.
        notifier.status = .denied
        state.handleUpdate(UpdateInfo(version: "0.4.0"), current: "0.2.0", interactive: false) { outcomes.append($0) }
        XCTAssertEqual(outcomes.last, .show)
    }

    // MARK: N-11 permission news

    func testFeaturesNeedingAPermissionAreAnnouncedOnceAfterAnUpdate() {
        let none: (AppPermission) -> Bool = { _ in false }
        XCTAssertTrue(PermissionFeature.toAnnounce(previous: nil, current: "0.2.0", granted: none, announced: []).isEmpty, "first launch: onboarding, not news")
        XCTAssertEqual(PermissionFeature.toAnnounce(previous: "0.1.0", current: "0.2.0", granted: none, announced: []).count, 3)
        XCTAssertEqual(PermissionFeature.toAnnounce(previous: "0.1.0", current: "0.2.0", granted: { $0 == .systemAudioRecording }, announced: []).map(\.id), ["notifications"])
        XCTAssertTrue(PermissionFeature.toAnnounce(previous: "0.2.0", current: "0.2.0", granted: none, announced: []).isEmpty)
        XCTAssertTrue(PermissionFeature.toAnnounce(previous: "0.2.0", current: "0.3.0", granted: none, announced: []).isEmpty, "only features new since the last version")

        let state = makeState()
        state.ui.showIntro = false   // a user of 0.1.0 (which didn't record its version)
        state.checkPermissionNews(current: "0.2.0", granted: { $0 == .notifications })
        XCTAssertEqual(state.permissionNews.map(\.permission), [.systemAudioRecording, .systemAudioRecording])
        XCTAssertTrue(PermissionFeature.message(state.permissionNews).contains("(needs System Audio Recording)"))
        XCTAssertTrue(PermissionFeature.message(state.permissionNews).hasSuffix("Settings › Permissions."))
        state.dismissPermissionNews()
        XCTAssertTrue(state.permissionNews.isEmpty)
        XCTAssertEqual(state.ui.lastVersion, "0.2.0")
        // Not again, even if the version record were lost.
        state.ui.lastVersion = "0.1.0"
        state.checkPermissionNews(current: "0.2.0", granted: { $0 == .notifications })
        XCTAssertTrue(state.permissionNews.isEmpty)
        // A brand-new user isn't told.
        let fresh = AppState(sound: makeSound(), display: DisplayModel(system: FakeDisplaySystem(), defaults: UserDefaults(suiteName: "m15-new-\(UUID())")!),
                             media: FakeMediaController(), defaults: UserDefaults(suiteName: "m15-new2-\(UUID())")!, notifier: notifier, diagnosticsDirectory: dir)
        fresh.checkPermissionNews(current: "0.2.0", granted: none)
        XCTAssertTrue(fresh.permissionNews.isEmpty)
    }

    // MARK: O-04 Mark Problem Time

    func testMarkProblemTimeWhileRecording() {
        var now = Date(timeIntervalSince1970: 5_000_000)
        let log = DiagnosticLog(directory: dir, defaults: defaults, now: { now })
        XCTAssertFalse(log.markProblem(), "only while recording")
        XCTAssertNil(log.lastMark)
        log.start()
        log.log("Devices: A")
        now += 60
        XCTAssertTrue(log.markProblem())
        XCTAssertEqual(log.markMessage, "Problem time marked")
        XCTAssertEqual(log.lastMark, now)
        XCTAssertTrue(log.contents.contains("==== PROBLEM TIME MARKED ===="))
        XCTAssertNotNil(log.lastMarkLine())
        // Remembered across launches.
        let again = DiagnosticLog(directory: dir, defaults: defaults, now: { now })
        XCTAssertTrue(again.isRecording)
        XCTAssertEqual(again.lastMark, now)
        again.stopAndDelete()
        XCTAssertFalse(FileManager.default.fileExists(atPath: again.url.path))
        XCTAssertNil(again.lastMark)
        XCTAssertNil(DiagnosticLog(directory: dir, defaults: defaults).lastMark)
    }

    func testDiagnosticModeLogsGroupChanges() {
        let state = makeState()
        state.diagnostics.start()
        state.sound.toggle("BT-Speaker")
        XCTAssertTrue(state.diagnostics.contents.contains("Output group: BuiltInSpeakers, BT-Speaker"))
        XCTAssertTrue(state.diagnostics.contents.contains("Sound mode: engine"))
        state.diagnostics.toggle()
        XCTAssertFalse(state.diagnostics.isRecording)
    }

    // MARK: R-10 Settings search

    func testSettingsSearchListsResultsAcrossPages() {
        let midi = SettingsSearch.search("midi")
        XCTAssertFalse(midi.isEmpty)
        XCTAssertTrue(midi.allSatisfy { $0.page == "controllers" })
        XCTAssertEqual(SettingsSearch.search("adjustment step").first?.label, "Step")
        XCTAssertTrue(SettingsSearch.search("NOTCH").contains { $0.group == "Menu bar" })
        XCTAssertTrue(SettingsSearch.search("colour").contains { $0.label == "Accent" })
        XCTAssertTrue(SettingsSearch.search("mark problem").contains { $0.label == "Mark Problem Time" })
        XCTAssertTrue(SettingsSearch.search("xyzzy").isEmpty)
        XCTAssertTrue(SettingsSearch.search("   ").isEmpty)
        XCTAssertEqual(SettingsSearch.noResults, "No matching settings")
        // Labels that start with the text come first.
        XCTAssertEqual(SettingsSearch.search("lock").first?.label, "Lock output device")
        let ids = Set(SettingsSearch.pages.map(\.id))
        XCTAssertTrue(SettingsSearch.entries.allSatisfy { ids.contains($0.page) })
        XCTAssertEqual(Set(SettingsSearch.entries.map(\.id)).count, SettingsSearch.entries.count)
    }

    // MARK: A-26 / R-09 menu bar icon

    func testMenuBarIconCheckSaysOnlyWhatItCanMeasure() {
        let screen = ScreenArea(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                notch: CGRect(x: 662, y: 945, width: 188, height: 37))
        XCTAssertEqual(MenuBarIconCheck.evaluate(iconFrame: nil, occludedVisible: nil, screens: [screen]), .unknown)
        XCTAssertEqual(MenuBarIconCheck.evaluate(iconFrame: .zero, occludedVisible: true, screens: [screen]), .unknown)
        XCTAssertEqual(MenuBarIconCheck.evaluate(iconFrame: CGRect(x: 1200, y: 945, width: 30, height: 37), occludedVisible: true, screens: [screen]), .visible)
        XCTAssertEqual(MenuBarIconCheck.evaluate(iconFrame: CGRect(x: 1200, y: 945, width: 30, height: 37), occludedVisible: nil, screens: [screen]), .visible)
        XCTAssertEqual(MenuBarIconCheck.evaluate(iconFrame: CGRect(x: 700, y: 945, width: 30, height: 37), occludedVisible: true, screens: [screen]), .mayBeHidden(.notch))
        XCTAssertEqual(MenuBarIconCheck.evaluate(iconFrame: CGRect(x: -500, y: 945, width: 30, height: 37), occludedVisible: nil, screens: [screen]), .mayBeHidden(.offScreen))
        XCTAssertEqual(MenuBarIconCheck.evaluate(iconFrame: CGRect(x: 1200, y: 945, width: 30, height: 37), occludedVisible: false, screens: [screen]), .mayBeHidden(.covered))
        // A placeholder window away from the menu bar says nothing.
        XCTAssertEqual(MenuBarIconCheck.evaluate(iconFrame: CGRect(x: 10, y: 10, width: 30, height: 22), occludedVisible: false, screens: [screen]), .unknown)
        XCTAssertTrue(MenuBarIconVisibility.hint(appName: "App").contains("Hold ⌘ and drag it to the right"))
        XCTAssertEqual(SystemSettingsLinks.controlCenter, "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension")
    }

    // MARK: L-10 AirPlay suggestion

    func testAirPlayPickedInControlCenterSuggestsTheGroup() throws {
        let m = makeSound()
        m.toggle("BT-Speaker")
        sys.addAirPlay()
        XCTAssertNil(m.airPlaySuggestion)
        sys.externalDefault(.output, "AirPlay-Device")
        XCTAssertEqual(m.activeGroup, ["AirPlay-Device"])
        let s = try XCTUnwrap(m.airPlaySuggestion)
        XCTAssertEqual(s.receiver, "Living Room")
        XCTAssertEqual(s.partners, ["BuiltInSpeakers", "BT-Speaker"], "the outputs it was playing with before")
        XCTAssertTrue(s.needs.isEmpty)
        XCTAssertTrue(s.text.contains("“Living Room”"))
        XCTAssertTrue(m.useAirPlayInGroup())
        XCTAssertEqual(m.activeGroup, ["BuiltInSpeakers", "BT-Speaker", "AirPlay-Device"])
        XCTAssertNil(m.airPlaySuggestion)
        // Chosen in the app: no suggestion.
        m.selectOnly("AirPlay-Device")
        XCTAssertNil(m.airPlaySuggestion)
        // Picked outside again, then dismissed.
        m.selectOnly("BuiltInSpeakers")
        sys.externalDefault(.output, "AirPlay-Device")
        XCTAssertNotNil(m.airPlaySuggestion)
        m.dismissAirPlaySuggestion()
        XCTAssertNil(m.airPlaySuggestion)
    }

    func testAirPlaySuggestionSaysWhatsNeeded() throws {
        let m = makeSound(permission: .denied, devices: [FakeAudioSystem.sample[4]])   // only a microphone
        sys.addAirPlay()
        sys.externalDefault(.output, "AirPlay-Device")
        let s = try XCTUnwrap(m.airPlaySuggestion)
        XCTAssertFalse(s.canUse)
        XCTAssertEqual(s.needs.count, 2)
        XCTAssertTrue(s.needs[0].hasPrefix("Connect a speaker"))
        XCTAssertTrue(s.needs[1].contains("System Audio Recording"))
        XCTAssertFalse(m.useAirPlayInGroup())
    }

    // MARK: L-11 apps on output rows

    func testAppsSentToAnOutputShowOnItsRowAndKeepItListed() {
        let m = makeSound()
        sys.addAirPlay()
        sys.setProcesses([AudioProcess(pid: 1, bundleID: "com.apple.Music", isPlaying: true)])
        m.setAppRoute("com.apple.Music", "AirPlay-Device")
        XCTAssertFalse(m.isSelected("AirPlay-Device"))
        XCTAssertEqual(m.appsRouted(to: "AirPlay-Device").map(\.bundleID), ["com.apple.Music"])
        XCTAssertTrue(m.appsRouted(to: "BuiltInSpeakers").isEmpty)
        // Can't be hidden by accident.
        XCTAssertFalse(m.hideOutput("AirPlay-Device"))
        XCTAssertFalse(m.deviceSettings("AirPlay-Device").hidden)
        XCTAssertTrue(m.notice?.contains("stays listed") ?? false)
        // Hidden before (an older version): it still shows while the app plays there.
        m.edit("AirPlay-Device") { $0.hidden = true }
        XCTAssertTrue(m.visibleOutputs.contains { $0.uid == "AirPlay-Device" })
        XCTAssertFalse(m.hiddenDevices.contains { $0.uid == "AirPlay-Device" })
        // Back to the group: it can be hidden.
        m.setAppRoute("com.apple.Music", nil)
        XCTAssertFalse(m.visibleOutputs.contains { $0.uid == "AirPlay-Device" })
        m.edit("AirPlay-Device") { $0.hidden = false }
        XCTAssertTrue(m.hideOutput("AirPlay-Device"))
        // The app's own volume from the row.
        m.setAppRoute("com.apple.Music", "BT-Speaker")
        m.setAppVolume("com.apple.Music", 0.4)
        XCTAssertEqual(m.appsRouted(to: "BT-Speaker").first?.settings.volume ?? 0, 0.4, accuracy: 0.001)
    }
}
