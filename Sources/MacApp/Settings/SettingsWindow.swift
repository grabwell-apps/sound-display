import AppKit
import SwiftUI
import ServiceManagement
import AppModel
import SoundCore

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, panel, appearance, control, sound, displays, shortcuts, controllers, deviceGuard, permissions, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .deviceGuard: return "Device Guard"
        default: return rawValue.capitalized
        }
    }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .panel: return "rectangle.stack"
        case .appearance: return "paintpalette"
        case .control: return "slider.horizontal.3"
        case .sound: return "speaker.wave.2"
        case .displays: return "display"
        case .shortcuts: return "command"
        case .controllers: return "pianokeys"
        case .deviceGuard: return "lock.shield"
        case .permissions: return "hand.raised"
        case .about: return "info.circle"
        }
    }
    /// Words that find this page in Settings search.
    var keywords: [String] {
        switch self {
        case .general: return ["launch at login", "start", "updates", "introduction", "tour", "menu bar", "sound icon", "notch"]
        case .panel: return ["cards", "favorites", "order", "size", "compact", "comfortable", "spacious", "custom", "readouts", "decibels", "tabs", "navigation", "rows"]
        case .appearance: return ["dark", "light", "accent", "gradient", "colour", "color", "menu bar icon", "hud", "snow", "seasonal", "notice", "automatic notices", "preset hint", "statistics", "listening", "unlock"]
        case .control: return ["adjustment step", "step", "scroll", "hud position", "full screen", "fine", "brightness technique", "gamma", "metal", "prepare audio processing", "effects", "gap", "latency"]
        case .sound: return ["line up", "latency", "alerts", "idle apps", "auto-pause", "pause music", "calls", "headphones quality", "bluetooth", "app volume"]
        case .displays: return ["brightness", "resolution", "refresh", "hidpi", "extra dim", "upscaling", "follow built-in", "virtual display", "disconnect"]
        case .shortcuts: return ["hotkeys", "keyboard", "global shortcuts", "media keys", "accessibility", "takeover", "volume keys", "brightness keys", "full compatibility", "no permission", "next input", "next preset"]
        case .controllers: return ["midi", "cli", "command line", "mcp", "ai", "terminal", "local control", "fader", "learn"]
        case .deviceGuard: return ["lock output", "lock input", "lock volume", "priority", "zoom", "keep"]
        case .permissions: return ["system audio recording", "accessibility", "automation", "privacy", "notifications"]
        case .about: return ["version", "credits", "licences", "licenses", "crisp", "opra", "headphone catalogue", "diagnostics", "feedback", "help", "mark problem time"]
        }
    }
}

@MainActor
final class SettingsModel: ObservableObject {
    @Published var page: SettingsPage = .general
    @Published var search = ""
    /// The group to scroll to after choosing a search result (R-10).
    @Published var anchor: String?

    /// Opens a search result: its page, scrolled to its group; the search is cleared.
    func open(_ e: SettingsSearch.Entry) {
        page = SettingsPage(rawValue: e.page) ?? .general
        search = ""
        anchor = e.group
    }
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    let state: AppState
    let model = SettingsModel()
    private var window: NSWindow?

    init(state: AppState) { self.state = state }

    var isVisible: Bool { window?.isVisible ?? false }

    func show(page: SettingsPage?) {
        if let page { model.page = page }
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 540),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "\(Brand.name) Settings"
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.contentMinSize = NSSize(width: 640, height: 420)
            w.setFrameAutosaveName("Settings")
            w.contentView = NSHostingView(rootView: SettingsView().environmentObject(state).environmentObject(model))
            w.delegate = self
            if !w.setFrameUsingName("Settings") { w.center() }
            window = w
        }
        // Keep the whole window on screen (the content scrolls inside).
        if let w = window, let vis = (w.screen ?? NSScreen.main)?.visibleFrame, !vis.contains(w.frame) {
            var f = w.frame
            f.size.height = min(f.height, vis.height); f.size.width = min(f.width, vis.width)
            f.origin.x = min(max(f.minX, vis.minX), vis.maxX - f.width); f.origin.y = min(max(f.minY, vis.minY), vis.maxY - f.height)
            w.setFrame(f, display: false)
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        // Back to a menu-bar-only app.
        DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
        (NSApp.delegate as? AppDelegate)?.panel.hide()
    }
}

struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var model: SettingsModel
    @FocusState private var searchFocused: Bool

    var pages: [SettingsPage] { SettingsPage.allCases }
    var query: String { model.search.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 6) {
                TextField("Search Settings", text: $model.search)
                    .textFieldStyle(.roundedBorder)
                    .focused($searchFocused)
                    .padding(.horizontal, 10).padding(.top, 8)
                    .onSubmit { if let first = SettingsSearch.search(query).first { model.open(first) } }
                List(pages, selection: Binding(get: { model.page }, set: { if let p = $0 { model.page = p } })) { p in
                    Label(p.title, systemImage: p.symbol).tag(p)
                }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
            .background(Button("") { searchFocused = true }.keyboardShortcut("f", modifiers: .command).hidden())
        } detail: {
            if !query.isEmpty {
                SearchResults(query: query)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            Text(model.page.title).font(.title2.bold())
                            page(model.page)
                        }
                        .padding(24)
                        .frame(maxWidth: 620, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onAppear { scroll(proxy) }
                    .onChange(of: model.anchor) { _, _ in scroll(proxy) }
                }
            }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard let a = model.anchor else { return }
        DispatchQueue.main.async {
            withAnimation { proxy.scrollTo(a, anchor: .top) }
            model.anchor = nil
        }
    }

    @ViewBuilder func page(_ p: SettingsPage) -> some View {
        switch p {
        case .general: GeneralPage()
        case .panel: PanelPage()
        case .appearance: AppearancePage()
        case .control: ControlPage()
        case .sound: SoundPage()
        case .displays: DisplaysPage()
        case .shortcuts: ShortcutsPage()
        case .controllers: ControllersPage()
        case .deviceGuard: GuardPage()
        case .permissions: PermissionsPage()
        case .about: AboutPage()
        }
    }
}

/// Settings search results across every page (R-10).
struct SearchResults: View {
    @EnvironmentObject var model: SettingsModel
    let query: String
    var body: some View {
        let results = SettingsSearch.search(query)
        VStack(alignment: .leading, spacing: 10) {
            Text("Search Results").font(.title2.bold()).padding([.horizontal, .top], 24)
            if results.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.title).foregroundStyle(.tertiary)
                    Text(SettingsSearch.noResults).font(.headline).foregroundStyle(.secondary)
                    Text("Try another word, such as “MIDI” or “step”.").font(.callout).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(results) { e in
                    Button { model.open(e) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: (SettingsPage(rawValue: e.page) ?? .general).symbol).frame(width: 20).foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.label)
                                Text("\(SettingsSearch.pageTitle(e.page)) › \(e.group)").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// A titled group of settings.
struct SettingsGroup<Content: View>: View {
    let title: String
    var footer: String? = nil
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            VStack(alignment: .leading, spacing: 10) { content() }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
            if let footer { Text(footer).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
        .id(title)   // search results scroll here (R-10)
    }
}

// MARK: Pages

struct GeneralPage: View {
    @EnvironmentObject var state: AppState
    @State private var loginItem = SMAppService.mainApp.status == .enabled
    var body: some View {
        SettingsGroup(title: "Startup", footer: "Keep this on: when the app quits, macOS goes back to one speaker and apps' own volume.") {
            Toggle("Launch at login", isOn: Binding(get: { loginItem }, set: { on in
                do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch {}
                loginItem = SMAppService.mainApp.status == .enabled
            }))
        }
        SettingsGroup(title: "Updates", footer: "Automatic checks run at launch and once a day, and say once per version when there's a new one (a notification, or a window when notifications are off).") {
            Toggle("Check for updates automatically", isOn: $state.ui.checkUpdates)
            Button("Check Now") { Updater.check(interactive: true) }
        }
        MenuBarSettings()
        SettingsGroup(title: "Introduction") {
            Button("Show the Panel Tour Again") { state.ui.showIntro = true; (NSApp.delegate as? AppDelegate)?.panel.show() }
        }
    }
}

struct PanelPage: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        SettingsGroup(title: "Size") {
            Picker("Panel size", selection: $state.ui.size) { ForEach(PanelSize.allCases) { Text($0.title).tag($0) } }
            if state.ui.size == .custom {
                HStack { Text("Scale"); Slider(value: $state.ui.customScale, in: 0.8...1.5); Text(percent(state.ui.customScale)).monospacedDigit() }
            }
            Picker("Navigation", selection: Binding(get: { state.ui.segmentedNavigation.map { $0 ? 1 : 2 } ?? 0 },
                                                    set: { state.ui.segmentedNavigation = $0 == 0 ? nil : $0 == 1 })) {
                Text("Follow Panel Size").tag(0); Text("Segmented").tag(1); Text("Tabs").tag(2)
            }
            Picker("Numbers beside sliders", selection: $state.ui.readouts) { ForEach(Readout.allCases) { Text($0.title).tag($0) } }
            Toggle("Hide the output list (keep only the overview slider)", isOn: $state.ui.hideOutputList)
        }
        SettingsGroup(title: "Cards", footer: "Star a card to show it in Favorites. Drag to reorder; the order is shared by every tab.") {
            List {
                ForEach(state.ui.cardOrder) { card in
                    HStack {
                        Toggle("", isOn: Binding(get: { !state.ui.hiddenCards.contains(card) },
                                                 set: { on in if on { state.ui.hiddenCards.remove(card) } else { state.ui.hiddenCards.insert(card) } }))
                            .labelsHidden()
                        Text(card.title)
                        Spacer()
                        Picker("", selection: Binding(get: { state.ui.rowLayouts[card] ?? .follow }, set: { state.ui.rowLayouts[card] = $0 })) {
                            ForEach(RowLayout.allCases) { Text($0.title).tag($0) }
                        }.labelsHidden().frame(width: 150)
                        Button { if state.ui.favorites.contains(card) { state.ui.favorites.remove(card) } else { state.ui.favorites.insert(card) } } label: {
                            Image(systemName: state.ui.favorites.contains(card) ? "star.fill" : "star").foregroundStyle(.yellow)
                        }.buttonStyle(.plain).help("Show in Favorites")
                    }
                }
                .onMove { state.ui.cardOrder.move(fromOffsets: $0, toOffset: $1) }
            }
            .frame(height: CGFloat(state.ui.cardOrder.count) * 30 + 10)
        }
    }
}

