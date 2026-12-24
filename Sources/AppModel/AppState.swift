import Foundation
import Combine
import SoundCore

/// Everything the app's windows, keys, presets, command line and controllers share.
@MainActor
public final class AppState: ObservableObject {
    public let sound: SoundModel
    public let display: DisplayModel
    public let presets: PresetModel
    public let playback: PlaybackModel
    public let inputMix: InputMixModel
    public let battery = BatteryMonitor()
    /// Listening statistics and icons unlocked by listening time (A-27).
    public let stats: StatsModel
    /// macOS notifications (N-10).
    public let notifications: NotificationModel
    /// Diagnostic Mode's log (O-01, O-04).
    public let diagnostics: DiagnosticLog
    /// The product name for messages (the app sets it from its bundle).
    public var appName = "Grabwell Sound & Display"
    /// Features that need a permission, announced once after an update (N-11).
    @Published public private(set) var permissionNews: [PermissionFeature] = []
    /// What the app could measure about its menu bar icon (A-26, R-09).
    @Published public var menuBarIcon: MenuBarIconVisibility = .unknown
    /// The saved-data message (O-05) was dismissed for this run.
    @Published public var savedDataNoticeDismissed = false
    /// The bundled headphone correction catalogue, read when first needed (D-03).
    public let corrections: CorrectionLibrary
    private let uiStore: SettingsStore<UISettings>
    private let automationStore: SettingsStore<AutomationPrefs>
    /// Shortcuts, local control and MIDI settings.
    @Published public var automation: AutomationPrefs { didSet { if automation != oldValue { automationStore.save(automation) } } }
    @Published public var ui: UISettings { didSet { if ui != oldValue { uiStore.save(ui) } } }
    private var bag: Set<AnyCancellable> = []

    /// Sound settings as a bindable property (for Settings controls).
    public var soundSettings: SoundSettings {
        get { sound.settings }
        set { sound.settings = newValue }
    }

    /// Display settings as a bindable property.
    public var displayPrefs: DisplayPrefs {
        get { display.prefs }
        set { display.prefs = newValue }
    }

    public var playbackPrefs: PlaybackPrefs {
        get { playback.prefs }
        set { playback.prefs = newValue }
    }

    public init(sound: SoundModel, display: DisplayModel, media: MediaController, inputMix mixEngine: InputMixEngine = FakeInputMix(),
                defaults: UserDefaults = .standard, correctionCatalog: URL? = nil,
                notifier: SystemNotifier? = nil, diagnosticsDirectory: URL? = nil) {
        self.sound = sound
        stats = StatsModel(defaults: defaults)
        notifications = NotificationModel(notifier: notifier ?? RecordingNotifier())
        diagnostics = DiagnosticLog(directory: diagnosticsDirectory
                                    ?? FileManager.default.temporaryDirectory.appendingPathComponent("gsd-diagnostics-\(UUID().uuidString)"),
                                    defaults: defaults)
        corrections = CorrectionLibrary(url: correctionCatalog)
        self.display = display
        presets = PresetModel(sound: sound, display: display, defaults: defaults)
        playback = PlaybackModel(sound: sound, media: media, defaults: defaults)
        inputMix = InputMixModel(sound: sound, engine: mixEngine, defaults: defaults)
        uiStore = SettingsStore(defaults: defaults, key: "Interface")
        ui = uiStore.load(UISettings())
        automationStore = SettingsStore(defaults: defaults, key: "Automation")
        automation = automationStore.load(AutomationPrefs())
        // Re-publish the sound model's changes so views watching AppState redraw.
        sound.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        display.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        presets.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        inputMix.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        playback.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        corrections.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        battery.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        stats.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        notifications.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        diagnostics.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        presets.onSaved = { [weak self] in self?.stats.countPresetSaved() }
        stats.onUnlock = { [weak self] icons, all in self?.announceUnlock(icons, allCollected: all) }
        logEvents()
    }

    // MARK: A-27 icons

    /// The menu bar icon to draw: the chosen one if it's unlocked, else the standard one.
    public var effectiveMenuIcon: MenuIcon { stats.isUnlocked(ui.menuIcon) ? ui.menuIcon : .level }

    func announceUnlock(_ icons: [MenuIcon], allCollected: Bool) {
        guard ui.notifyUnlocks else { return }
        if let last = icons.last, let h = last.unlockHours {
            let names = icons.map(\.title).joined(separator: ", ")
            notifications.send(id: "unlock-\(last.rawValue)", title: icons.count == 1 ? "New menu bar icon: \(names)" : "New menu bar icons: \(names)",
                               body: "You've listened for \(Int(h)) \(h == 1 ? "hour" : "hours"). Pick it in Settings › Appearance.",
                               link: "settings:appearance")
        }
        if allCollected {
            notifications.send(id: "unlock-all", title: "Every icon collected",
                               body: "You've unlocked all \(MenuIcon.unlockable.count) menu bar icons. Thanks for listening!", link: "settings:appearance")
        }
    }

    // MARK: Q-25 updates

