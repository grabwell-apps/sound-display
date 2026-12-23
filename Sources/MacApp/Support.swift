import AppKit
import AppModel
import SoundCore

/// Check for Updates: reads UPDATE_FEED_URL (a JSON file or a GitHub "latest release" address).
@MainActor
enum Updater {
    static func check(interactive: Bool) {
        guard let url = URL(string: Brand.updateFeed), !Brand.updateFeed.isEmpty else {
            if interactive { alertUser("Update checks aren't set up in this build.") }
            return
        }
        URLSession.shared.dataTask(with: url) { data, _, _ in
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let version = (json["version"] as? String) ?? (json["tag_name"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "v"))
            let page = (json["page"] as? String) ?? (json["html_url"] as? String)
            DispatchQueue.main.async {
                guard let version else { if interactive { alertUser("Couldn't reach the update address.") }; return }
                if version.compare(Brand.version, options: .numeric) == .orderedDescending {
                    let a = NSAlert()
                    a.messageText = "\(Brand.name) \(version) is available"
                    a.informativeText = (json["notes"] as? String) ?? (json["body"] as? String) ?? "You have \(Brand.version)."
                    a.addButton(withTitle: "Download"); a.addButton(withTitle: "Later")
                    NSApp.activate(ignoringOtherApps: true)
                    if a.runModal() == .alertFirstButtonReturn, let p = page.flatMap(URL.init(string:)) { NSWorkspace.shared.open(p) }
                } else if interactive {
                    alertUser("You have the latest version (\(Brand.version)).")
                }
            }
        }.resume()
    }
}

/// Diagnostics mode: logs device and routing events (never sound) to a file the user can export.
@MainActor
enum Diagnostics {
    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "Diagnostics") }
        set { UserDefaults.standard.set(newValue, forKey: "Diagnostics") }
    }
    static var logURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(Brand.name)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("diagnostics.log")
    }
    static func log(_ line: String) {
        guard enabled else { return }
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withInternetDateTime])
        let text = "\(stamp) \(line)\n"
        if let h = try? FileHandle(forWritingTo: logURL) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
        else { try? text.write(to: logURL, atomically: true, encoding: .utf8) }
    }
    static func export(state: AppState) {
        let s = state.sound
        var report = "\(Brand.name) \(Brand.version)\nmacOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
        report += "Mode: \(s.mode.rawValue)\nGroup: \(s.activeGroup.joined(separator: ", "))\nEngine problem: \(s.problem ?? "none")\n"
        report += "System Audio Recording: \(AudioCapturePermission.state.rawValue), Accessibility: \(MediaKeys.trusted)\n\nDevices:\n"
        for d in s.devices { report += "- \(d.name) [\(d.transport.rawValue)] out \(d.outputChannels) in \(d.inputChannels) volume \(d.volume.map { String($0) } ?? "none") latency \(d.outputLatencyFrames)\n" }
        report += "\nApps:\n" + s.apps.map { "- \($0.name) playing=\($0.isPlaying) custom=\($0.settings.isCustom)" }.joined(separator: "\n")
        report += "\n\nLog:\n" + ((try? String(contentsOf: logURL)) ?? "(diagnostics mode is off)")
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(Brand.executableSafeName)-diagnostics.txt"
        panel.message = "Contains device names and file paths; share it only with support, not publicly."
        if panel.runModal() == .OK, let url = panel.url { try? report.write(to: url, atomically: true, encoding: .utf8) }
    }
}

extension Brand {
    static var executableSafeName: String { name.replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "&", with: "and") }
}
