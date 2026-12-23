import Foundation
import Combine
import CoreGraphics
import DisplayCore
import SoundCore

public struct DisplaySettings: Codable, Equatable, Sendable {
    /// The user's brightness: 0…1, or up to 2 with upscaling (0–15% is software dimming when Extra Dim is on).
    public var level: Double?
    public var name: String?
    public var hidden = false
    public var icon: String?
    public var step: Double?
    /// Brightness above 100% allowed for this display.
    public var upscale = false
    /// Offset from the built-in display when following it.
    public var followOffset: Double = 0
    public init() {}
}

public struct VirtualDisplaySpec: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID = UUID()
    public var name: String
    public var width: Int
    public var height: Int
    public var refreshRate: Double = 60
    public var hiDPI = true
    public init(name: String, width: Int, height: Int, refreshRate: Double = 60, hiDPI: Bool = true) {
        self.name = name; self.width = width; self.height = height; self.refreshRate = refreshRate; self.hiDPI = hiDPI
    }
}

public struct DisplayPrefs: Codable, Equatable, Sendable {
    public var enabled = true
    public var displays: [String: DisplaySettings] = [:]
    /// Displays the group slider and brightness keys move (uuids). At least one stays.
    public var group: [String] = []
    public var followBuiltIn = false
    public var extraDim = true
    public var technique: UpscaleTechnique = .gamma
    public var step = 0.0625
    public var virtuals: [VirtualDisplaySpec] = []
    public var order: [String] = []
    public init() {}
}

extension DisplaySettings {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        level = c(.level, level); name = c(.name, name); hidden = c(.hidden, hidden); icon = c(.icon, icon); step = c(.step, step)
        upscale = c(.upscale, upscale); followOffset = c(.followOffset, followOffset)
    }
}

extension DisplayPrefs {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        enabled = c(.enabled, enabled); displays = c(.displays, displays); group = c(.group, group)
        followBuiltIn = c(.followBuiltIn, followBuiltIn); extraDim = c(.extraDim, extraDim); technique = c(.technique, technique)
        step = c(.step, step); virtuals = c(.virtuals, virtuals); order = c(.order, order)
    }
}

/// Brightness, modes and screens: shared by the panel, keys, presets, the command line and controllers.
@MainActor
public final class DisplayModel: ObservableObject {
    public let system: DisplaySystem
    private let store: SettingsStore<DisplayPrefs>
    @Published public private(set) var displays: [DisplayInfo] = []
    @Published public private(set) var disconnected: [DisplayInfo] = []
    @Published public var prefs: DisplayPrefs { didSet { if prefs != oldValue { store.save(prefs) } } }
    /// A mode change waiting for Keep; it goes back by itself at `deadline`.
    @Published public private(set) var pendingMode: PendingMode?
    private var revertTimer: Timer?
    private var followTimer: Timer?
    private var lastBuiltIn: Double?
    private var virtualIDs: [UUID: CGDirectDisplayID] = [:]
    /// Virtual displays other features own: not saved in `prefs.virtuals`.
    private var extraVirtuals: Set<CGDirectDisplayID> = []

    public struct PendingMode: Equatable {
        public var uuid: String
        public var previous: DisplayMode
        public var deadline: Date
    }

    /// Where the hardware range starts on the slider when Extra Dim is on: below it the picture is dimmed in software.
    public static let hardwareFloor = 0.15
    public static let revertSeconds: TimeInterval = 15

    public init(system: DisplaySystem, defaults: UserDefaults = .standard) {
        self.system = system
        store = SettingsStore(defaults: defaults, key: "Displays")
        prefs = store.load(DisplayPrefs())
        system.onChange = { [weak self] in self?.refresh() }
        for v in prefs.virtuals { if let id = system.createVirtualDisplay(name: v.name, width: v.width, height: v.height, refreshRate: v.refreshRate, hiDPI: v.hiDPI) { virtualIDs[v.id] = id } }
        refresh(initial: true)
        updateFollowTimer()
    }

    public func shutdown() {
        system.restoreAll()
        for (_, id) in virtualIDs { system.destroyVirtualDisplay(id) }
        for id in extraVirtuals { system.destroyVirtualDisplay(id) }
    }

    // MARK: Lists

