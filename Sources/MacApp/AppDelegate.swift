import AppKit
import SwiftUI
import Combine
import AppModel
import SoundCore
import DisplayCore

/// The app's name and links, read from Info.plist (written from branding.env).
enum Brand {
    static var name: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Grabwell Sound & Display" }
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0" }
    static var commandName: String { Bundle.main.object(forInfoDictionaryKey: "AppCommandName") as? String ?? "gsd" }
    static var urlScheme: String { Bundle.main.object(forInfoDictionaryKey: "AppURLScheme") as? String ?? "grabwell-sd" }
    static var updateFeed: String { Bundle.main.object(forInfoDictionaryKey: "AppUpdateFeed") as? String ?? "" }
    static var homePage: String { Bundle.main.object(forInfoDictionaryKey: "AppHomePage") as? String ?? "" }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var state: AppState!
    var statusItem: StatusItemController!
    var panel: PanelController!
    var settingsWindow: SettingsWindowController!
    var hud: HUDController!
    var keys: MediaKeys!
    var automation: Automation!
    private var bag: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ note: Notification) {
        let sound = SoundModel(system: CoreAudioSystem(), engine: TapEngine(), resolver: SystemAppResolver())
        let display = DisplayModel(system: CoreDisplaySystem())
        // F-14 "individually": the display under the pointer.
        display.pointerDisplay = {
            let p = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) }
            return (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        }
        let notifier = SystemNotificationCenter()
        state = AppState(sound: sound, display: display, media: ScriptMediaController(), inputMix: TapInputMix(),
                         correctionCatalog: Bundle.main.url(forResource: "catalog", withExtension: "json", subdirectory: "OPRA"),
                         notifier: notifier, diagnosticsDirectory: Diagnostics.directory)
        state.appName = Brand.name
        notifier.openSettings = { [weak self] page in self?.showSettings(page) }
        hud = HUDController(state: state)
        panel = PanelController(state: state, openSettings: { [weak self] page in self?.showSettings(page) })
        settingsWindow = SettingsWindowController(state: state)
        statusItem = StatusItemController(state: state, panel: panel, openSettings: { [weak self] in self?.showSettings(nil) })
        keys = MediaKeys(state: state, hud: hud)
        automation = Automation(state: state, hud: hud, togglePanel: { [weak self] in self?.panel.toggle() })
        // After the shortcuts are registered, so the F-keys key takeover picks are really free.
        DispatchQueue.main.async { [weak self] in self?.keys.start() }
        applyAppearance()
        state.$ui.map(\.appearance).removeDuplicates().sink { [weak self] _ in DispatchQueue.main.async { self?.applyAppearance() } }.store(in: &bag)
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.state.sound.applyRouting() }
        }
        // N-11: after an update, features that need a permission not yet granted (asked once the notification
        // status is known).
        state.notifications.notifier.authorization { [weak self] status in
            guard let self else { return }
            self.state.checkPermissionNews(current: Brand.version) { p in
                switch p {
                case .systemAudioRecording: return AudioCapturePermission.state == .granted
                case .accessibility: return MediaKeys.trusted
                case .notifications: return status == .allowed
                }
            }
        }
        if state.ui.showIntro {
            state.ui.showIntro = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.panel.show() }
        }
        // A-27: count listening time every 30 s.
        state.stats.tick(now: Date(), sound: state.sound)
        statsTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { guard let self else { return }; self.state.stats.tick(now: Date(), sound: self.state.sound) }
        }
        // Q-25: update checks at launch and once a day while on.
        Updater.startAutomatic(state: state)
        state.$ui.map(\.checkUpdates).removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { if let self { Updater.startAutomatic(state: self.state) } }
        }.store(in: &bag)
        // A-26 / R-09: look at the menu bar icon a few seconds after launch (the menu bar settles first).
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.statusItem.checkVisibility() }
    }

    private var statsTimer: Timer?

    /// Opening the app again while it runs (Finder, Spotlight) opens Settings: the way back when the menu bar icon
    /// is hidden (A-26).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        statusItem.checkVisibility()
        showSettings(.general)
        return false
    }

    func applicationWillTerminate(_ note: Notification) {
        state.inputMix.stop()
        state.sound.shutdown()
        state.display.shutdown()
        keys.stop()
        automation.stop()
    }

    func applyAppearance() {
        switch state.ui.appearance {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    func showSettings(_ page: SettingsPage?) {
        settingsWindow.show(page: page)
    }

    @objc func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let s = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let url = URL(string: s) else { return }
        URLCommands.handle(url, state: state, delegate: self)
    }
}