struct AppearancePage: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        SettingsGroup(title: "Look") {
            Picker("Appearance", selection: $state.ui.appearance) { ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) } }
            Picker("Accent", selection: $state.ui.accent) { ForEach(AccentStyle.allCases) { Text($0.title).tag($0) } }
            if state.ui.accent != .system {
                ColorPicker("Colour", selection: hexBinding(\.accentHex))
                if state.ui.accent == .gradient { ColorPicker("Second colour", selection: hexBinding(\.accentHex2)) }
            }
            Picker("Header effect", selection: $state.ui.seasonal) { ForEach(SeasonalEffect.allCases) { Text($0.title).tag($0) } }
        }
        SettingsGroup(title: "Menu bar icon", footer: "More icons unlock as you listen.") {
            Picker("Icon", selection: Binding(get: { state.effectiveMenuIcon }, set: { if state.stats.isUnlocked($0) { state.ui.menuIcon = $0 } })) {
                ForEach(MenuIcon.allCases.filter { $0.unlockHours == nil }) { i in Label(i.title, systemImage: i.symbol).tag(i) }
                Divider()
                ForEach(MenuIcon.unlockable) { i in
                    if let h = state.stats.hoursToUnlock(i) {
                        Label("\(i.title) (\(h) more \(h == 1 ? "hour" : "hours") to unlock)", systemImage: "lock").tag(i).disabled(true)
                    } else {
                        Label(i.title, systemImage: i.symbol).tag(i)
                    }
                }
            }
            IconShelf()
            Text(state.stats.progressLine).font(.caption).foregroundStyle(.secondary)
        }
        ListeningStatsCard()
        SettingsGroup(title: "Volume & Brightness HUD") {
            Toggle("Show the HUD", isOn: $state.ui.hudEnabled)
            Toggle("List each speaker or display in the HUD", isOn: $state.ui.hudDetail)
        }
        SettingsGroup(title: "Automatic notices", footer: "The preset's name shows briefly in the middle of the screen when you switch presets with a shortcut, a controller or the menu bar menu.") {
            Toggle("Show a notice when Device Guard puts something back", isOn: $state.soundSettings.guardSettings.showNotice)
            Toggle("Show a hint when switching presets", isOn: $state.ui.presetHint)
        }
    }

    func hexBinding(_ kp: WritableKeyPath<UISettings, String>) -> Binding<Color> {
        Binding(get: { Color(hex: state.ui[keyPath: kp]) }, set: { c in
            let n = NSColor(c).usingColorSpace(.sRGB) ?? .systemBlue
            state.ui[keyPath: kp] = String(format: "#%02X%02X%02X", Int(n.redComponent * 255), Int(n.greenComponent * 255), Int(n.blueComponent * 255))
        })
    }
}

