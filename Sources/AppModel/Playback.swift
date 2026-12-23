import Foundation
import Combine
import SoundCore

public enum MusicPlayer: String, Codable, CaseIterable, Sendable {
    case music = "com.apple.Music"
    case spotify = "com.spotify.client"
    public var title: String { self == .music ? "Music" : "Spotify" }
}

public struct NowPlaying: Equatable, Sendable {
    public var player: MusicPlayer
    public var title: String
    public var artist: String
    public var album: String
    public var isPlaying: Bool
    public var position: Double
    public var duration: Double
    /// Album art (PNG or JPEG data) when the player gives it.
    public var artwork: Data?
    public init(player: MusicPlayer, title: String, artist: String = "", album: String = "", isPlaying: Bool,
                position: Double = 0, duration: Double = 0, artwork: Data? = nil) {
        self.player = player; self.title = title; self.artist = artist; self.album = album; self.isPlaying = isPlaying
        self.position = position; self.duration = duration; self.artwork = artwork
    }
}

public enum MediaCommand: String, CaseIterable, Sendable { case playPause = "play-pause", play, pause, next, previous }

/// Talks to Music and Spotify. The real one sends Apple Events (MacApp); tests use `FakeMediaController`.
public protocol MediaController: AnyObject {
    /// What's playing or paused in a running player (playing ones first), nil when none is running.
    func nowPlaying() -> NowPlaying?
    func send(_ command: MediaCommand, to player: MusicPlayer)
    func seek(_ player: MusicPlayer, to seconds: Double)
    func playerVolume(_ player: MusicPlayer) -> Int?
    func setPlayerVolume(_ player: MusicPlayer, _ value: Int)
    /// Presses the keyboard's play/pause, next or previous key (for browsers and other apps).
    func systemMediaKey(_ command: MediaCommand)
    /// Brings an app forward.
    func open(bundleID: String)
}

public final class FakeMediaController: MediaController {
    public var current: NowPlaying?
    public var volumes: [MusicPlayer: Int] = [.music: 80, .spotify: 80]
    public private(set) var log: [String] = []
    public init(_ current: NowPlaying? = nil) { self.current = current }
    public func nowPlaying() -> NowPlaying? { current }
    public func send(_ command: MediaCommand, to player: MusicPlayer) {
        log.append("\(command.rawValue) \(player.title)")
        guard current?.player == player else { return }
        switch command {
        case .play: current?.isPlaying = true
        case .pause: current?.isPlaying = false
        case .playPause: current?.isPlaying.toggle()
        case .next, .previous: current?.position = 0
        }
    }
    public func seek(_ player: MusicPlayer, to seconds: Double) { current?.position = seconds; log.append("seek \(Int(seconds))") }
    public func playerVolume(_ player: MusicPlayer) -> Int? { volumes[player] }
    public func setPlayerVolume(_ player: MusicPlayer, _ value: Int) { volumes[player] = value }
    public func systemMediaKey(_ command: MediaCommand) { log.append("key \(command.rawValue)") }
    public func open(bundleID: String) { log.append("open \(bundleID)") }
}

public struct PlaybackPrefs: Codable, Equatable, Sendable {
    /// Fade Music/Spotify out and pause while another app plays sound, then resume (I-02).
    public var stepAside = false
    /// Seconds the sleep timer takes to fade everything out at the end.
    public var sleepFade: Double = 10
    public var lastSleepMinutes = 30
    public init() {}
}

extension PlaybackPrefs {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        stepAside = c(.stepAside, stepAside); sleepFade = c(.sleepFade, sleepFade); lastSleepMinutes = c(.lastSleepMinutes, lastSleepMinutes)
    }
}

/// Now Playing, stepping aside for calls and videos, and the sleep timer.
@MainActor
public final class PlaybackModel: ObservableObject {
    private let sound: SoundModel
    public let media: MediaController
    private let store: SettingsStore<PlaybackPrefs>
    @Published public var prefs: PlaybackPrefs { didSet { if prefs != oldValue { store.save(prefs) } } }
    @Published public private(set) var nowPlaying: NowPlaying?
    /// Another app making sound right now (shown instead of the player when the music is paused, I-01).
    @Published public private(set) var otherApp: AppAudio?
    @Published public private(set) var sleepEnd: Date?
    /// Set while we paused the music for another app.
    @Published public private(set) var steppedAside: (player: MusicPlayer, volume: Int)?
    private var bag: Set<AnyCancellable> = []
    private var sleepTimer: Timer?
    private var fadeTimer: Timer?
    private var resumeWork: DispatchWorkItem?

