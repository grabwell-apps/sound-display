import AppKit
import SwiftUI
import AppModel
import SoundCore

struct HUDRow: Identifiable, Equatable {
    var id: String
    var symbol: String
    var title: String
    var level: Double
    var maxLevel: Double = 1
    var muted = false
    /// Name only, no level bar (the preset hint, H-08).
    var showsLevel = true
}

@MainActor
final class HUDModel: ObservableObject {
    @Published var rows: [HUDRow] = []
    @Published var headline: HUDRow?
}

/// The on-screen level display shown after keys, scrolling, shortcuts or controllers change a volume or brightness.
@MainActor
final class HUDController {
    let state: AppState
    let model = HUDModel()
    private let window: NSPanel
    private var hideWork: DispatchWorkItem?

    init(state: AppState) {
        self.state = state
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 80), styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: true)
        window.level = .screenSaver
        window.ignoresMouseEvents = true
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingView(rootView: HUDView(model: model).environmentObject(state))
        host.sizingOptions = [.intrinsicContentSize, .preferredContentSize]
        window.contentView = host
    }

    func showVolume() {
        let s = state.sound
        let muted = s.masterMuted
        model.headline = HUDRow(id: "master", symbol: muted ? "speaker.slash.fill" : volumeSymbol(Double(s.masterVolume)),
                                title: s.activeGroup.count == 1 ? s.name(s.activeGroup[0]) : "\(s.activeGroup.count) Outputs",
                                level: Double(s.masterVolume), muted: muted)
        model.rows = state.ui.hudDetail && s.activeGroup.count > 1 ? s.activeGroup.prefix(4).map { uid in
            HUDRow(id: uid, symbol: s.deviceSettings(uid).icon ?? s.device(uid).map { DeviceIcons.automatic($0) } ?? "speaker.wave.2",
                   title: s.name(uid), level: Double(s.volume(uid) ?? 0), muted: s.isMuted(uid))
        } : []
        present()
    }

    func showBrightness() {
        let m = state.display
        // F-14: "individually" moved one display; show that one.
        let group = m.prefs.adjustment == .individually ? m.keyTargets : m.activeGroup
        let level = m.prefs.adjustment == .individually ? m.keysLevel : m.groupLevel
        model.headline = HUDRow(id: "brightness", symbol: level < 0.5 ? "sun.min.fill" : "sun.max.fill",
                                title: group.count == 1 ? m.name(group[0]) : "\(group.count) Displays", level: level)
        model.rows = state.ui.hudDetail && group.count > 1 ? group.prefix(4).map { uuid in
            HUDRow(id: uuid, symbol: m.display(uuid)?.isBuiltIn == true ? "laptopcomputer" : "display", title: m.name(uuid),
                   level: m.level(uuid), maxLevel: m.maxLevel(uuid))
        } : []
        // One display moved on its own: its HUD shows on that display (A-20).
        present(on: group.count == 1 ? m.display(group[0])?.id : nil)
    }

    func show(headline: HUDRow, rows: [HUDRow] = []) {
        model.headline = headline
        model.rows = state.ui.hudDetail ? Array(rows.prefix(4)) : []
        present()
    }

    /// The preset hint (H-08): the preset's name, briefly, in the centre of the screen. It has its own switch
    /// (Settings › Appearance › Automatic notices), so it shows even with the level HUD turned off.
    func showPreset(_ p: Preset) {
        guard state.ui.presetHint else { return }
        model.headline = HUDRow(id: "preset", symbol: "", title: "\(p.emoji)  \(p.name)", level: 0, showsLevel: false)
        model.rows = []
        present(force: true, position: .center)
    }

    private func volumeSymbol(_ v: Double) -> String {
        v < 0.01 ? "speaker.fill" : v < 0.34 ? "speaker.wave.1.fill" : v < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }

    private func present(force: Bool = false, position: HUDPosition? = nil, on displayID: CGDirectDisplayID? = nil) {
        guard state.ui.hudEnabled || force else { return }
        if state.ui.hudHideInFullScreen && Self.frontAppIsFullScreen() { return }
        let chosen = displayID.flatMap { id in
            NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
        }
        guard let screen = chosen ?? NSScreen.main, let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        let f = screen.visibleFrame
        let origin: NSPoint
        switch position ?? state.ui.hudPosition {
        case .bottom: origin = NSPoint(x: f.midX - size.width / 2, y: f.minY + 90)
        case .center: origin = NSPoint(x: f.midX - size.width / 2, y: f.midY - size.height / 2)
        case .top: origin = NSPoint(x: f.midX - size.width / 2, y: f.maxY - size.height - 20)
        case .topRight: origin = NSPoint(x: f.maxX - size.width - 20, y: f.maxY - size.height - 20)
        }
        window.setFrame(NSRect(origin: origin, size: size), display: true)
        window.alphaValue = 1
        window.orderFrontRegardless()
        hideWork?.cancel()
        // Hides 1.5 s after the last change with a short fade; no fade with Reduce Motion (Q-11).
        let work = DispatchWorkItem { [weak self] in
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { self?.window.orderOut(nil); return }
            NSAnimationContext.runAnimationGroup({ c in c.duration = 0.15; self?.window.animator().alphaValue = 0 }) {
                MainActor.assumeIsolated { self?.window.orderOut(nil) }
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    static func frontAppIsFullScreen() -> Bool {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        let screens = NSScreen.screens.map(\.frame.size)
        return list.contains { w in
            guard (w[kCGWindowOwnerPID as String] as? Int32) == pid, (w[kCGWindowLayer as String] as? Int) == 0,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
            return screens.contains { $0.width == b["Width"] && $0.height == b["Height"] }
        }
    }
}

struct HUDView: View {
    @ObservedObject var model: HUDModel
    @EnvironmentObject var state: AppState
    var body: some View {
        VStack(spacing: 8) {
            if let h = model.headline { row(h, big: true) }
            ForEach(model.rows) { row($0, big: false) }
        }
        .padding(14)
        .frame(width: 280)
        .background(VisualEffect().clipShape(RoundedRectangle(cornerRadius: 16)))
    }

    @ViewBuilder func row(_ r: HUDRow, big: Bool) -> some View {
        if !r.showsLevel {
            Text(r.title).font(.system(size: 17, weight: .semibold)).lineLimit(2).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity).padding(.vertical, 6)
        } else {
            levelRow(r, big: big)
        }
    }

    func levelRow(_ r: HUDRow, big: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: r.symbol).font(.system(size: big ? 18 : 12)).frame(width: big ? 26 : 18)
                .foregroundStyle(r.muted ? Color.red : Color.primary)
            VStack(alignment: .leading, spacing: 3) {
                Text(r.title).font(.system(size: big ? 12 : 10, weight: big ? .semibold : .regular)).lineLimit(1)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.15))
                        Capsule().fill(r.muted ? AnyShapeStyle(Color.secondary) : state.ui.accentFill)
                            .frame(width: max(0, min(1, r.level / r.maxLevel)) * g.size.width)
                        if r.maxLevel > 1 {
                            Rectangle().fill(Color.primary.opacity(0.6)).frame(width: 1.5).offset(x: g.size.width / r.maxLevel)
                        }
                    }
                }.frame(height: big ? 6 : 4)
            }
            Text(percent(r.level)).font(.system(size: big ? 11 : 9).monospacedDigit()).foregroundStyle(.secondary).frame(width: 38, alignment: .trailing)
        }
    }
}
