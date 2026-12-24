import SwiftUI
import AppKit
import AppModel
import DisplayCore

/// The Displays card: a slider for every screen, the group slider, modes, main display, on and off.
struct DisplaysCard: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        let m = state.display
        Card(card: .displays, accessory: {
            if m.activeGroup.count > 1 {
                Text(percent(m.groupLevel)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
        }) {
            if let p = m.pendingMode { KeepModeBar(pending: p) }
            if !m.prefs.enabled {
                HStack {
                    Text("Brightness control is off.").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Turn On") { state.display.prefs.enabled = true }.controlSize(.small)
                }
            } else {
                if m.activeGroup.count > 1 {
                    HStack(spacing: 6) {
                        Image(systemName: "sun.max.fill").foregroundStyle(.secondary).frame(width: 22)
                        Text("All").font(.system(size: 12.5 * state.ui.scale)).frame(width: 60, alignment: .leading)
                        LevelSlider(value: m.groupLevel, label: "Brightness of every chosen display") { state.display.setGroupLevel($0) }
                    }
                    .background(ScrollCatcher { steps, fine in
                        for _ in 0..<abs(steps) { state.display.nudgeGroup(up: steps > 0, fine: fine) }
                    })
                }
                ForEach(m.visible) { d in DisplayRow(display: d) }
                if m.visible.isEmpty { Text("No displays found.").font(.callout).foregroundStyle(.secondary) }
            }
            ForEach(m.disconnected, id: \.uuid) { d in
                HStack(spacing: 6) {
                    Image(systemName: "display").foregroundStyle(.tertiary).frame(width: 22)
                    Text(m.name(d.uuid)).font(.system(size: 12.5 * state.ui.scale)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Text("Off").font(.caption2).foregroundStyle(.tertiary)
                    if m.operations[d.uuid] == .reconnect {
                        ProgressView().controlSize(.mini).help("Changing display connection…")
                    } else {
                        Button("Turn On") { state.display.reconnect(d.uuid) }.controlSize(.small)
                    }
                }
            }
        }
    }
}

struct KeepModeBar: View {
    @EnvironmentObject var state: AppState
    let pending: DisplayModel.PendingMode
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { t in
            let left = max(0, Int(pending.deadline.timeIntervalSince(t.date).rounded(.up)))
            HStack(spacing: 6) {
                Image(systemName: "questionmark.circle.fill").foregroundStyle(state.ui.accentColor)
                Text("Keep this resolution? Going back in \(left) s.").font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Go Back") { state.display.revertMode() }.controlSize(.small)
                Button("Keep") { state.display.keepMode() }.controlSize(.small).keyboardShortcut(.defaultAction)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(state.ui.accentColor.opacity(0.12)))
    }
}

struct DisplayRow: View {
    @EnvironmentObject var state: AppState
    let display: DisplayInfo
    @State private var hovering = false

    var symbol: String {
        if let icon = state.display.settings(display.uuid).icon { return icon }
        switch display.control {
        case .native, .ddc: return display.isBuiltIn ? "laptopcomputer" : "display"
        case .software: return "circle.lefthalf.filled"
        case .none: return "lock.fill"
        }
    }

    var controlHelp: String {
        switch display.control {
        case .native: return "Brightness is set by the display itself."
        case .ddc: return "Brightness is set over the cable (DDC)."
        case .software: return "This display doesn't accept brightness commands, so the picture is dimmed instead."
        case .none: return "This display's brightness can't be changed."
        }
    }

    var body: some View {
        let m = state.display
        let uuid = display.uuid
        let inGroup = m.isInGroup(uuid)
        let level = m.level(uuid)
        let maxLevel = m.maxLevel(uuid)
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(inGroup ? AnyShapeStyle(state.ui.accentFill) : AnyShapeStyle(Color.secondary))
                .frame(width: 22).help(controlHelp)
            VStack(alignment: .leading, spacing: 0) {
                Text(m.name(uuid)).font(.system(size: 12.5 * state.ui.scale)).lineLimit(1)
                if let mode = display.currentMode, state.ui.size != .compact {
                    Text("\(mode.sizeLabel) · \(mode.rateLabel)\(display.isMain && m.displays.count > 1 ? " · Main" : "")")
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }.frame(width: 110, alignment: .leading)
            LevelSlider(value: level, range: 0...maxLevel, marker: maxLevel > 1 ? 1 : nil, locked: display.control == .none,
                        hovering: hovering, label: "\(m.name(uuid)) brightness") { state.display.setLevel(uuid, $0) }
            Text(percent(level)).font(.caption2.monospacedDigit()).foregroundStyle(level > 1 ? AnyShapeStyle(Color.orange) : AnyShapeStyle(Color.secondary))
                .frame(width: 36, alignment: .trailing)
            Button { state.display.toggleGroup(uuid) } label: {
                Image(systemName: inGroup ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(inGroup ? AnyShapeStyle(state.ui.accentFill) : AnyShapeStyle(Color.secondary.opacity(0.5)))
            }
            .buttonStyle(.plain)
            .help(inGroup ? "Moved by the brightness keys and the All slider. Click to leave it out." : "Click to move it with the brightness keys and the All slider.")
        }
        .onHover { hovering = $0 }
        .background(ScrollCatcher { steps, fine in
            for _ in 0..<abs(steps) { state.display.nudge(uuid, up: steps > 0, fine: fine) }
        })
        .contextMenu { DisplayMenu(display: display) }
        DisplayRowStatus(uuid: uuid)
    }
}

/// Under a display's row: a restore or operation in progress, or brightness above 100% waiting (Q-20, Q-21).
struct DisplayRowStatus: View {
    @EnvironmentObject var state: AppState
    let uuid: String
    var body: some View {
        let m = state.display
        if let lock = m.modeLock(uuid) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(lock).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }.padding(.leading, 28)
        }
        if let u = m.upscaleStatus[uuid] {
            TimelineView(.periodic(from: .now, by: 1)) { t in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: u == .timedOut ? "exclamationmark.triangle.fill" : "sun.max.trianglebadge.exclamationmark")
                        .foregroundStyle(.orange)
                    Text(u.text(now: t.date)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }.padding(.leading, 28)
            }
        }
    }
}