    public func display(_ uuid: String) -> DisplayInfo? { displays.first { $0.uuid == uuid } }
    public func settings(_ uuid: String) -> DisplaySettings { prefs.displays[uuid] ?? DisplaySettings() }
    public func edit(_ uuid: String, _ change: (inout DisplaySettings) -> Void) {
        var s = settings(uuid); change(&s); prefs.displays[uuid] = s
    }
    public func name(_ uuid: String) -> String { settings(uuid).name ?? display(uuid)?.name ?? disconnected.first { $0.uuid == uuid }?.name ?? uuid }
    public var visible: [DisplayInfo] {
        displays.filter { !settings($0.uuid).hidden }.sorted { a, b in
            let ia = prefs.order.firstIndex(of: a.uuid) ?? .max, ib = prefs.order.firstIndex(of: b.uuid) ?? .max
            return ia != ib ? ia < ib : (a.isBuiltIn ? 0 : 1, a.name) < (b.isBuiltIn ? 0 : 1, b.name)
        }
    }
    public var hidden: [DisplayInfo] { displays.filter { settings($0.uuid).hidden } }
    public var activeGroup: [String] { prefs.group.filter { display($0) != nil } }
    public func isInGroup(_ uuid: String) -> Bool { activeGroup.contains(uuid) }

    public func toggleGroup(_ uuid: String) {
        if isInGroup(uuid) {
            guard activeGroup.count > 1 else { return }
            prefs.group.removeAll { $0 == uuid }
        } else if display(uuid) != nil {
            prefs.group.append(uuid)
        }
    }

    public func move(_ uuid: String, up: Bool) {
        var ids = visible.map(\.uuid)
        guard let i = ids.firstIndex(of: uuid) else { return }
        ids.remove(at: i)
        ids.insert(uuid, at: up ? max(0, i - 1) : min(ids.count, i + 1))
        prefs.order = ids + prefs.order.filter { !ids.contains($0) }
    }

    // MARK: Brightness

    /// The highest level the slider reaches for this display (2 = 200% when upscaling is on and supported).
    public func maxLevel(_ uuid: String) -> Double {
        guard let d = display(uuid), d.maxUpscale > 1.01, settings(uuid).upscale else { return 1 }
        return 2
    }

    public func level(_ uuid: String) -> Double { settings(uuid).level ?? 1 }

    /// Sets a display's brightness level and applies it (hardware, software dimming, upscaling).
    public func setLevel(_ uuid: String, _ value: Double) {
        guard let d = display(uuid) else { return }
        let v = max(minLevel(d), min(maxLevel(uuid), value))
        edit(uuid) { $0.level = v }
        apply(d, v)
        if prefs.followBuiltIn, d.isBuiltIn { applyFollow(builtIn: v) }
        if prefs.followBuiltIn, !d.isBuiltIn, let b = displays.first(where: \.isBuiltIn) { edit(uuid) { $0.followOffset = v - level(b.uuid) } }
    }

    func minLevel(_ d: DisplayInfo) -> Double {
        (d.control == .native || d.control == .ddc) && !prefs.extraDim ? Self.hardwareFloor : 0
    }

    /// Turns a level into hardware brightness, software dimming and upscaling.
    public static func split(level: Double, control: BrightnessControl, extraDim: Bool, maxUpscale: Double) -> (hardware: Double?, dim: Double, upscale: Double) {
        let hw = control == .native || control == .ddc
        if level > 1 {
            let up = 1 + (min(level, 2) - 1) * max(0, maxUpscale - 1)
            return (hw ? 1 : nil, 1, up)
        }
        if !hw { return (nil, max(0, level), 1) }
        let floor = hardwareFloor
        if level >= floor || !extraDim { return ((max(level, floor) - floor) / (1 - floor), 1, 1) }
        return (0, max(0, level / floor), 1)
    }

    private func apply(_ d: DisplayInfo, _ v: Double) {
        guard prefs.enabled else { return }
        let p = Self.split(level: v, control: d.control, extraDim: prefs.extraDim, maxUpscale: d.maxUpscale)
        if let h = p.hardware { system.setBrightness(d.id, h) }
        system.setDim(d.id, p.dim)
        system.setUpscale(d.id, p.upscale, technique: prefs.technique)
    }

    /// The group's brightness: the average of its members.
    public var groupLevel: Double {
        let ls = activeGroup.map(level)
        return ls.isEmpty ? 0 : ls.reduce(0, +) / Double(ls.count)
    }