struct ControlPage: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        SettingsGroup(title: "Adjustment step", footer: "Used by the volume keys, scrolling and shortcuts. Hold Shift-Option for quarter steps. Each speaker can have its own step (right-click it in the panel).") {
            Picker("Step", selection: $state.soundSettings.step) {
                Text("6%").tag(0.0625); Text("3%").tag(0.03); Text("1%").tag(0.01)
            }.pickerStyle(.segmented)
            Toggle("Scroll to adjust volume (over the menu bar icon and panel rows)", isOn: $state.ui.scrollToAdjust)
        }
        SettingsGroup(title: "HUD") {
            Picker("Position", selection: $state.ui.hudPosition) { ForEach(HUDPosition.allCases) { Text($0.title).tag($0) } }
            Toggle("Hide the HUD over full-screen apps", isOn: $state.ui.hudHideInFullScreen)
        }
        PrepareProcessingSettings()
        DisplayControlSettings()
    }
}

/// Prepare Audio Processing, per output (D-10).
struct PrepareProcessingSettings: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        SettingsGroup(title: "Prepare Audio Processing",
                      footer: "Keeps an output ready for processing, so turning effects on or adding it to a group of outputs causes no short gap. It adds a little latency and keeps the sound engine running while the output is connected. Effects and plug-ins work without it.") {
            let outs = state.sound.visibleOutputs
            if outs.isEmpty { Text("No outputs connected.").foregroundStyle(.secondary) }
            ForEach(outs) { d in
                Toggle(state.sound.name(d.uid), isOn: Binding(get: { state.sound.deviceSettings(d.uid).prepareProcessing },
                                                               set: { state.sound.setPrepareProcessing(d.uid, $0) }))
            }
            if !state.sound.canProcess { Text("Needs System Audio Recording (Settings › Permissions).").font(.caption).foregroundStyle(.orange) }
            if let hint = state.sound.prepareHint { Text(hint).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

struct SoundPage: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        SettingsGroup(title: "Several speakers", footer: "Bluetooth and AirPlay speakers play later than wired ones. Lining up delays the faster speakers to match (it can't make a slow one faster). Needs System Audio Recording.") {
            Toggle("Line up speakers automatically", isOn: Binding(get: { state.sound.settings.autoAlign }, set: { state.sound.settings.autoAlign = $0; state.sound.applyRouting() }))
            if let note = state.sound.alignmentNote { Text(note).font(.caption).foregroundStyle(.secondary) }
            Picker("Speaker layout", selection: Binding(get: { state.sound.settings.layout }, set: { state.sound.setLayout($0) })) {
                ForEach(SpeakerLayout.allCases) { Text($0.title).tag($0) }
            }
            Toggle("List outputs that aren't connected", isOn: $state.soundSettings.showOfflineOutputs)
        }
        AlertSoundSettings()
        SettingsGroup(title: "Apps") {
            Toggle("Keep apps listed when they stop playing", isOn: $state.soundSettings.keepIdleApps)
            Button("Reset All Apps to Normal") { state.sound.resetAllApps() }
                .help("100% volume, no boost, play on the selected speakers, no effects. Also clears the recording indicator.")
        }
        SettingsGroup(title: "Bluetooth headphones", footer: "While a Bluetooth headset's microphone is in use, macOS drops its sound to mono call quality. This keeps the microphone on a built-in or wired one instead.") {
            Toggle("Keep headphones in high quality (use the built-in microphone)", isOn: $state.soundSettings.keepHeadphonesHQ)
            BluetoothLockConflictNote()
        }
        PlaybackSettings()
    }
}

