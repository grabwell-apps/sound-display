import Foundation

// Key takeover (J-14): how the keyboard's volume and brightness keys come to this app, and when they go back to
// macOS (Q-23). Two ways, both behind `KeyTakeoverBackend` so the rules here are tested with fakes:
// - Full Compatibility: an event tap on the system's media-key events (needs Accessibility; the app's way since M1).
// - No Permission Needed: each keyboard's own key mapping (the per-keyboard "UserKeyMapping" that `hidutil` and the
//   Modifier Keys settings use) turns the media keys into otherwise unused F13–F20 keys, which the app takes as
//   ordinary global hotkeys. Neither needs a permission prompt. The original keys do nothing else while mapped.

/// The keyboard's volume and brightness keys.
public enum MediaKey: String, CaseIterable, Codable, Sendable {
    case volumeUp, volumeDown, mute, brightnessUp, brightnessDown
    public var isVolume: Bool { self == .volumeUp || self == .volumeDown || self == .mute }
    /// Held keys step again and again (mute doesn't).
    public var repeats: Bool { self != .mute }
    public static let volumeKeys: Set<MediaKey> = [.volumeUp, .volumeDown, .mute]
    public static let brightnessKeys: Set<MediaKey> = [.brightnessUp, .brightnessDown]
}

public enum KeyTakeoverMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case noPermission, fullCompatibility
    public var id: String { rawValue }
    public var title: String { self == .noPermission ? "No Permission Needed" : "Full Compatibility (Accessibility)" }
}

public struct KeyTakeoverPrefs: Codable, Equatable, Sendable {
    /// Full Compatibility stays the default until the other way is checked on real keyboards.
    public var mode: KeyTakeoverMode = .fullCompatibility
    public var volumeKeys = true
    public var brightnessKeys = true
    public init() {}
    /// The keys the switches ask for.
    public var keys: Set<MediaKey> {
        (volumeKeys ? MediaKey.volumeKeys : []).union(brightnessKeys ? MediaKey.brightnessKeys : [])
    }
}

extension KeyTakeoverPrefs {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        mode = c(.mode, mode); volumeKeys = c(.volumeKeys, volumeKeys); brightnessKeys = c(.brightnessKeys, brightnessKeys)
    }
}

/// Why the keys are with macOS for now (Q-23). Control comes back when the reason ends.
public enum KeyHandBack: String, Hashable, CaseIterable, Sendable {
    case screenLocked, asleep, recordingShortcut, otherUser
    public var text: String {
        switch self {
        case .screenLocked: return "the screen is locked"
        case .asleep: return "the Mac is going to sleep"
        case .recordingShortcut: return "a shortcut is being recorded"
        case .otherUser: return "another user is using the Mac"
        }
    }
}

/// What a way of taking the keys managed.
public struct KeyEngagement: Equatable, Sendable {
    /// Keys that come to this app now.
    public var active: Set<MediaKey> = []
    /// Keys another key mapping already uses on some keyboards (left alone there).
    public var inUseElsewhere: Set<MediaKey> = []
    /// Some keyboards didn't take the mapping.
    public var keyboardsRejected = false
    /// Fewer free F13–F20 keys than keys to take.
    public var notEnoughFreeKeys = false
    /// Full Compatibility without Accessibility.
    public var needsPermission = false
    public init() {}
}

/// A way to take over the keys.
@MainActor public protocol KeyTakeoverBackend: AnyObject {
    /// Each press (down) and release (up) of a taken key; returns true when the app used it (else, where the
    /// backend can, macOS gets the key).
    var onKey: ((MediaKey, _ down: Bool, _ fine: Bool) -> Bool)? { get set }
    /// Called when the backend becomes able to take keys it couldn't before (e.g. Accessibility was allowed).
    var onReady: (() -> Void)? { get set }
    /// Whether held keys arrive again and again by themselves (macOS's key repeat).
    var repeatsKeys: Bool { get }
    /// Takes these keys (replacing what it had) and says what worked.
    func engage(_ keys: Set<MediaKey>) -> KeyEngagement
    /// Gives every key back to macOS at once.
    func release()
}