    /// Moves every member of the group by the same amount (capped at 100%: keys, group slider and remotes never upscale).
    public func setGroupLevel(_ value: Double) {
        let target = max(0, min(1, value))
        let delta = target - groupLevel
        for uuid in activeGroup {
            let current = level(uuid)
            setLevel(uuid, target == 0 || target == 1 ? target : min(1, max(current, 0) + delta))
        }
    }

    public func step(_ uuid: String? = nil) -> Double { uuid.flatMap { settings($0).step } ?? prefs.step }

    public func nudgeGroup(up: Bool, fine: Bool = false) {
        let s = step() / (fine ? 4 : 1)
        setGroupLevel(groupLevel + (up ? s : -s))
    }

    public func nudge(_ uuid: String, up: Bool, fine: Bool = false) {
        let s = step(uuid) / (fine ? 4 : 1)
        setLevel(uuid, min(1, level(uuid) + (up ? s : -s)))
    }

    // MARK: Following the built-in display

    public func setFollowBuiltIn(_ on: Bool) {
        prefs.followBuiltIn = on
        if on, let b = displays.first(where: \.isBuiltIn) {
            for d in displays where !d.isBuiltIn { edit(d.uuid) { $0.followOffset = level(d.uuid) - level(b.uuid) } }
        }
        updateFollowTimer()
    }

    private func applyFollow(builtIn: Double) {
        for d in displays where !d.isBuiltIn && !settings(d.uuid).hidden {
            let target = max(0, min(1, builtIn + settings(d.uuid).followOffset))
            edit(d.uuid) { $0.level = target }
            apply(d, target)
        }
    }