    public init(sound: SoundModel, media: MediaController, defaults: UserDefaults = .standard) {
        self.sound = sound
        self.media = media
        store = SettingsStore(defaults: defaults, key: "Playback")
        prefs = store.load(PlaybackPrefs())
        sound.$apps.sink { [weak self] apps in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.appsChanged(self?.sound.apps ?? apps) } }
        }.store(in: &bag)
    }

    // MARK: Now Playing

    public func refresh() {
        nowPlaying = media.nowPlaying()
        otherApp = sound.apps.first { $0.isPlaying && !Self.isPlayer($0.bundleID) }
    }

    static func isPlayer(_ bundleID: String) -> Bool { MusicPlayer(rawValue: bundleID) != nil }

    public func command(_ c: MediaCommand) {
        if let p = nowPlaying?.player ?? media.nowPlaying()?.player {
            if steppedAside != nil, c == .play || c == .playPause { cancelStepAside(resume: false) }
            media.send(c, to: p)
        } else {
            media.systemMediaKey(c)
        }
        refresh()
    }

    public func seek(to seconds: Double) {
        guard let p = nowPlaying?.player else { return }
        media.seek(p, to: seconds)
        refresh()
    }

    // MARK: Step aside (I-02)

    func appsChanged(_ apps: [AppAudio]) {
        let others = apps.filter { $0.isPlaying && !Self.isPlayer($0.bundleID) && !$0.settings.ignored }
        otherApp = others.first
        guard prefs.stepAside else { return }
        if !others.isEmpty {
            resumeWork?.cancel(); resumeWork = nil
            if steppedAside == nil, let np = media.nowPlaying(), np.isPlaying {
                let vol = media.playerVolume(np.player) ?? 100
                steppedAside = (np.player, vol)
                fade(np.player, from: vol, to: 0, seconds: 1) { [weak self] in self?.media.send(.pause, to: np.player) }
            }
        } else if steppedAside != nil, resumeWork == nil {
            // Wait a moment so a short silence in a call doesn't bring the music back.
            let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.cancelStepAside(resume: true) } }
            resumeWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.resumeDelay, execute: work)
        }
    }

    nonisolated static let resumeDelay: TimeInterval = 2

    /// Brings the music back (resume) or just forgets it was paused by us (the user pressed play).
    public func cancelStepAside(resume: Bool) {
        resumeWork?.cancel(); resumeWork = nil
        guard let s = steppedAside else { return }
        steppedAside = nil
        if resume, media.nowPlaying()?.isPlaying == false {
            media.setPlayerVolume(s.player, 0)
            media.send(.play, to: s.player)
            fade(s.player, from: 0, to: s.volume, seconds: 1.5)
        } else {
            media.setPlayerVolume(s.player, s.volume)
        }
    }

    private func fade(_ p: MusicPlayer, from: Int, to: Int, seconds: Double, done: (() -> Void)? = nil) {
        fadeTimer?.invalidate()
        let steps = max(1, Int(seconds * 10))
        var i = 0
        media.setPlayerVolume(p, from)
        fadeTimer = Timer.scheduledTimer(withTimeInterval: seconds / Double(steps), repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                i += 1
                self?.media.setPlayerVolume(p, from + (to - from) * i / steps)
                if i >= steps { t.invalidate(); done?() }
            }
        }
    }

    // MARK: Sleep timer (I-03)

    public func startSleep(minutes: Int) {
        prefs.lastSleepMinutes = minutes
        sleepEnd = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepTimer?.invalidate()
        sleepTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(minutes * 60), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.sleepNow() }
        }
    }

    public func cancelSleep() {
        sleepTimer?.invalidate(); sleepTimer = nil
        sleepEnd = nil
    }

    /// Time left, for the countdown beside Settings.
    public func sleepRemaining(at now: Date = Date()) -> TimeInterval? { sleepEnd.map { max(0, $0.timeIntervalSince(now)) } }

    /// The end of the sleep timer: fade every output to silence, pause the music, then mute (volumes are kept for
    /// next time).
    public func sleepNow() {
        cancelSleep()
        let saved = Dictionary(uniqueKeysWithValues: sound.activeGroup.compactMap { uid in sound.volume(uid).map { (uid, $0) } })
        let steps = max(1, Int(prefs.sleepFade * 5))
        var i = 0
        let finish: () -> Void = { [weak self] in
            guard let self else { return }
            if let p = self.media.nowPlaying(), p.isPlaying { self.media.send(.pause, to: p.player) }
            // Put the levels back first (setting a volume unmutes), then mute, so unmuting tomorrow isn't silent.
            for (uid, v) in saved { self.sound.setVolume(uid, v) }
            self.sound.setMasterMuted(true)
        }
        guard prefs.sleepFade > 0 else { finish(); return }
        Timer.scheduledTimer(withTimeInterval: prefs.sleepFade / Double(steps), repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                i += 1
                for (uid, v) in saved { self?.sound.setVolume(uid, max(0.001, v * Float(steps - i) / Float(steps))) }
                if i >= steps { t.invalidate(); finish() }
            }
        }
    }
}
