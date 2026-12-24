import Foundation

/// Search inside Settings (M-01, R-10): every setting by its label, the group it sits in and a few other words
/// people may type. Results list across pages; choosing one opens its page at its group.
public enum SettingsSearch {
    public struct Entry: Equatable, Identifiable, Sendable {
        /// The Settings page (its id in the app: general, panel, appearance, …).
        public var page: String
        /// The group heading on that page, which the page scrolls to.
        public var group: String
        public var label: String
        public var keywords: [String]
        public var id: String { "\(page)/\(group)/\(label)" }
        public init(_ page: String, _ group: String, _ label: String, _ keywords: [String] = []) {
            self.page = page; self.group = group; self.label = label; self.keywords = keywords
        }
    }

    /// Page ids, in sidebar order, with their titles.
    public static let pages: [(id: String, title: String)] = [
        ("general", "General"), ("panel", "Panel"), ("appearance", "Appearance"), ("control", "Control"), ("sound", "Sound"),
        ("displays", "Displays"), ("shortcuts", "Shortcuts"), ("controllers", "Controllers"), ("deviceGuard", "Device Guard"),
        ("permissions", "Permissions"), ("about", "About"),
    ]
    public static func pageTitle(_ id: String) -> String { pages.first { $0.id == id }?.title ?? id }