/// Decides which keys to take, hands them back on lock, sleep, shortcut recording and keyboard changes (Q-23),
/// repeats held keys for backends that don't, and words the status lines.
@MainActor
public final class KeyTakeover: ObservableObject {
    @Published public private(set) var engagement = KeyEngagement()
    @Published public private(set) var handBack: Set<KeyHandBack> = []
    @Published public private(set) var prefs = KeyTakeoverPrefs()
    /// Keys the app can act on now (e.g. no brightness keys while no display can be adjusted). Others stay with macOS.
    public private(set) var available: Set<MediaKey> = Set(MediaKey.allCases)
    private let backends: [KeyTakeoverMode: KeyTakeoverBackend]
    private var engagedMode: KeyTakeoverMode?
    private var askedFor: Set<MediaKey> = []

    /// Whether a key can be acted on right now; when not, it's passed to macOS where possible.
    public var canHandle: (MediaKey) -> Bool = { _ in true }
    /// Acts on a key press.
    public var perform: (MediaKey, _ fine: Bool) -> Void = { _, _ in }

    /// The key being held and repeated by this app (backends without key repeat).
    public private(set) var held: MediaKey?
    private var heldFine = false
    private var repeatTimer: Timer?
    public var repeatDelay: TimeInterval = 0.4
    public var repeatInterval: TimeInterval = 0.08

    public init(backends: [KeyTakeoverMode: KeyTakeoverBackend]) {
        self.backends = backends
        for b in backends.values {
            b.onKey = { [weak self] k, down, fine in self?.key(k, down: down, fine: fine) ?? false }
            b.onReady = { [weak self] in self?.refresh(force: true) }
        }
    }

    /// The keys to take now: the switches, limited to what can be acted on.
    public var wanted: Set<MediaKey> { prefs.keys.intersection(available) }

    public func apply(_ p: KeyTakeoverPrefs, available: Set<MediaKey>) {
        let changed = p != prefs || available != self.available
        prefs = p
        self.available = available
        if changed || engagedMode == nil { refresh() }
    }

    /// A reason to hand the keys back starts or ends.
    public func setHandBack(_ reason: KeyHandBack, _ on: Bool) {
        guard on != handBack.contains(reason) else { return }
        if on { handBack.insert(reason) } else { handBack.remove(reason) }
        refresh()
    }

    /// A keyboard came or went: a held key stops repeating at once, and the keys are taken again on the keyboards
    /// there are now.
    public func keyboardsChanged() {
        stopRepeat()
        refresh(force: true)
    }

    /// Takes (or gives back) the keys to match the settings and hand-back reasons.
    public func refresh(force: Bool = false) {
        stopRepeat()
        if let m = engagedMode, m != prefs.mode {
            backends[m]?.release()
            engagedMode = nil
        }
        let target = handBack.isEmpty ? wanted : []
        guard let b = backends[prefs.mode], !target.isEmpty else {
            if let m = engagedMode { backends[m]?.release() }
            engagedMode = nil; askedFor = []
            engagement = KeyEngagement()
            return
        }
        if !force, engagedMode == prefs.mode, askedFor == target, !engagement.needsPermission { return }
        engagement = b.engage(target)
        engagedMode = prefs.mode
        askedFor = target
    }

    /// Gives everything back (on quit).
    public func releaseAll() {
        stopRepeat()
        for b in backends.values { b.release() }
        engagedMode = nil; askedFor = []
        engagement = KeyEngagement()
    }

    /// A key from the backend. True when the app used it.
    func key(_ k: MediaKey, down: Bool, fine: Bool) -> Bool {
        guard handBack.isEmpty, engagement.active.contains(k) else { stopRepeat(); return false }
        guard canHandle(k) else { if held == k { stopRepeat() }; return false }
        let repeatsItself = backends[prefs.mode]?.repeatsKeys ?? true
        if down {
            if !repeatsItself && held == k { return true }
            perform(k, fine)
            if !repeatsItself && k.repeats { startRepeat(k, fine: fine) }
        } else if held == k {
            stopRepeat()
        }
        return true
    }