/// Alert sounds and sound effects (B-20).
struct AlertSoundSettings: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        let s = state.sound
        let choices = s.outputs.map(\.uid) + (s.settings.alertOutput.map { s.isConnected($0) ? [] : [$0] } ?? [])
        SettingsGroup(title: "Alert sounds and sound effects", footer: "macOS plays alerts, notifications and interface sounds on their own output, at their own volume.") {
            Picker("Play on", selection: Binding(get: { s.alertTarget }, set: { s.setAlertTarget($0) })) {
                Text("The selected speaker").tag(AlertTarget.followSound)
                Text("macOS's choice").tag(AlertTarget.system)
                Divider()
                ForEach(choices, id: \.self) { uid in
                    Text(s.isConnected(uid) ? s.name(uid) : "\(s.name(uid)) (Offline output)").tag(AlertTarget.device(uid))
                }
            }
            if let d = s.alertDevice, s.alertTarget == .system { Text("Now: \(s.name(d))").font(.caption).foregroundStyle(.secondary) }
            if let v = s.alertVolume {
                HStack {
                    Text("Alert volume")
                    Slider(value: Binding(get: { Double(v) }, set: { s.setAlertVolume(Float($0)) }), in: 0...1)
                    Text("\(Int((v * 100).rounded()))%").monospacedDigit().frame(width: 40, alignment: .trailing)
                }
            } else {
                Text("macOS's alert volume can't be read here.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { s.refreshAlertVolume() }
    }
}

struct GuardPage: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        let g = $state.soundSettings.guardSettings
        SettingsGroup(title: "Keep my choices", footer: "When macOS or another app (a video call, a newly connected headset) changes these, Device Guard puts them back. Changes you make in this app become the new choice.") {
            Toggle("Lock output device", isOn: g.lockOutput)
            Toggle("Lock microphone", isOn: g.lockInput)
            BluetoothLockConflictNote()
            Toggle("Lock volume", isOn: g.lockVolume)
        }
        SettingsGroup(title: "Output priority", footer: "With the output locked, the highest connected speaker in this list is used. Drag to reorder.") {
            PriorityList(uids: g.priority, all: state.sound.outputs.map(\.uid) + state.sound.offlineOutputs)
        }
        SettingsGroup(title: "Microphone priority") {
            PriorityList(uids: g.inputPriority, all: state.sound.inputs.map(\.uid))
        }
    }
}

/// G-06: Lock microphone on a Bluetooth headset mic can't work with "Keep headphones in high quality".
struct BluetoothLockConflictNote: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        if let uid = state.sound.bluetoothLockConflict {
            VStack(alignment: .leading, spacing: 6) {
                Label("The locked microphone, \(state.sound.name(uid)), is a Bluetooth headset's. “Keep headphones in high quality” switches away from it, so Lock microphone can't keep it.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true)
                Button("Turn Off “Keep Headphones in High Quality”") { state.sound.resolveBluetoothLockConflict() }
            }
        }
    }
}

struct PriorityList: View {
    @EnvironmentObject var state: AppState
    @Binding var uids: [String]
    let all: [String]
    var body: some View {
        let missing = all.filter { !uids.contains($0) }
        if uids.isEmpty {
            Text("Empty. Add devices in the order you prefer them.").foregroundStyle(.secondary).font(.callout)
        } else {
        List {
            ForEach(uids, id: \.self) { uid in
                HStack {
                    Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                    Text(state.sound.name(uid)).foregroundStyle(state.sound.isConnected(uid) ? .primary : .secondary)
                    if !state.sound.isConnected(uid) { Text("(Offline output)").font(.caption).foregroundStyle(.tertiary) }
                    Spacer()
                    Button { uids.removeAll { $0 == uid } } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain)
                }
            }
            .onMove { uids.move(fromOffsets: $0, toOffset: $1) }
        }
        .frame(height: CGFloat(max(1, uids.count)) * 28 + 10)
        }
        if let off = state.sound.offlineSummary(uids) { Text(off).font(.caption).foregroundStyle(.secondary) }
        if !missing.isEmpty {
            Menu("Add") { ForEach(missing, id: \.self) { uid in Button(state.sound.name(uid)) { uids.append(uid) } } }.fixedSize()
        }
    }
}

