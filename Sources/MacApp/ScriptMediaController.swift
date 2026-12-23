import AppKit
import AppModel

/// Music and Spotify through Apple Events. A player is only asked when it is already running (asking would launch it).
/// macOS asks the user once per player ("… wants to control Music"); if declined, nothing is shown.
@MainActor
final class ScriptMediaController: MediaController {
    private var artworkKey: String?
    private var artwork: Data?
    private var fetching: String?
    private(set) var denied: Set<MusicPlayer> = []

    private func running(_ p: MusicPlayer) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: p.rawValue).isEmpty
    }

    @discardableResult
    private func run(_ source: String, _ p: MusicPlayer) -> NSAppleEventDescriptor? {
        guard running(p) else { return nil }
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let code = error?[NSAppleScript.errorNumber] as? Int, code == -1743 { denied.insert(p) } else if error == nil { denied.remove(p) }
        return error == nil ? result : nil
    }

    private func read(_ p: MusicPlayer) -> NowPlaying? {
        let app = p == .music ? "Music" : "Spotify"
        let durationExpr = p == .music ? "duration of current track" : "(duration of current track) / 1000"
        let src = """
        tell application "\(app)"
            if player state is stopped then return "stopped"
            set sep to (ASCII character 31)
            return (player state as text) & sep & (name of current track) & sep & (artist of current track) & sep & ¬
                (album of current track) & sep & (player position as text) & sep & ((\(durationExpr)) as text)
        end tell
        """
        guard let s = run(src, p)?.stringValue, s != "stopped" else { return nil }
        let f = s.components(separatedBy: "\u{1F}")
        guard f.count >= 6 else { return nil }
        let num: (String) -> Double = { Double($0.replacingOccurrences(of: ",", with: ".")) ?? 0 }
        var np = NowPlaying(player: p, title: f[1], artist: f[2], album: f[3], isPlaying: f[0] == "playing",
                            position: num(f[4]), duration: num(f[5]))
        np.artwork = art(for: np)
        return np
    }

    private func art(for np: NowPlaying) -> Data? {
        let key = "\(np.player.rawValue)|\(np.title)|\(np.album)"
        if key == artworkKey { return artwork }
        artworkKey = key; artwork = nil
        switch np.player {
        case .music:
            artwork = run("tell application \"Music\" to get raw data of artwork 1 of current track", .music)?.data
        case .spotify:
            guard let s = run("tell application \"Spotify\" to get artwork url of current track", .spotify)?.stringValue,
                  let url = URL(string: s), url.scheme == "https", fetching != key else { break }
            fetching = key
            URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.artworkKey == key else { return }
                        self.artwork = data; self.fetching = nil
                    }
                }
            }.resume()
        }
        return artwork
    }

    nonisolated func nowPlaying() -> NowPlaying? {
        MainActor.assumeIsolated {
            let found = MusicPlayer.allCases.compactMap(read)
            return found.first(where: \.isPlaying) ?? found.first
        }
    }

    nonisolated func send(_ command: MediaCommand, to player: MusicPlayer) {
        MainActor.assumeIsolated {
            let app = player == .music ? "Music" : "Spotify"
            let verb: String
            switch command {
            case .playPause: verb = "playpause"
            case .play: verb = "play"
            case .pause: verb = "pause"
            case .next: verb = "next track"
            case .previous: verb = "previous track"
            }
            _ = run("tell application \"\(app)\" to \(verb)", player)
        }
    }

    nonisolated func seek(_ player: MusicPlayer, to seconds: Double) {
        MainActor.assumeIsolated {
            let app = player == .music ? "Music" : "Spotify"
            _ = run("tell application \"\(app)\" to set player position to \(Int(seconds))", player)
        }
    }

    nonisolated func playerVolume(_ player: MusicPlayer) -> Int? {
        MainActor.assumeIsolated {
            let app = player == .music ? "Music" : "Spotify"
            return run("tell application \"\(app)\" to get sound volume", player).map { Int($0.int32Value) }
        }
    }

    nonisolated func setPlayerVolume(_ player: MusicPlayer, _ value: Int) {
        MainActor.assumeIsolated {
            let app = player == .music ? "Music" : "Spotify"
            _ = run("tell application \"\(app)\" to set sound volume to \(max(0, min(100, value)))", player)
        }
    }

    /// Posts the keyboard's media key (what a browser or video player reacts to).
    nonisolated func systemMediaKey(_ command: MediaCommand) {
        let code: Int32
        switch command {
        case .play, .pause, .playPause: code = 16 // NX_KEYTYPE_PLAY
        case .next: code = 17                     // NX_KEYTYPE_NEXT
        case .previous: code = 18                 // NX_KEYTYPE_PREVIOUS
        }
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
            let data1 = Int((code << 16) | ((down ? 0xA : 0xB) << 8))
            let e = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0,
                                       windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1)
            e?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    nonisolated func open(bundleID: String) {
        MainActor.assumeIsolated {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
                app.activate()
            } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                NSWorkspace.shared.openApplication(at: url, configuration: .init())
            }
        }
    }
}
