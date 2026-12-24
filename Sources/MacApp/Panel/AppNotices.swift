import SwiftUI
import AppKit
import AppModel
import SoundCore

/// Notices at the top of the panel: unreadable saved data (O-05), the AirPlay suggestion (L-10), features that
/// need a permission after an update (N-11) and the menu bar tip (A-26).
struct AppNotices: View {
    @EnvironmentObject var state: AppState
    var openSettings: (SettingsPage?) -> Void
    var body: some View {
        VStack(spacing: 6) {
            if !state.savedDataNoticeDismissed {
                ForEach(state.savedDataIssues, id: \.text) { issue in
                    NoticeCard(symbol: "exclamationmark.triangle.fill", tint: .orange, text: issue.text) {
                        if issue.canStartFresh { Button("Start Fresh") { state.startFreshSavedData() }.controlSize(.small) }
                        Button("OK") { state.savedDataNoticeDismissed = true }.controlSize(.small)
                    }
                }
            }
            if let a = state.sound.airPlaySuggestion {
                NoticeCard(symbol: "airplayaudio", tint: .accentColor, text: a.text, details: a.needs) {
                    if a.canUse {
                        Button("Play Together") { state.sound.useAirPlayInGroup() }.controlSize(.small)
                            .help("Plays on \(a.partners.map { state.sound.name($0) }.joined(separator: ", ")) and \(a.receiver), lined up")
                    }
                    if !state.sound.canProcess { Button("Permissions…") { openSettings(.permissions) }.controlSize(.small) }
                    Button("Not Now") { state.sound.dismissAirPlaySuggestion() }.controlSize(.small)
                }
            }
            if !state.permissionNews.isEmpty {
                NoticeCard(symbol: "hand.raised.fill", tint: .accentColor, text: PermissionFeature.message(state.permissionNews)) {
                    Button("Open Permissions") { state.dismissPermissionNews(); openSettings(.permissions) }.controlSize(.small)
                    Button("Not Now") { state.dismissPermissionNews() }.controlSize(.small)
                }
            }
            if !state.ui.menuBarTipDone {
                NoticeCard(symbol: "menubar.rectangle", tint: .accentColor,
                           text: "Tidy up your menu bar: this app handles every output, so macOS's own Sound icon can go.") {
                    Button("Show Me") { state.ui.menuBarTipDone = true; openSettings(.general) }.controlSize(.small)
                    Button("Not Now") { state.ui.menuBarTipDone = true }.controlSize(.small)
                }
            }
        }
    }
}

/// A notice with its buttons under the text.
struct NoticeCard<Buttons: View>: View {
    var symbol: String
    var tint: Color
    var text: String
    var details: [String] = []
    @ViewBuilder var buttons: () -> Buttons
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: symbol).foregroundStyle(tint)
                Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            ForEach(details, id: \.self) { d in
                Text(d).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.leading, 22)
            }
            HStack { Spacer(); buttons() }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(tint.opacity(0.12)))
    }
}

/// L-11: apps sent straight to an output, on that output's row, with their own volume (scroll works too).
struct RoutedAppRows: View {
    @EnvironmentObject var state: AppState
    let uid: String
    var body: some View {
        let s = state.sound
        ForEach(s.appsRouted(to: uid)) { app in
            HoverRow { hovering in
                HStack(spacing: 6) {
                    AppIcon(bundleID: app.bundleID).frame(width: 14, height: 14)
                        .onTapGesture { s.setAppMuted(app.bundleID, !app.settings.muted) }
                        .help(app.settings.muted ? "Unmute \(app.name)" : "Mute \(app.name)")
                    Text(app.name).font(.system(size: 11)).lineLimit(1).frame(maxWidth: 90, alignment: .leading)
                        .foregroundStyle(app.isPlaying ? .primary : .secondary)
                    LevelSlider(value: Double(app.settings.volume), locked: !s.canProcess, muted: app.settings.muted, hovering: hovering,
                                label: "\(app.name) volume on \(s.name(uid))") { s.setAppVolume(app.bundleID, Float($0)) }
                    Text(percent(Double(app.settings.volume))).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).frame(width: 34, alignment: .trailing)
                }
                .background(ScrollCatcher { steps, fine in
                    guard s.canProcess else { return }
                    s.setAppVolume(app.bundleID, app.settings.volume + Float(steps) * s.step() / (fine ? 4 : 1))
                })
                .contentShape(Rectangle())
                .onTapGesture {}   // a click here doesn't add or remove the output
                .help("\(app.name) plays on \(s.name(uid)) on its own")
            }
        }
    }
}
