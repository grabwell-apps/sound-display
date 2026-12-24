import AppKit
import Combine
import AppModel
import SoundCore

/// The menu bar icon: click for the panel, right-click for a quick menu, scroll to change the volume.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    let state: AppState
    let panel: PanelController
    let openSettings: () -> Void
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var bag: Set<AnyCancellable> = []
    private var scrollMonitor: Any?
    private var scrollRemainder: CGFloat = 0

    init(state: AppState, panel: PanelController, openSettings: @escaping () -> Void) {
        self.state = state
        self.panel = panel
        self.openSettings = openSettings
        super.init()
        if let b = item.button {
            b.target = self
            b.action = #selector(clicked)
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
            b.setAccessibilityLabel(Brand.name)
        }
        panel.anchor = { [weak self] in self?.item.button?.window?.frame }
        state.objectWillChange.debounce(for: .milliseconds(30), scheduler: RunLoop.main)
            .sink { [weak self] in self?.redraw() }.store(in: &bag)
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.checkVisibility() } }
        }
        if let w = item.button?.window {
            NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkVisibility() }
            }
        }
        redraw()
        // Scrolling over the icon changes the group volume.
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            guard let self, e.window != nil, e.window === self.item.button?.window, self.state.ui.scrollToAdjust else { return e }
            self.scroll(e)
            return nil
        }
    }

    private func scroll(_ e: NSEvent) {
        scrollRemainder += e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / 12 : e.scrollingDeltaY
        let steps = Int(scrollRemainder)
        guard steps != 0 else { return }
        scrollRemainder -= CGFloat(steps)
        let fine = e.modifierFlags.contains([.shift, .option])
        for _ in 0..<abs(steps) { state.sound.nudgeMaster(up: steps > 0, fine: fine) }
        (NSApp.delegate as? AppDelegate)?.hud.showVolume()
    }

    @objc private func clicked() {
        guard let e = NSApp.currentEvent else { return }
        if e.type == .rightMouseUp || e.modifierFlags.contains(.control) {
            showMenu()
        } else if (NSApp.delegate as? AppDelegate)?.settingsWindow.isVisible == true && !panel.isVisible {
            (NSApp.delegate as? AppDelegate)?.settingsWindow.show(page: nil)
        } else {
            panel.toggle()
        }
    }

    func redraw() {
        guard let b = item.button else { return }
        let s = state.sound
        let muted = s.masterMuted
        let partly = !muted && s.activeGroup.contains(where: s.isMuted)
        b.image = MenuBarIcon.make(style: state.effectiveMenuIcon, level: Double(s.masterVolume), muted: muted, partlyMuted: partly)
        b.toolTip = "\(Brand.name): \(Int((s.masterVolume * 100).rounded()))%\(muted ? " (muted)" : "")"
    }

    // MARK: Is the icon on screen? (A-26, R-09)

    /// Measures what can be measured: the icon's window frame against the screens and their notch, and macOS's
    /// visibility flag for that window. On systems where another process draws menu bar items, it stays "can't tell".
    func checkVisibility() {
        let w = item.button?.window
        let screens = NSScreen.screens.map { s -> ScreenArea in
            var notch: CGRect?
            if let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea, r.minX > l.maxX {
                notch = CGRect(x: s.frame.minX + l.maxX, y: s.frame.maxY - max(l.height, r.height), width: r.minX - l.maxX, height: max(l.height, r.height))
            }
            return ScreenArea(frame: s.frame, notch: notch)
        }
        // macOS's visibility flag is only trusted while this app is in front with its menu bar showing (another app
        // in full screen, a hidden menu bar or a locked screen also make it "not visible").
        let trusted = NSApp.isActive && NSMenu.menuBarVisible()
        let result = MenuBarIconCheck.evaluate(iconFrame: w?.frame, occludedVisible: trusted ? w.map { $0.occlusionState.contains(.visible) } : nil,
                                               screens: screens)
        if state.menuBarIcon != result { state.menuBarIcon = result }
    }

    // MARK: Quick menu

    private func showMenu() {
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(MenuViews.volumeItem(state: state))
        menu.addItem(.separator())
        menu.addItem(withTitle: "Output", action: nil, keyEquivalent: "").isEnabled = false
        for d in state.sound.visibleOutputs {
            menu.addItem(MenuViews.outputToggle(state: state, uid: d.uid))
        }
        let mics = NSMenuItem(title: "Microphone", action: nil, keyEquivalent: "")
        let micMenu = NSMenu()
        for d in state.sound.visibleInputs {
            let i = micMenu.addItem(withTitle: state.sound.name(d.uid), action: #selector(pickMic(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = d.uid
            i.state = state.sound.defaultInput == d.uid ? .on : .off
        }
        mics.submenu = micMenu
        menu.addItem(.separator())
        menu.addItem(mics)
        PresetMenu.add(to: menu, state: state)
        menu.addItem(.separator())
        let settings = menu.addItem(withTitle: "Settings…", action: #selector(settings), keyEquivalent: ",")
        settings.target = self
        let upd = menu.addItem(withTitle: "Check for Updates…", action: #selector(checkUpdates), keyEquivalent: "")
        upd.target = self
        menu.addItem(withTitle: "Quit \(Brand.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    @objc private func pickMic(_ sender: NSMenuItem) { if let uid = sender.representedObject as? String { state.sound.selectInput(uid) } }
    @objc private func settings() { openSettings() }
    @objc private func checkUpdates() { Updater.check(interactive: true) }
}

/// Draws the menu bar icon.
enum MenuBarIcon {
    static func make(style: MenuIcon, level: Double, muted: Bool, partlyMuted: Bool) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        if muted {
            // A flat red line: muted (an unmuted 0% keeps the normal look).
            let img = NSImage(systemSymbolName: style == .level ? "speaker.slash.fill" : style.symbol, accessibilityDescription: "Muted")?
                .withSymbolConfiguration(config.applying(.init(paletteColors: [.systemRed]))) ?? NSImage()
            img.isTemplate = false
            return img
        }
        let img: NSImage?
        if style == .level {
            img = NSImage(systemSymbolName: "speaker.wave.3.fill", variableValue: max(0.01, level), accessibilityDescription: "Volume")
        } else {
            img = NSImage(systemSymbolName: style.symbol, accessibilityDescription: "Volume")
        }
        var out = img?.withSymbolConfiguration(config) ?? NSImage()
        if partlyMuted, let p = NSImage(systemSymbolName: "speaker.badge.exclamationmark.fill", accessibilityDescription: "Partly muted") {
            out = p.withSymbolConfiguration(config) ?? p
        }
        out.isTemplate = true
        return out
    }
}