struct PermissionsPage: View {
    @EnvironmentObject var state: AppState
    @State private var tick = 0
    var body: some View {
        let audio = AudioCapturePermission.state
        let _ = tick
        SettingsGroup(title: "System Audio Recording", footer: "Used for per-app volume and speakers, effects, lining up speakers and Input Mix. Sound is processed in memory only; nothing is recorded or sent anywhere. macOS shows its recording indicator while this is in use.") {
            status(audio == .granted, audio == .denied ? "Not allowed" : audio == .unknown ? "Not asked yet" : "Allowed")
            HStack {
                Button("Ask") { AudioCapturePermission.request { _ in tick += 1; state.sound.applyRouting() } }
                Button("Open System Settings") { NSWorkspace.shared.open(AudioCapturePermission.settingsURL) }
            }
        }
        SettingsGroup(title: "Accessibility", footer: "Used for the volume and brightness keys in Full Compatibility mode (Settings › Shortcuts). Without it, choose “No Permission Needed” there, or the keys work the normal macOS way. Shortcuts you set in Settings › Shortcuts don't need it.") {
            status(MediaKeys.trusted, MediaKeys.trusted ? "Allowed" : "Not allowed")
            HStack {
                Button("Ask") { MediaKeys.requestAccess() }
                Button("Open System Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!) }
            }
        }
        NotificationPermissionSettings()
        SettingsGroup(title: "Automation", footer: "Used to show and control what Music and Spotify are playing, and to pause them for calls. macOS asks the first time.") {
            Text("Asked per app when needed.").foregroundStyle(.secondary)
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in tick += 1 }
    }

    func status(_ ok: Bool, _ text: String) -> some View {
        Label(text, systemImage: ok ? "checkmark.circle.fill" : "xmark.circle").foregroundStyle(ok ? .green : .orange)
    }
}

struct AboutPage: View {
    @EnvironmentObject var state: AppState
    @State private var clicks: [Date] = []
    @State private var notices = ""
    var body: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                .onTapGesture { diagnosticsGesture() }
            VStack(alignment: .leading) {
                Text(Brand.name).font(.title3.bold())
                Text("Version \(Brand.version)").foregroundStyle(.secondary).textSelection(.enabled)
                Text("Free, from Grabwell Utilities. Sound and screens, under one menu bar icon.").font(.callout)
            }
        }
        SettingsGroup(title: "Help") {
            HStack {
                if !Brand.homePage.isEmpty { Button("Website") { NSWorkspace.shared.open(URL(string: Brand.homePage)!) } }
                Button("Copy Version") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString("\(Brand.name) \(Brand.version), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)", forType: .string) }
            }
        }
        DiagnosticModeSettings()
        SettingsGroup(title: "Credits and licences") {
            HStack(spacing: 8) {
                if let logo = CorrectionBrowser.logo { Image(nsImage: logo).resizable().aspectRatio(contentMode: .fit).frame(width: 26, height: 26) }
                Text("Headphone corrections: \(CorrectionBrowser.catalogueLine).").font(.caption).fixedSize(horizontal: false, vertical: true)
                Link("OPRA", destination: URL(string: "https://github.com/opra-project/OPRA")!).font(.caption)
            }
            ScrollView { Text(notices).font(.system(size: 10, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                .frame(height: 160)
        }
        .onAppear {
            let code = (Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt")).flatMap { try? String(contentsOf: $0) }
                ?? "Display control builds on Crisp (MIT licence) by Didrik Galteland, which began as a fork of FreeDisplay (MIT) by huberdf."
            // The headphone correction catalogue (D-03): OPRA, CC BY-SA 4.0.
            let opra = Bundle.main.url(forResource: "NOTICE", withExtension: "txt", subdirectory: "OPRA").flatMap { try? String(contentsOf: $0) }
                ?? "Headphone correction presets: OPRA (https://github.com/opra-project/OPRA), CC BY-SA 4.0. Each preset is credited to its creator."
            notices = opra + "\n\n" + code
        }
    }

    /// Ten clicks on the icon, each within 2 seconds of the last, turn diagnostics on or off.
    func diagnosticsGesture() {
        let now = Date()
        clicks = clicks.filter { now.timeIntervalSince($0) < 2 * Double(clicks.count + 1) }
        if let last = clicks.last, now.timeIntervalSince(last) > 2 { clicks = [] }
        clicks.append(now)
        if clicks.count >= 10 { clicks = []; state.diagnostics.toggle() }
    }
}
