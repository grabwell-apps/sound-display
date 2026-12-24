import Foundation
import Combine
import SoundCore

/// Listening statistics (A-27), kept only on this Mac (in the app's settings) and never sent anywhere.
public struct ListeningStats: Codable, Equatable, Sendable {
    /// When counting started (first launch with this feature, or the last reset).
    public var since: Date?
    /// Time any app's sound played through the app's outputs.
    public var listeningSeconds: Double = 0
    /// Time two or more outputs played at once.
    public var togetherSeconds: Double = 0
    public var secondsPerOutput: [String: Double] = [:]
    /// Apps given an output of their own (bundle ids).
    public var appsWithOwnOutput: Set<String> = []
    /// Outputs given effects (device uids).
    public var outputsWithEffects: Set<String> = []
    public var shortcutUses = 0
    public var presetsSaved = 0
    /// Menu bar icons unlocked so far (raw values). Kept by "Reset Statistics": they were earned.
    public var unlocked: Set<String> = []
    /// The "every icon collected" message was shown.
    public var allCollectedShown = false
    public init() {}
}

extension ListeningStats {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        since = c(.since, nil); listeningSeconds = c(.listeningSeconds, 0); togetherSeconds = c(.togetherSeconds, 0)
        secondsPerOutput = c(.secondsPerOutput, [:]); appsWithOwnOutput = c(.appsWithOwnOutput, []); outputsWithEffects = c(.outputsWithEffects, [])
        shortcutUses = c(.shortcutUses, 0); presetsSaved = c(.presetsSaved, 0); unlocked = c(.unlocked, []); allCollectedShown = c(.allCollectedShown, false)
    }
}

/// Counts listening time from the app's own view of what plays where, and unlocks menu bar icons with it.
@MainActor
public final class StatsModel: ObservableObject {
    private let store: SettingsStore<ListeningStats>
    @Published public private(set) var stats: ListeningStats { didSet { if stats != oldValue { store.save(stats) } } }
    /// Called when icons unlock (in order), and whether that completed the set.
    public var onUnlock: ((_ icons: [MenuIcon], _ allCollected: Bool) -> Void)?
    private var lastTick: Date?
    /// A longer gap between two looks (sleep, the app paused) isn't counted (the app looks every 30 s).
    public var longestGap: TimeInterval = 90

    public init(defaults: UserDefaults = .standard, now: Date = Date()) {
        store = SettingsStore(defaults: defaults, key: "Statistics")
        stats = store.load(ListeningStats())
        if stats.since == nil { stats.since = now }
    }

    /// The outputs sound is playing on now: the group for apps that follow it (unless it's muted), and each playing
    /// app's own output.
    public static func playingOutputs(_ sound: SoundModel) -> Set<String> {
        var outs = Set<String>()
        for a in sound.apps + sound.ignoredApps where a.isPlaying && !a.settings.muted {
            if !a.settings.ignored, let r = a.settings.route, sound.isConnected(r) {
                if !sound.isMuted(r) { outs.insert(r) }
            } else if !sound.masterMuted {
                outs.formUnion(sound.activeGroup.filter { !sound.isMuted($0) })
            }
        }
        return outs
    }

    /// Adds the time since the last look (the app looks every 30 s) and notes apps with their own output and outputs
    /// with effects.
    public func tick(now: Date, sound: SoundModel) {
        defer { lastTick = now }
        var s = stats
        for (id, a) in sound.settings.apps where a.route != nil && !a.ignored { s.appsWithOwnOutput.insert(id) }
        for (uid, d) in sound.settings.devices where !d.effects.isEmpty { s.outputsWithEffects.insert(uid) }
        if let last = lastTick {
            let dt = now.timeIntervalSince(last)
            let outs = Self.playingOutputs(sound)
            if dt > 0, dt <= longestGap, !outs.isEmpty {
                s.listeningSeconds += dt
                if outs.count >= 2 { s.togetherSeconds += dt }
                for uid in outs { s.secondsPerOutput[uid, default: 0] += dt }
            }
        }
        let fresh = MenuIcon.unlockable.filter { i in !s.unlocked.contains(i.rawValue) && s.listeningSeconds >= (i.unlockHours ?? 0) * 3600 }
        for i in fresh { s.unlocked.insert(i.rawValue) }
        var completed = false
        if MenuIcon.unlockable.allSatisfy({ s.unlocked.contains($0.rawValue) }), !s.allCollectedShown {
            s.allCollectedShown = true
            completed = true
        }
        stats = s
        if !fresh.isEmpty || completed { onUnlock?(fresh, completed) }
    }

    public func countShortcut() { stats.shortcutUses += 1 }
    public func countPresetSaved() { stats.presetsSaved += 1 }

    /// "Reset Statistics": every count starts again from now. Icons already unlocked stay unlocked.
    public func reset(now: Date = Date()) {
        var s = ListeningStats()
        s.since = now
        s.unlocked = stats.unlocked
        s.allCollectedShown = stats.allCollectedShown
        stats = s
    }

    // MARK: Icons

    public func isUnlocked(_ icon: MenuIcon) -> Bool { icon.unlockHours == nil || stats.unlocked.contains(icon.rawValue) }
    public var unlockedCount: Int { MenuIcon.unlockable.filter(isUnlocked).count }
    public var allCollected: Bool { MenuIcon.unlockable.allSatisfy(isUnlocked) }

    /// Whole hours of listening still needed for an icon (at least 1 while it's locked); nil once unlocked.
    public func hoursToUnlock(_ icon: MenuIcon) -> Int? {
        guard !isUnlocked(icon), let h = icon.unlockHours else { return nil }
        return max(1, Int(((h * 3600 - stats.listeningSeconds) / 3600).rounded(.up)))
    }

    /// The next icon to unlock, and the line under the icon picker.
    public var nextUnlock: MenuIcon? { MenuIcon.unlockable.first { !isUnlocked($0) } }
    public var progressLine: String {
        if allCollected { return "You've collected every icon. Thanks for listening!" }
        guard let next = nextUnlock, let h = hoursToUnlock(next) else { return "" }
        return "\(h) more \(h == 1 ? "hour" : "hours") of listening to unlock \(next.title)."
    }

    // MARK: The "Your listening" card

    public static func duration(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 1 { return "under a minute" }
        if minutes < 60 { return "\(minutes) min" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    /// Lines for the card, in order: label and value.
    public func lines(name: (String) -> String) -> [(label: String, value: String)] {
        let s = stats
        var out: [(String, String)] = [
            ("Listening", Self.duration(s.listeningSeconds)),
            ("Several outputs at once", Self.duration(s.togetherSeconds)),
        ]
        let top = s.secondsPerOutput.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(3)
        for (uid, secs) in top { out.append(("  \(name(uid))", Self.duration(secs))) }
        out.append(("Apps with their own output", "\(s.appsWithOwnOutput.count)"))
        out.append(("Outputs with effects", "\(s.outputsWithEffects.count)"))
        out.append(("Shortcut uses", "\(s.shortcutUses)"))
        out.append(("Presets saved", "\(s.presetsSaved)"))
        out.append(("Icons unlocked", "\(unlockedCount) of \(MenuIcon.unlockable.count)"))
        return out
    }
}