    public static let entries: [Entry] = [
        Entry("general", "Startup", "Launch at login", ["start", "login item", "open at login"]),
        Entry("general", "Updates", "Check for updates automatically", ["update", "new version", "auto-check"]),
        Entry("general", "Updates", "Check Now", ["update", "new version"]),
        Entry("general", "Menu bar", "Tidy up your menu bar", ["sound icon", "control center", "volume icon", "hide macOS sound"]),
        Entry("general", "Menu bar", "Menu bar icon hidden", ["notch", "crowded", "missing icon", "drag", "command"]),
        Entry("general", "Introduction", "Show the Panel Tour Again", ["tour", "welcome", "introduction"]),
        Entry("panel", "Size", "Panel size", ["compact", "comfortable", "spacious", "custom", "scale", "popup size"]),
        Entry("panel", "Size", "Navigation", ["tabs", "segmented"]),
        Entry("panel", "Size", "Numbers beside sliders", ["readouts", "percent", "decibels", "dB"]),
        Entry("panel", "Size", "Hide the output list", ["overview", "outputs"]),
        Entry("panel", "Cards", "Cards", ["favorites", "order", "show", "hide", "rows", "one row", "two rows", "input mix", "now playing"]),
        Entry("appearance", "Look", "Appearance", ["dark", "light", "theme"]),
        Entry("appearance", "Look", "Accent", ["colour", "color", "gradient"]),
        Entry("appearance", "Look", "Header effect", ["snow", "seasonal"]),
        Entry("appearance", "Menu bar icon", "Menu bar icon", ["icon", "status item", "unlock"]),
        Entry("appearance", "Your listening", "Your listening", ["statistics", "stats", "hours", "play time", "unlock", "icons"]),
        Entry("appearance", "Your listening", "Reset Statistics", ["statistics", "stats", "clear"]),
        Entry("appearance", "Your listening", "Notify me when an icon unlocks", ["notification", "unlock"]),
        Entry("appearance", "Volume & Brightness HUD", "Show the HUD", ["hud", "overlay", "on-screen"]),
        Entry("appearance", "Volume & Brightness HUD", "List each speaker or display in the HUD", ["hud", "detail"]),
        Entry("appearance", "Automatic notices", "Show a notice when Device Guard puts something back", ["notice", "device guard"]),
        Entry("appearance", "Automatic notices", "Show a hint when switching presets", ["preset hint", "notice"]),
        Entry("control", "Adjustment step", "Step", ["adjustment step", "6%", "3%", "1%", "fine", "quarter"]),
        Entry("control", "Adjustment step", "Scroll to adjust volume", ["scroll", "wheel", "trackpad"]),
        Entry("control", "HUD", "HUD position", ["position", "bottom", "top", "center"]),
        Entry("control", "HUD", "Hide the HUD over full-screen apps", ["full screen"]),
        Entry("control", "Prepare Audio Processing", "Prepare Audio Processing", ["effects", "gap", "latency"]),
        Entry("control", "Brightness", "Brighter than 100% with", ["gamma", "metal", "technique", "upscaling"]),
        Entry("control", "Brightness", "Brightness step", ["step", "brightness"]),
        Entry("sound", "Several speakers", "Line up speakers automatically", ["latency", "delay", "align", "sync"]),
        Entry("sound", "Several speakers", "Speaker layout", ["stereo", "surround", "5.1", "4.0", "layout"]),
        Entry("sound", "Several speakers", "List outputs that aren't connected", ["offline", "disconnected"]),
        Entry("sound", "Alert sounds and sound effects", "Play on", ["alerts", "alert output", "sound effects", "notifications sound"]),
        Entry("sound", "Alert sounds and sound effects", "Alert volume", ["alerts", "volume"]),
        Entry("sound", "Apps", "Keep apps listed when they stop playing", ["idle apps"]),
        Entry("sound", "Apps", "Reset All Apps to Normal", ["app volume", "reset"]),
        Entry("sound", "Bluetooth headphones", "Keep headphones in high quality", ["bluetooth", "call quality", "microphone", "airpods"]),
        Entry("sound", "Playback", "Step aside: pause music while other apps play sound", ["auto-pause", "pause music", "calls"]),
        Entry("sound", "Playback", "Sleep timer fades out over", ["sleep timer", "fade"]),
        Entry("displays", "Brightness", "Control display brightness", ["brightness", "displays"]),
        Entry("displays", "Brightness", "Extra Dim", ["dim", "below minimum", "darker"]),
        Entry("displays", "Brightness", "External displays follow the built-in display", ["follow built-in", "sync brightness"]),
        Entry("displays", "Adjustment method", "Adjustment method", ["together", "individually", "pointer"]),
        Entry("displays", "Displays", "Up to 200%", ["upscaling", "hdr", "xdr", "brighter"]),
        Entry("displays", "Virtual displays", "Virtual displays", ["virtual", "headless", "dummy"]),
        Entry("shortcuts", "Keyboard shortcuts", "Keyboard shortcuts", ["hotkeys", "global shortcuts", "add shortcut", "next preset", "next input"]),
        Entry("shortcuts", "Volume and brightness keys", "Takeover mode", ["media keys", "no permission", "full compatibility", "accessibility"]),
        Entry("shortcuts", "Volume and brightness keys", "Volume Keys", ["media keys"]),
        Entry("shortcuts", "Volume and brightness keys", "Brightness Keys", ["media keys"]),
        Entry("controllers", "Local control", "Allow Local Control", ["cli", "command line", "mcp", "ai", "terminal", "gsd"]),
        Entry("controllers", "Command line", "Command line", ["install", "terminal", "gsd"]),
        Entry("controllers", "AI assistants", "AI assistants", ["mcp", "claude", "codex", "cursor", "agent"]),
        Entry("controllers", "MIDI controllers", "Allow MIDI controllers", ["midi", "fader", "knob"]),
        Entry("controllers", "MIDI controllers", "Faders", ["pickup", "immediate", "midi"]),
        Entry("controllers", "MIDI controllers", "Show on-screen feedback", ["midi", "hud"]),
        Entry("controllers", "Controls", "MIDI Learn", ["midi", "learn", "template"]),
        Entry("deviceGuard", "Keep my choices", "Lock output device", ["device guard", "keep output"]),
        Entry("deviceGuard", "Keep my choices", "Lock microphone", ["device guard", "keep input"]),
        Entry("deviceGuard", "Keep my choices", "Lock volume", ["device guard"]),
        Entry("deviceGuard", "Output priority", "Output priority", ["priority", "order"]),
        Entry("deviceGuard", "Microphone priority", "Microphone priority", ["priority", "input"]),
        Entry("permissions", "System Audio Recording", "System Audio Recording", ["permission", "privacy", "per-app volume", "capture"]),
        Entry("permissions", "Accessibility", "Accessibility", ["permission", "privacy", "keys"]),
        Entry("permissions", "Notifications", "Notifications", ["permission", "allow notifications", "alerts"]),
        Entry("permissions", "Automation", "Automation", ["permission", "music", "spotify", "apple events"]),
        Entry("about", "Help", "Website", ["help", "home page"]),
        Entry("about", "Help", "Copy Version", ["version"]),
        Entry("about", "Diagnostic Mode", "Diagnostic Mode", ["diagnostics", "log", "start recording", "troubleshooting"]),
        Entry("about", "Diagnostic Mode", "Mark Problem Time", ["diagnostics", "problem", "mark"]),
        Entry("about", "Diagnostic Mode", "Export Diagnostics", ["diagnostics", "log", "export", "support"]),
        Entry("about", "Credits and licences", "Credits and licences", ["licenses", "crisp", "opra", "notices"]),
    ]

    /// Every word typed must match the label, the group, the page or a keyword (case and accents ignored). Labels
    /// that start with the text come first, then the sidebar's page order.
    public static func search(_ text: String) -> [Entry] {
        let words = fold(text).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        let hits = entries.filter { e in
            let hay = [e.label, e.group, pageTitle(e.page)] + e.keywords
            let folded = hay.map(fold)
            return words.allSatisfy { w in folded.contains { $0.contains(w) } }
        }
        let q = fold(text).trimmingCharacters(in: .whitespaces)
        let order = Dictionary(uniqueKeysWithValues: pages.enumerated().map { ($1.id, $0) })
        return hits.enumerated().sorted { a, b in
            let pa = fold(a.element.label).hasPrefix(q), pb = fold(b.element.label).hasPrefix(q)
            if pa != pb { return pa }
            let oa = order[a.element.page] ?? 99, ob = order[b.element.page] ?? 99
            return oa != ob ? oa < ob : a.offset < b.offset
        }.map(\.element)
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }

    public static let noResults = "No matching settings"
}