    private func startRepeat(_ k: MediaKey, fine: Bool) {
        stopRepeat()
        held = k; heldFine = fine
        repeatTimer = Timer.scheduledTimer(withTimeInterval: repeatDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.held == k else { return }
                self.repeatTimer = Timer.scheduledTimer(withTimeInterval: self.repeatInterval, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.repeatStep() }
                }
            }
        }
    }

    private func repeatStep() {
        guard let k = held, handBack.isEmpty, engagement.active.contains(k), canHandle(k) else { stopRepeat(); return }
        perform(k, heldFine)
    }

    /// Stops a held key at once (Q-23: no key keeps repeating after the keys go back).
    public func stopRepeat() {
        repeatTimer?.invalidate(); repeatTimer = nil
        held = nil
    }

    /// What the Shortcuts page says about the keys.
    public var statusLines: [String] {
        if !handBack.isEmpty {
            let why = KeyHandBack.allCases.filter(handBack.contains).map(\.text).joined(separator: ", ")
            return ["No keys currently controlled: they're with macOS while \(why)."]
        }
        var out: [String] = []
        if prefs.keys.isEmpty { return ["No keys currently controlled: both switches are off."] }
        if engagement.needsPermission {
            out.append("Needs Accessibility. Until it's allowed, the keys work the normal macOS way.")
        }
        let vol = engagement.active.intersection(MediaKey.volumeKeys), bright = engagement.active.intersection(MediaKey.brightnessKeys)
        if !vol.isEmpty { out.append("Volume keys active") }
        if !bright.isEmpty { out.append("Brightness keys active") }
        if vol.isEmpty && bright.isEmpty && !engagement.needsPermission { out.append("No keys currently controlled") }
        if prefs.brightnessKeys && available.isDisjoint(with: MediaKey.brightnessKeys) {
            out.append("Brightness keys stay with macOS while no chosen display can be adjusted here.")
        }
        if prefs.volumeKeys && !available.contains(.volumeUp) {
            out.append("Volume keys stay with macOS while the chosen speakers have no volume this app can change.")
        }
        if !engagement.inUseElsewhere.isDisjoint(with: MediaKey.volumeKeys) {
            out.append("Volume keys are in use by another key mapping on some keyboards; those keep it.")
        }
        if !engagement.inUseElsewhere.isDisjoint(with: MediaKey.brightnessKeys) {
            out.append("Brightness keys are in use by another key mapping on some keyboards; those keep it.")
        }
        if engagement.keyboardsRejected { out.append("Some keyboards rejected the mapping. Try Full Compatibility.") }
        if engagement.notEnoughFreeKeys { out.append("Not enough free F-keys (F13–F20) to take every key. Try Full Compatibility.") }
        return out
    }

    /// The "Use Full Compatibility" button is offered when the other way had trouble.
    public var suggestFullCompatibility: Bool {
        prefs.mode == .noPermission && (engagement.keyboardsRejected || engagement.notEnoughFreeKeys || !engagement.inUseElsewhere.isEmpty)
    }
}

// MARK: No Permission Needed: per-keyboard key mapping

/// One entry of a keyboard's key mapping: HID usages written as (usage page << 32) | usage.
public struct HIDKeyMapEntry: Hashable, Codable, Sendable {
    public var src: UInt64
    public var dst: UInt64
    public init(src: UInt64, dst: UInt64) { self.src = src; self.dst = dst }
}

public enum HIDUsage {
    public static func usage(_ page: UInt64, _ u: UInt64) -> UInt64 { page << 32 | u }