/// Top of the panel: displays that weren't put back as they were (F-15), records that can't be saved, and display
/// operations that failed or timed out (Q-27).
struct DisplayNotices: View {
    @EnvironmentObject var state: AppState
    @State private var expanded = false
    var body: some View {
        let m = state.display
        if let summary = m.recoverySummary {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(summary).font(.callout)
                    Spacer(minLength: 0)
                    Button(expanded ? "Hide" : "View Recovery Issue") { expanded.toggle() }.controlSize(.small)
                }
                if expanded {
                    ForEach(m.sortedIssues) { issue in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(issue.name).font(.callout.weight(.semibold))
                            ForEach(issue.problems.indices, id: \.self) { i in
                                Text("• " + issue.problems[i].text).font(.caption).fixedSize(horizontal: false, vertical: true)
                            }
                            HStack {
                                Button("Retry Display Restoration") { state.display.retryRestore(issue.uuid) }
                                    .disabled(m.display(issue.uuid) == nil || m.restoring.contains(issue.uuid))
                                    .help(m.display(issue.uuid) == nil ? "It isn't connected; it's tried again when it comes back." : "Put back its saved resolution, place, brightness and group.")
                                Button("Keep Current Mode") { state.display.keepCurrent(issue.uuid) }
                                    .help("Keep it as it is now and stop restoring it, also at the next reconnect.")
                            }.controlSize(.small)
                        }
                        .padding(.top, 2)
                    }
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
            .padding(.bottom, 6)
        }
        if let r = m.recordsProblem {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(r).font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if m.recordsBlocked {
                    Button("Start Fresh") { state.display.startRecordsFresh() }.controlSize(.small)
                        .help("Replace the saved display settings that can't be read with the displays' current ones.")
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
            .padding(.bottom, 6)
        }
        if let msg = m.displayMessage {
            NoticeBar(text: msg, tint: .accentColor) { state.display.dismissDisplayMessage() }
                .padding(.bottom, 6)
        }
    }
}

struct DisplayMenu: View {
    @EnvironmentObject var state: AppState
    let display: DisplayInfo
    var body: some View {
        let m = state.display
        let uuid = display.uuid
        let lock = m.modeLock(uuid)
        if let lock { Text(lock) }
        if !display.modes.isEmpty && lock == nil {
            Menu("Resolution") {
                ForEach(m.sizes(uuid)) { size in
                    let current = display.currentMode.map { $0.width == size.width && $0.height == size.height && $0.hiDPI == size.hiDPI } ?? false
                    Button {
                        state.display.setMode(uuid, state.display.mode(uuid, size: size))
                    } label: {
                        Text("\(current ? "✓ " : "")\(size.sizeLabel)\(size.hiDPI ? " (HiDPI)" : "")\(size.isNative ? " · native" : "")\(size.isDefault ? " · default" : "")")
                    }
                }
            }
            let rates = m.rates(uuid)
            if rates.count > 1 {
                Menu("Refresh Rate") {
                    ForEach(rates) { r in
                        Button("\(r == display.currentMode ? "✓ " : "")\(r.rateLabel)") { state.display.setMode(uuid, r) }
                    }
                }
            }
        }
        if m.displays.count > 1 {
            Button("Use as Main Display") { state.display.setMain(uuid) }.disabled(display.isMain || lock != nil)
        }
        if display.maxUpscale > 1.01 {
            Toggle("Allow Brighter than 100%", isOn: Binding(get: { m.settings(uuid).upscale }, set: { on in
                state.display.edit(uuid) { $0.upscale = on }
                if !on && m.level(uuid) > 1 { state.display.setLevel(uuid, 1) }
            }))
        }
        Divider()
        Button("Rename…") {
            if let n = askForText(title: "Rename Display", message: "Leave empty to use its own name.", value: m.name(uuid)) {
                state.display.edit(uuid) { $0.name = n.isEmpty ? nil : n }
            }
        }
        Button("Hide from Panel") { state.display.edit(uuid) { $0.hidden = true } }
        if display.isOurVirtual, let spec = m.prefs.virtuals.first(where: { $0.name == display.name }) {
            Button("Remove Virtual Display") { state.display.removeVirtual(spec) }
        }
        if display.canDisconnect && !display.isMain {
            Divider()
            Button("Turn Off Display") { state.display.disconnect(uuid) }.disabled(lock != nil)
        }
    }
}

