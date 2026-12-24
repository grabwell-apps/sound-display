import AppKit
import SwiftUI
import AppModel
import SoundCore
import DisplayCore

/// Off-screen pictures of the panel and Settings, built on a pretend sound system (see main.swift).
@MainActor
enum Snapshots {
    static func makeState() -> AppState {
        let sys = FakeAudioSystem()
        sys.processes = [AudioProcess(pid: 9001, bundleID: "com.apple.Music", isPlaying: true),
                         AudioProcess(pid: 9002, bundleID: "com.apple.Safari", isPlaying: true)]
        let defaults = UserDefaults(suiteName: "snapshot-\(UUID())")!
        let sound = SoundModel(system: sys, engine: FakeSoundEngine(), resolver: FakeAppResolver([
            9001: AppIdentity(bundleID: "com.apple.Music", name: "Music", pid: 9001),
            9002: AppIdentity(bundleID: "com.apple.Safari", name: "Safari", pid: 9002),
        ]), defaults: defaults, permission: { .granted }, ownBundleID: "snapshot")
        sound.toggle("BT-Speaker")
        sound.setAppVolume("com.apple.Music", 0.7)
        sound.setRole("BuiltInSpeakers", .frontLeft)
        sound.setRole("BT-Speaker", .frontRight)
        let display = DisplayModel(system: FakeDisplaySystem(), defaults: defaults)
        display.edit("BUILTIN") { $0.upscale = true }
        display.setLevel("DELL", 0.1)
        let st = AppState(sound: sound, display: display, media: FakeMediaController(NowPlaying(player: .music, title: "Clair de Lune", artist: "Claude Debussy", album: "Suite bergamasque", isPlaying: true, position: 74, duration: 302)), defaults: defaults)
        let movie = st.presets.save(name: "Movie Night", emoji: "🎬")
        st.presets.setEmoji(movie.id, "🎬")
        sound.selectOnly("BuiltInHeadphones")
        st.presets.save(name: "Desk", emoji: "💼")
        st.presets.save(name: "Kitchen", emoji: "🏠")
        st.presets.edit(st.presets.presets[2].id) { $0.outputs = ["BT-Speaker", "Garage-AirPlay"] }
        st.presets.apply(movie.id)
        st.automation.shortcuts = [ShortcutBinding(action: ControlAction(.volumeUp), combo: KeyCombo(keyCode: 126, modifiers: 6144, display: "⌃⌥↑")),
                                   ShortcutBinding(action: ControlAction(.panel), combo: KeyCombo(keyCode: 5, modifiers: 6144, display: "⌃⌥G"))]
        st.ui.hiddenCards = []
        st.inputMix.prefs.apps = ["com.apple.Music"]
        st.inputMix.prefs.mics = ["USB-Mic"]
        st.automation.localControl = true
        st.automation.midi.enabled = true
        return st
    }

    static func render(to dir: URL, only: String?) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let state = makeState()
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            let suffix = appearance == .aqua ? "light" : "dark"
            for tab in PanelTab.allCases where only == nil || only == "panel" {
                state.ui.tab = tab
                save(PanelView(openSettings: { _ in }, close: {}).environmentObject(state), to: dir.appendingPathComponent("panel-\(tab.rawValue)-\(suffix).png"))
            }
            for size in [PanelSize.compact, .spacious] where only == nil || only == "sizes" {
                state.ui.tab = .audio; state.ui.size = size
                save(PanelView(openSettings: { _ in }, close: {}).environmentObject(state), to: dir.appendingPathComponent("panel-\(size.rawValue)-\(suffix).png"))
            }
            state.ui.size = .comfortable
            for page in SettingsPage.allCases where only == nil || only == "settings" || only == page.rawValue {
                let m = SettingsModel(); m.page = page
                save(SettingsView().environmentObject(state).environmentObject(m).frame(width: 760, height: 560),
                     to: dir.appendingPathComponent("settings-\(page.rawValue)-\(suffix).png"))
            }
            if only == nil || only == "hud" {
                let hud = HUDModel()
                hud.headline = HUDRow(id: "m", symbol: "speaker.wave.2.fill", title: "2 Outputs", level: 0.6)
                hud.rows = [HUDRow(id: "a", symbol: "laptopcomputer", title: "MacBook Pro Speakers", level: 0.5),
                            HUDRow(id: "b", symbol: "hifispeaker", title: "Kitchen Speaker", level: 0.7)]
                save(HUDView(model: hud).environmentObject(state), to: dir.appendingPathComponent("hud-\(suffix).png"))
            }
            if only == nil || only == "effects" {
                state.sound.setEffects(.output("BT-Speaker"), EffectChain([EffectSlot(EffectChain.defaultEqualizer), EffectSlot(.balance(0.2))]))
                save(EffectsEditor(target: .output("BT-Speaker")).environmentObject(state), to: dir.appendingPathComponent("effects-\(suffix).png"))
            }
        }
    }

    static func save<V: View>(_ view: V, to url: URL) {
        let host = NSHostingView(rootView: view)
        host.appearance = NSApp.appearance
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: NSSize(width: max(size.width, 50), height: max(size.height, 50)))
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSApp.appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        // Composite on the window colour so translucent areas read in the picture.
        let out = NSImage(size: host.bounds.size)
        out.lockFocus()
        (NSApp.appearance?.name == .darkAqua ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
        NSRect(origin: .zero, size: host.bounds.size).fill()
        NSImage(cgImage: rep.cgImage!, size: host.bounds.size).draw(in: NSRect(origin: .zero, size: host.bounds.size))
        out.unlockFocus()
        if let tiff = out.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
        }
    }
}