    /// The usages a keyboard may send for each key: the consumer page (most keyboards) and, for brightness, Apple's
    /// own top-case and keyboard pages (Apple keyboards), from Apple's published HID usage tables.
    public static func sources(_ k: MediaKey) -> [UInt64] {
        switch k {
        case .volumeUp: return [usage(0x0C, 0xE9)]
        case .volumeDown: return [usage(0x0C, 0xEA)]
        case .mute: return [usage(0x0C, 0xE2)]
        case .brightnessUp: return [usage(0x0C, 0x6F), usage(0xFF, 0x04), usage(0xFF01, 0x20)]
        case .brightnessDown: return [usage(0x0C, 0x70), usage(0xFF, 0x05), usage(0xFF01, 0x21)]
        }
    }
    public static let allSources = Set(MediaKey.allCases.flatMap(sources))

    /// F13…F20 on the keyboard page.
    public static func functionKey(_ n: Int) -> UInt64 { usage(0x07, 0x68 + UInt64(n - 13)) }
    public static let ourTargets = Set((13...20).map(functionKey))

    /// F-keys used, in this order. F14 and F15 are left out: macOS treats them as brightness keys on some keyboards.
    public static let candidateFunctionKeys = [16, 17, 18, 19, 20, 13]

    /// An entry this app makes: a media key to one of F13–F20.
    public static func isOurs(_ e: HIDKeyMapEntry) -> Bool { allSources.contains(e.src) && ourTargets.contains(e.dst) }
    public static func removingOurs(_ m: [HIDKeyMapEntry]) -> [HIDKeyMapEntry] { m.filter { !isOurs($0) } }
}

public struct HIDKeyboardInfo: Equatable, Sendable {
    public var id: UInt64
    public var name: String
    public init(id: UInt64, name: String) { self.id = id; self.name = name }
}

/// The keyboards' key mappings. Real: IOKit's HID event system (MacApp); tests: a fake.
@MainActor public protocol HIDKeyboardSystem: AnyObject {
    func keyboards() -> [HIDKeyboardInfo]
    /// The keyboard's current mapping; nil when it can't be read.
    func mapping(_ id: UInt64) -> [HIDKeyMapEntry]?
    func setMapping(_ id: UInt64, _ m: [HIDKeyMapEntry]) -> Bool
    /// While on, a helper removes this app's entries if the app ends without doing it (a crash).
    func guardAgainstCrash(_ on: Bool)
}

/// F13–F20 as global hotkeys (no permission needed). Real: Carbon hotkeys (MacApp); tests: a fake.
@MainActor public protocol FunctionKeyHotKeys: AnyObject {
    var onKey: ((_ fKey: Int, _ down: Bool, _ fine: Bool) -> Void)? { get set }
    /// No other app (and none of the user's shortcuts) uses this F-key on its own.
    func isFree(_ fKey: Int) -> Bool
    /// Returns the ones that were registered.
    func register(_ fKeys: [Int]) -> [Int]
    func unregisterAll()
}

@MainActor
public final class HIDRemapBackend: KeyTakeoverBackend {
    public var onKey: ((MediaKey, Bool, Bool) -> Bool)?
    public var onReady: (() -> Void)?
    public let repeatsKeys = false
    let system: HIDKeyboardSystem
    let hotKeys: FunctionKeyHotKeys
    /// Which F-key each taken key arrives as.
    public private(set) var assigned: [MediaKey: Int] = [:]

    public init(system: HIDKeyboardSystem, hotKeys: FunctionKeyHotKeys) {
        self.system = system
        self.hotKeys = hotKeys
        hotKeys.onKey = { [weak self] f, down, fine in
            guard let self, let k = self.assigned.first(where: { $0.value == f })?.key else { return }
            _ = self.onKey?(k, down, fine)
        }
    }