// MARK: Settings

/// Settings › Control: how brightness above 100% is made.
struct DisplayControlSettings: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        SettingsGroup(title: "Brightness", footer: "Gamma is instant and lighter on battery, and the only one that works on external HDR monitors. Metal reaches a higher peak on XDR screens. Hold Shift-Option with the brightness keys for quarter steps.") {
            Picker("Brighter than 100% with", selection: $state.displayPrefs.technique) {
                Text("Gamma").tag(UpscaleTechnique.gamma); Text("Metal").tag(UpscaleTechnique.metal)
            }.pickerStyle(.segmented)
            Picker("Brightness step", selection: $state.displayPrefs.step) {
                Text("6%").tag(0.0625); Text("3%").tag(0.03); Text("1%").tag(0.01)
            }.pickerStyle(.segmented)
        }
    }
}

struct DisplaysPage: View {
    @EnvironmentObject var state: AppState
    @State private var newWidth = 1920
    @State private var newHeight = 1080
    @State private var newHiDPI = false

    var body: some View {
        let m = state.display
        SettingsGroup(title: "Brightness", footer: "Extra Dim lets the slider go below the display's own minimum by darkening the picture. Following the built-in display keeps each external one at the same distance from it as the room light changes.") {
            Toggle("Control display brightness", isOn: $state.displayPrefs.enabled)
            Toggle("Extra Dim (below the hardware minimum)", isOn: $state.displayPrefs.extraDim)
            if m.displays.contains(where: \.isBuiltIn) && m.displays.count > 1 {
                Toggle("External displays follow the built-in display", isOn: Binding(get: { m.prefs.followBuiltIn }, set: { state.display.setFollowBuiltIn($0) }))
            }
        }
        SettingsGroup(title: "Adjustment method", footer: "For the brightness keys, the brightness shortcuts and MIDI brightness controls. Only displays selected in the panel are adjusted. Individually means the selected display under the pointer (or the main display when the pointer is on one that isn't selected). The All slider always moves them together.") {
            Picker("Adjustment method", selection: $state.displayPrefs.adjustment) {
                ForEach(BrightnessAdjustment.allCases, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.radioGroup)
        }
        SettingsGroup(title: "Displays", footer: "Right-click a display in the panel for its resolution, refresh rate, main display and switching it off. A new resolution goes back after 15 seconds unless you keep it.") {
            ForEach(m.displays) { d in
                HStack {
                    Text(m.name(d.uuid)).lineLimit(1)
                    Text(controlName(d.control)).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if d.maxUpscale > 1.01 {
                        Toggle("Up to 200%", isOn: Binding(get: { m.settings(d.uuid).upscale }, set: { on in state.display.edit(d.uuid) { $0.upscale = on } }))
                            .toggleStyle(.checkbox)
                    }
                    Toggle("Show", isOn: Binding(get: { !m.settings(d.uuid).hidden }, set: { on in state.display.edit(d.uuid) { $0.hidden = !on } }))
                        .toggleStyle(.checkbox)
                }
            }
        }
        SettingsGroup(title: "Virtual displays", footer: "A pretend screen macOS treats as real: for trying layouts and resolutions, screen sharing a headless Mac, or recording at a size your screen doesn't have. Removed when you remove it here; recreated when the app starts.") {
            ForEach(m.prefs.virtuals) { v in
                HStack {
                    Text(v.name)
                    Text("\(v.width) × \(v.height)\(v.hiDPI ? " HiDPI" : "") · \(Int(v.refreshRate)) Hz").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Remove") { state.display.removeVirtual(v) }.controlSize(.small)
                }
            }
            HStack {
                Picker("Size", selection: Binding(get: { "\(newWidth)x\(newHeight)" }, set: { s in
                    let p = s.split(separator: "x").compactMap { Int($0) }; if p.count == 2 { newWidth = p[0]; newHeight = p[1] }
                })) {
                    ForEach(["1280x720", "1920x1080", "2560x1440", "3024x1964", "3840x2160", "5120x2880"], id: \.self) { s in
                        Text(s.replacingOccurrences(of: "x", with: " × ")).tag(s)
                    }
                }.frame(width: 200)
                Toggle("HiDPI", isOn: $newHiDPI).toggleStyle(.checkbox)
                Spacer()
                Button("Add") {
                    let n = "Virtual \(newWidth)×\(newHeight)"
                    if !state.display.addVirtual(VirtualDisplaySpec(name: n, width: newWidth, height: newHeight, hiDPI: newHiDPI)) {
                        alertUser("macOS didn't allow a virtual display here.")
                    }
                }
            }
        }
    }

    func controlName(_ c: BrightnessControl) -> String {
        switch c {
        case .native: return "built-in control"
        case .ddc: return "DDC"
        case .software: return "dimming only"
        case .none: return "no control"
        }
    }
}