    /// The built-in display changes by itself with ambient light: check it every 2 seconds while following.
    private func updateFollowTimer() {
        followTimer?.invalidate(); followTimer = nil
        guard prefs.followBuiltIn else { return }
        followTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollBuiltIn() }
        }
    }

    func pollBuiltIn() {
        guard let b = displays.first(where: \.isBuiltIn), let hw = system.brightness(b.id) else { return }
        let lv = Self.hardwareFloor + hw * (1 - Self.hardwareFloor)
        if let last = lastBuiltIn, abs(last - lv) < 0.01 { return }
        lastBuiltIn = lv
        if level(b.uuid) >= Self.hardwareFloor && level(b.uuid) <= 1 { edit(b.uuid) { $0.level = lv } }
        applyFollow(builtIn: level(b.uuid))
    }

    // MARK: Modes, main display, on and off

    /// Changes resolution / refresh rate. The old mode comes back after 15 seconds unless the user keeps it.
    public func setMode(_ uuid: String, _ mode: DisplayMode) {
        guard let d = display(uuid), let previous = d.currentMode, previous != mode else { return }
        guard system.setMode(d.id, mode) else { return }
        pendingMode = PendingMode(uuid: uuid, previous: previous, deadline: Date().addingTimeInterval(Self.revertSeconds))
        revertTimer?.invalidate()
        revertTimer = Timer.scheduledTimer(withTimeInterval: Self.revertSeconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.revertMode() }
        }
    }

    public func keepMode() {
        revertTimer?.invalidate(); revertTimer = nil
        pendingMode = nil
    }

    public func revertMode() {
        revertTimer?.invalidate(); revertTimer = nil
        guard let p = pendingMode else { return }
        pendingMode = nil
        if let d = display(p.uuid) { system.setMode(d.id, p.previous) }
    }

    /// Modes grouped for the menus: sizes (best refresh first), and rates for the current size.
    public func sizes(_ uuid: String) -> [DisplayMode] {
        guard let d = display(uuid) else { return [] }
        var seen = Set<String>()
        return d.modes.sorted { ($0.width, $0.hiDPI ? 1 : 0, $0.refreshRate) > ($1.width, $1.hiDPI ? 1 : 0, $1.refreshRate) }
            .filter { seen.insert("\($0.width)x\($0.height)\($0.hiDPI)").inserted }
    }

    public func rates(_ uuid: String) -> [DisplayMode] {
        guard let d = display(uuid), let c = d.currentMode else { return [] }
        return d.modes.filter { $0.width == c.width && $0.height == c.height && $0.hiDPI == c.hiDPI }
            .sorted { ($0.refreshRate, $0.isVRR ? 1 : 0) > ($1.refreshRate, $1.isVRR ? 1 : 0) }
    }

    /// The mode with this size and the closest refresh rate to the current one.
    public func mode(_ uuid: String, size: DisplayMode) -> DisplayMode {
        guard let c = display(uuid)?.currentMode else { return size }
        let same = display(uuid)?.modes.filter { $0.width == size.width && $0.height == size.height && $0.hiDPI == size.hiDPI } ?? []
        return same.min { abs($0.refreshRate - c.refreshRate) < abs($1.refreshRate - c.refreshRate) } ?? size
    }

    @discardableResult public func setMain(_ uuid: String) -> Bool {
        guard let d = display(uuid) else { return false }
        return system.setMain(d.id)
    }

    @discardableResult public func disconnect(_ uuid: String) -> Bool {
        guard let d = display(uuid), d.canDisconnect, !d.isMain, displays.count > 1 else { return false }
        return system.disconnect(d.id)
    }

    @discardableResult public func reconnect(_ uuid: String) -> Bool { system.reconnect(uuid: uuid) }

    // MARK: Virtual displays

    @discardableResult public func addVirtual(_ spec: VirtualDisplaySpec) -> Bool {
        guard let id = system.createVirtualDisplay(name: spec.name, width: spec.width, height: spec.height, refreshRate: spec.refreshRate, hiDPI: spec.hiDPI) else { return false }
        virtualIDs[spec.id] = id
        prefs.virtuals.append(spec)
        return true
    }

    public func removeVirtual(_ spec: VirtualDisplaySpec) {
        if let id = virtualIDs.removeValue(forKey: spec.id) { system.destroyVirtualDisplay(id) }
        prefs.virtuals.removeAll { $0.id == spec.id }
    }

    /// A virtual display owned by another feature; `width`/`height` are pixels.
    public func createExtraVirtual(name: String, width: Int, height: Int, hiDPI: Bool) -> CGDirectDisplayID? {
        guard let id = system.createVirtualDisplay(name: name, width: width, height: height, refreshRate: 60, hiDPI: hiDPI) else { return nil }
        extraVirtuals.insert(id)
        return id
    }

    public func destroyExtraVirtual(_ id: CGDirectDisplayID) {
        guard extraVirtuals.remove(id) != nil else { return }
        system.destroyVirtualDisplay(id)
    }

    // MARK: Monitor speakers

    /// The display whose speakers an audio device is (matched by name), when its volume can be set over DDC.
    public func displayForSpeaker(_ device: AudioDevice) -> DisplayInfo? {
        guard device.transport == .hdmi || device.transport == .displayPort || device.transport == .thunderbolt else { return nil }
        let n = device.name.lowercased()
        return displays.first { $0.hasVolume && (n.contains($0.name.lowercased()) || $0.name.lowercased().contains(n)) }
    }

    public func speakerVolume(_ uuid: String) -> Double? { display(uuid).flatMap { system.volume($0.id) } }
    public func setSpeakerVolume(_ uuid: String, _ value: Double) {
        guard let d = display(uuid) else { return }
        system.setVolume(d.id, max(0, min(1, value)))
        objectWillChange.send()
    }

    /// True when the brightness keys have something to change.
    public var keysCanAdjust: Bool { prefs.enabled && activeGroup.contains { display($0)?.control != BrightnessControl.none } }

    // MARK: Following changes

    func refresh(initial: Bool = false) {
        displays = system.displays()
        disconnected = system.disconnectedDisplays()
        if activeGroup.isEmpty {
            prefs.group = displays.filter { $0.control != .none }.map(\.uuid)
        }
        for d in displays {
            // Hardware brightness wins over a remembered level when they disagree (someone used the keys elsewhere).
            let saved = settings(d.uuid).level
            if let hw = system.brightness(d.id), d.control == .native || d.control == .ddc {
                let lv = Self.hardwareFloor + hw * (1 - Self.hardwareFloor)
                if saved == nil || (saved! >= Self.hardwareFloor && saved! <= 1 && abs(saved! - lv) > 0.02) { edit(d.uuid) { $0.level = lv } }
            } else if saved == nil {
                edit(d.uuid) { $0.level = 1 }
            }
            // Re-apply software dimming / upscaling after reconnect or wake (displays forget them).
            let v = level(d.uuid)
            if v < Self.hardwareFloor || v > 1 || d.control == .software { apply(d, v) }
        }
        if let p = pendingMode, display(p.uuid) == nil { keepMode() }
        _ = initial
    }
}