    public func engage(_ keys: Set<MediaKey>) -> KeyEngagement {
        hotKeys.unregisterAll()
        assigned = [:]
        var result = KeyEngagement()
        let boards = system.keyboards()
        var current: [UInt64: [HIDKeyMapEntry]] = [:]
        for b in boards { current[b.id] = system.mapping(b.id) ?? [] }
        let base = current.mapValues(HIDUsage.removingOurs)
        // F-keys someone else's mapping uses, on any keyboard, aren't free.
        let usedByOthers = Set(base.values.flatMap { $0.flatMap { [$0.src, $0.dst] } })
        let free = HIDUsage.candidateFunctionKeys.filter { !usedByOthers.contains(HIDUsage.functionKey($0)) && hotKeys.isFree($0) }
        let order = MediaKey.allCases.filter(keys.contains)
        if free.count < order.count { result.notEnoughFreeKeys = true }
        var plan = Dictionary(uniqueKeysWithValues: zip(order, free))
        let registered = Set(hotKeys.register(Array(plan.values).sorted()))
        plan = plan.filter { registered.contains($0.value) }
        if plan.count < order.count { result.notEnoughFreeKeys = true }

        var mapped: Set<MediaKey> = []
        for b in boards {
            let m = base[b.id] ?? []
            var ours: [(MediaKey, HIDKeyMapEntry)] = []
            for k in order {
                guard let f = plan[k] else { continue }
                for src in HIDUsage.sources(k) {
                    if m.contains(where: { $0.src == src }) { result.inUseElsewhere.insert(k) }
                    else { ours.append((k, HIDKeyMapEntry(src: src, dst: HIDUsage.functionKey(f)))) }
                }
            }
            let want = m + ours.map(\.1)
            if want == current[b.id] ?? [] { mapped.formUnion(ours.map(\.0)); continue }
            if system.setMapping(b.id, want), let back = system.mapping(b.id), Set(ours.map(\.1)).isSubset(of: Set(back)) {
                mapped.formUnion(ours.map(\.0))
            } else if !ours.isEmpty {
                result.keyboardsRejected = true
            }
        }
        assigned = plan.filter { mapped.contains($0.key) }
        let unused = Set(plan.values).subtracting(assigned.values)
        if !unused.isEmpty {
            hotKeys.unregisterAll()
            _ = hotKeys.register(Array(assigned.values).sorted())
        }
        result.active = Set(assigned.keys)
        system.guardAgainstCrash(!assigned.isEmpty)
        return result
    }

    public func release() {
        hotKeys.unregisterAll()
        assigned = [:]
        Self.removeLeftovers(system)
        system.guardAgainstCrash(false)
    }

    /// Takes this app's entries out of every keyboard's mapping, leaving everyone else's. Returns how many keyboards
    /// changed. Also used at launch, in case a crash left some behind.
    @discardableResult public static func removeLeftovers(_ system: HIDKeyboardSystem) -> Int {
        var n = 0
        for b in system.keyboards() {
            guard let m = system.mapping(b.id) else { continue }
            let clean = HIDUsage.removingOurs(m)
            if clean != m, system.setMapping(b.id, clean) { n += 1 }
        }
        return n
    }
}

// MARK: What a key does

extension CommandCenter {
    public static func action(for k: MediaKey) -> ControlAction {
        switch k {
        case .volumeUp: return ControlAction(.volumeUp)
        case .volumeDown: return ControlAction(.volumeDown)
        case .mute: return ControlAction(.mute)
        case .brightnessUp: return ControlAction(.brightnessUp)
        case .brightnessDown: return ControlAction(.brightnessDown)
        }
    }

    /// Whether the app can act on this key now; when it can't, the key belongs to macOS.
    public func canHandle(_ k: MediaKey) -> Bool {
        let s = state.sound
        switch k {
        case .volumeUp, .volumeDown: return !s.activeGroup.compactMap(s.volume).isEmpty
        case .mute: return !s.activeGroup.isEmpty
        case .brightnessUp, .brightnessDown: return state.display.keysCanAdjust
        }
    }

    /// The keys that can be acted on now.
    public var availableMediaKeys: Set<MediaKey> { Set(MediaKey.allCases.filter(canHandle)) }

    /// A volume or brightness key press. Returns what changed, for the HUD.
    @discardableResult public func press(_ k: MediaKey, fine: Bool) -> String? {
        perform(Self.action(for: k), fine: k == .mute ? false : fine)
    }
}
