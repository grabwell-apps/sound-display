import AppKit
import SwiftUI
import AppModel
import SoundCore

/// "Tidy up your menu bar" and the hint for a hidden icon (A-26, R-09), on the General page.
struct MenuBarSettings: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        SettingsGroup(title: "Menu bar") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Tidy up your menu bar").font(.callout.bold())
                Text("\(Brand.name) handles every output, its volume and the microphone, so macOS's own Sound icon can go. In System Settings › Control Center, set Sound to “Don't Show in Menu Bar”.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Button("Open Control Center Settings") {
                    state.ui.menuBarTipDone = true
                    if let url = URL(string: SystemSettingsLinks.controlCenter) { NSWorkspace.shared.open(url) }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                if state.menuBarIcon.mayBeHidden {
                    Label("The menu bar icon may be hidden.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
                    if let d = state.menuBarIcon.detail { Text(d).font(.caption).foregroundStyle(.secondary) }
                }
                Text(MenuBarIconVisibility.hint(appName: Brand.name)).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Opening the app again (from Applications or Spotlight) always brings you here.").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .onAppear { (NSApp.delegate as? AppDelegate)?.statusItem.checkVisibility() }
    }
}

/// Every icon that unlocks with listening, locked ones greyed with their hours (A-27).
struct IconShelf: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        HStack(spacing: 10) {
            ForEach(MenuIcon.unlockable) { i in
                let open = state.stats.isUnlocked(i)
                Button { if open { state.ui.menuIcon = i } } label: {
                    VStack(spacing: 2) {
                        Image(systemName: open ? i.symbol : "lock.fill").font(.system(size: 15))
                            .frame(width: 30, height: 26)
                            .background(RoundedRectangle(cornerRadius: 6).fill(state.ui.menuIcon == i && open ? Color.accentColor.opacity(0.25) : Color.primary.opacity(0.05)))
                        Text("\(Int(i.unlockHours ?? 0)) h").font(.system(size: 9)).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(open ? .primary : .tertiary)
                .help(open ? i.title : "\(i.title): \(state.stats.hoursToUnlock(i) ?? 0) more hours of listening to unlock")
            }
        }
    }
}

/// "Your listening" (A-27): counts kept only on this Mac.
struct ListeningStatsCard: View {
    @EnvironmentObject var state: AppState
    @State private var confirmReset = false
    var body: some View {
        let since = state.stats.stats.since.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "today"
        SettingsGroup(title: "Your listening", footer: "Counted since \(since), only while sound plays through this app's outputs. These numbers stay on this Mac and are never sent anywhere.") {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                ForEach(Array(state.stats.lines(name: { state.sound.name($0) }).enumerated()), id: \.offset) { _, line in
                    GridRow {
                        Text(line.label).foregroundStyle(line.label.hasPrefix("  ") ? .secondary : .primary)
                        Text(line.value).monospacedDigit()
                    }
                }
            }
            .font(.callout)
            Toggle("Notify me when an icon unlocks", isOn: $state.ui.notifyUnlocks)
            if state.ui.notifyUnlocks, state.notifications.authorization == .denied {
                Text(NotificationModel.offHint(appName: Brand.name)).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Button("Reset Statistics…") { confirmReset = true }
                .confirmationDialog("Reset your listening statistics?", isPresented: $confirmReset) {
                    Button("Reset Statistics", role: .destructive) { state.stats.reset() }
                } message: {
                    Text("Every count starts again from now. Icons you've unlocked stay unlocked.")
                }
        }
    }
}

/// Notifications on the Permissions page (N-10).
struct NotificationPermissionSettings: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        let n = state.notifications
        SettingsGroup(title: "Notifications", footer: "Used to say when an update is out and when a menu bar icon unlocks. macOS asks the first time one is sent.") {
            switch n.authorization {
            case .allowed: Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .denied: Label("Not allowed", systemImage: "xmark.circle").foregroundStyle(.orange)
            case .notDetermined: Label("Not asked yet", systemImage: "circle").foregroundStyle(.secondary)
            }
            if n.authorization == .denied {
                Text(NotificationModel.offHint(appName: Brand.name)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if n.authorization == .notDetermined { Button("Allow Notifications") { n.ask() } }
                Button("Open System Settings") {
                    if let url = URL(string: SystemSettingsLinks.notifications(bundleID: Bundle.main.bundleIdentifier ?? "")) { NSWorkspace.shared.open(url) }
                }
            }
        }
        .onAppear { n.refresh() }
    }
}

/// Diagnostic Mode on the About page (O-01, O-04, Q-24).
struct DiagnosticModeSettings: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        let d = state.diagnostics
        SettingsGroup(title: "Diagnostic Mode", footer: "Records device, routing and display events in a log on this Mac (never sound or screen content). Light enough to leave on while you wait for a problem. Stopping deletes the log.") {
            if d.isRecording {
                Label("Diagnostic Mode is recording", systemImage: "record.circle").foregroundStyle(.red)
                HStack {
                    Button("Mark Problem Time") { d.markProblem() }
                        .help("Stamps this moment in the log, so it points to when the problem happened")
                    Button("Export Log…") { Diagnostics.export(state: state) }
                    Button("Stop and Delete Logs") { d.stopAndDelete() }
                }
                if let m = d.markMessage {
                    Label(m, systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout)
                        .task(id: d.lastMark) { try? await Task.sleep(nanoseconds: 3_000_000_000); d.markMessage = nil }
                }
                if let line = d.lastMarkLine() { Text(line).font(.caption).foregroundStyle(.secondary) }
            } else {
                HStack {
                    Button("Start Recording…") { d.start() }
                    Button("Export Diagnostics…") { Diagnostics.export(state: state) }
                }
            }
        }
    }
}
