import AppKit
import SoundCore

// A menu-bar app: no Dock icon (LSUIElement in Info.plist), one panel from the status item.
// `-SnapshotTo <folder>` draws the panel and Settings pages to PNG files with a pretend sound system and quits,
// without showing anything or touching the Mac's sound (for checking the layout).
// `-MixHost` is the Input Mix helper (started by the app itself; no window, no menu bar item).
// `-KeyWatchdog` takes the app's key mappings back out if the app ends without doing it (J-14, Q-23).
if CommandLine.arguments.contains("-MixHost") { MixHost.run() }
if CommandLine.arguments.contains("-KeyWatchdog") { KeyWatchdog.run() }

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let args = CommandLine.arguments
    if let i = args.firstIndex(of: "-SnapshotTo"), i + 1 < args.count {
        app.setActivationPolicy(.prohibited)
        Snapshots.render(to: URL(fileURLWithPath: args[i + 1]), only: args.firstIndex(of: "-Only").map { args[$0 + 1] })
        exit(0)
    }
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
