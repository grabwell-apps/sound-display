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
        state = AppState(sound: sound, display: display, media: ScriptMediaController(), inputMix: TapInputMix())
        hud = HUDController(state: state)
        panel = PanelController(state: state, openSettings: { [weak self] page in self?.showSettings(page) })
        settingsWindow = SettingsWindowController(state: state)
        statusItem = StatusItemController(state: state, panel: panel, openSettings: { [weak self] in self?.showSettings(nil) })
        keys = MediaKeys(state: state, hud: hud)
        keys.brightness = { [weak self] up, fine, down in
            guard let self, self.state.display.keysCanAdjust else { return false }
            if down { self.state.display.nudgeGroup(up: up, fine: fine); self.hud.showBrightness() }
            return true
        }
        keys.start()
        automation = Automation(state: state, hud: hud, togglePanel: { [weak self] in self?.panel.toggle() })
        applyAppearance()
        state.$ui.map(\.appearance).removeDuplicates().sink { [weak self] _ in DispatchQueue.main.async { self?.applyAppearance() } }.store(in: &bag)
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.state.sound.applyRouting() }
        }
        if state.ui.showIntro {
            state.ui.showIntro = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.panel.show() }
        }
    }

    func applicationWillTerminate(_ note: Notification) {
        state.inputMix.stop()
        state.sound.shutdown()
        state.display.shutdown()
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