    /// What an update check found. Returns how to tell the user: `.notified` (a notification went out), `.show`
    /// (show it in a window: asked for, or notifications are off) or `.nothing` (not newer, or already announced).
    public enum UpdateOutcome: Equatable { case nothing, notified, show, upToDate }
    public func handleUpdate(_ info: UpdateInfo?, current: String, interactive: Bool, done: @escaping @MainActor (UpdateOutcome) -> Void) {
        guard let info, info.isNewer(than: current) else { done(interactive ? .upToDate : .nothing); return }
        if interactive { done(.show); return }
        guard ui.announcedUpdate != info.version else { done(.nothing); return }
        ui.announcedUpdate = info.version
        notifications.send(id: "update-\(info.version)", title: "\(appName) \(info.version) is available",
                           body: "You have \(current). Click to see what's new and download it.", link: info.page) { posted in
            done(posted ? .notified : .show)
        }
    }

    // MARK: N-11 features that need a permission

    /// At launch: after an update, the features new since the last version whose permission isn't granted.
    public func checkPermissionNews(current: String, granted: (AppPermission) -> Bool) {
        // Versions before this one didn't record themselves; a user who has seen the intro is updating from 0.1.0.
        let previous = ui.lastVersion ?? (ui.showIntro ? nil : "0.1.0")
        permissionNews = PermissionFeature.toAnnounce(previous: previous, current: current, granted: granted,
                                                      announced: ui.announcedPermissionFeatures)
        ui.lastVersion = current
    }

    /// "Open Permissions" or "Not Now": announced once, never again.
    public func dismissPermissionNews() {
        ui.announcedPermissionFeatures.formUnion(permissionNews.map(\.id))
        permissionNews = []
    }

    // MARK: O-05 saved data that can't be read

    public struct SavedDataIssue: Equatable {
        public var text: String
        /// The whole store couldn't be read: offer "Start Fresh".
        public var canStartFresh: Bool
    }

    public var savedDataIssues: [SavedDataIssue] {
        var out: [SavedDataIssue] = []
        if presets.isBlocked {
            out.append(SavedDataIssue(text: "Saved presets couldn't be read. They're left untouched, and changes to presets aren't saved until you start fresh.", canStartFresh: true))
        } else if presets.unreadableCount > 0 {
            let n = presets.unreadableCount
            out.append(SavedDataIssue(text: "\(n) saved \(n == 1 ? "preset" : "presets") couldn't be read (perhaps saved by a newer version). \(n == 1 ? "It's" : "They're") kept as \(n == 1 ? "it was" : "they were"); the other presets loaded.", canStartFresh: false))
        }
        if sound.settingsBlocked {
            out.append(SavedDataIssue(text: "Saved sound settings (outputs, apps and their effects) couldn't be read. They're left untouched, and changes aren't saved until you start fresh.", canStartFresh: true))
        } else {
            let n = sound.unreadableEffectCount + presets.presets.reduce(0) { n, p in
                n + p.outputStates.values.reduce(0) { $0 + $1.effects.unreadable.count } + p.apps.values.reduce(0) { $0 + $1.effects.unreadable.count }
            }
            if n > 0 {
                out.append(SavedDataIssue(text: "\(n) saved \(n == 1 ? "effect" : "effects") couldn't be read and \(n == 1 ? "is" : "are") skipped. \(n == 1 ? "It's" : "They're") kept as \(n == 1 ? "it was" : "they were"); the other effects loaded.", canStartFresh: false))
            }
        }
        return out
    }

    /// "Start Fresh" for every store that couldn't be read at all.
    public func startFreshSavedData() {
        if presets.isBlocked { presets.startFresh() }
        if sound.settingsBlocked { sound.startFreshSettings() }
        objectWillChange.send()
    }

    // MARK: Diagnostic Mode events

    private func logEvents() {
        sound.$devices.map { $0.map(\.name).sorted() }.removeDuplicates().dropFirst()
            .sink { [weak self] names in self?.diagnostics.log("Devices: \(names.joined(separator: ", "))") }.store(in: &bag)
        sound.$mode.removeDuplicates().dropFirst()
            .sink { [weak self] m in self?.diagnostics.log("Sound mode: \(m.rawValue)") }.store(in: &bag)
        sound.$settings.map(\.group).removeDuplicates().dropFirst()
            .sink { [weak self] g in self?.diagnostics.log("Output group: \(g.joined(separator: ", "))") }.store(in: &bag)
        sound.$fallback.map { $0 != nil }.removeDuplicates().dropFirst()
            .sink { [weak self] on in self?.diagnostics.log(on ? "Processing fell back to normal playback" : "Processing back") }.store(in: &bag)
        sound.$problem.removeDuplicates().dropFirst()
            .sink { [weak self] p in self?.diagnostics.log("Sound problem: \(p ?? "none")") }.store(in: &bag)
        display.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.logDisplays() }
        }.store(in: &bag)
    }

    private var lastDisplayLine = ""
    private func logDisplays() {
        guard diagnostics.isRecording else { return }
        let line = "Displays: " + display.displays.map(\.name).sorted().joined(separator: ", ")
        if line != lastDisplayLine { lastDisplayLine = line; diagnostics.log(line) }
    }
}
