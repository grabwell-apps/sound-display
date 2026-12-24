import AppKit
import AppModel
import SoundCore

/// Check for Updates: reads UPDATE_FEED_URL (a JSON file or a GitHub "latest release" address). Asked for, the result
/// shows in a window; automatic checks (at launch and once a day, Q-25) send a notification once per version, or show
/// the window when notifications are off (N-10).
@MainActor
enum Updater {
    private static var timer: Timer?

    /// Starts the automatic checks when "Check for updates automatically" is on.
    static func startAutomatic(state: AppState) {
        timer?.invalidate(); timer = nil
        guard state.ui.checkUpdates else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { if state.ui.checkUpdates { check(interactive: false, state: state) } }
        timer = Timer.scheduledTimer(withTimeInterval: UpdateInfo.automaticInterval, repeats: true) { _ in
            MainActor.assumeIsolated { if state.ui.checkUpdates { check(interactive: false, state: state) } }
        }
    }

    static func check(interactive: Bool, state: AppState? = nil) {
        guard let state = state ?? (NSApp.delegate as? AppDelegate)?.state else { return }
        guard let url = URL(string: Brand.updateFeed), !Brand.updateFeed.isEmpty else {
            if interactive { alertUser("Update checks aren't set up in this build.") }
            return
        }
        URLSession.shared.dataTask(with: url) { data, _, _ in
            let info = data.flatMap(UpdateInfo.parse)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if info == nil, interactive { alertUser("Couldn't reach the update address."); return }
                    state.handleUpdate(info, current: Brand.version, interactive: interactive) { outcome in
                        switch outcome {
                        case .show: if let info { show(info) }
                        case .upToDate: alertUser("You have the latest version (\(Brand.version)).")
                        case .notified, .nothing: break
                        }
                    }
                }
            }
        }.resume()
    }

    private static func show(_ info: UpdateInfo) {
        let a = NSAlert()
        a.messageText = "\(Brand.name) \(info.version) is available"
        a.informativeText = info.notes ?? "You have \(Brand.version)."
        a.addButton(withTitle: "Download"); a.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn, let p = info.page.flatMap(URL.init(string:)) { NSWorkspace.shared.open(p) }
    }
}

/// Diagnostic Mode: the log lives in AppModel's `DiagnosticLog`; this writes the report the user saves.
@MainActor
enum Diagnostics {
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(Brand.name)
    }
    static func export(state: AppState) {
        let s = state.sound
        var report = "\(Brand.name) \(Brand.version)\nmacOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
        report += "Mode: \(s.mode.rawValue)\nGroup: \(s.activeGroup.joined(separator: ", "))\nEngine problem: \(s.problem ?? "none")\n"
        report += "System Audio Recording: \(AudioCapturePermission.state.rawValue), Accessibility: \(MediaKeys.trusted), Notifications: \(state.notifications.authorization.rawValue)\n"
        if let mark = state.diagnostics.lastMarkLine() { report += "\(mark)\n" }
        report += "\nDevices:\n"
        for d in s.devices { report += "- \(d.name) [\(d.transport.rawValue)] out \(d.outputChannels) in \(d.inputChannels) volume \(d.volume.map { String($0) } ?? "none") latency \(d.outputLatencyFrames)\n" }
        report += "\nApps:\n" + s.apps.map { "- \($0.name) playing=\($0.isPlaying) custom=\($0.settings.isCustom)" }.joined(separator: "\n")
        let log = state.diagnostics.contents
        report += "\n\nLog:\n" + (log.isEmpty ? (state.diagnostics.isRecording ? "(nothing recorded yet)" : "(Diagnostic Mode is off)") : log)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(Brand.executableSafeName)-diagnostics.txt"
        panel.message = "Contains device names and file paths; share it only with support, not publicly."
        if panel.runModal() == .OK, let url = panel.url { try? report.write(to: url, atomically: true, encoding: .utf8) }
    }
}

extension Brand {
    static var executableSafeName: String { name.replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "&", with: "and") }
}
