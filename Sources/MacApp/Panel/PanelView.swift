import SwiftUI
import AppModel
import SoundCore

struct PanelView: View {
    @EnvironmentObject var state: AppState
    var openSettings: (SettingsPage?) -> Void
    var close: () -> Void
    @State private var contentHeight: CGFloat = 200

    var body: some View {
        let scale = state.ui.scale
        let maxHeight = (NSScreen.main?.visibleFrame.height ?? 800) - 110
        VStack(spacing: 0) {
            PanelHeader(openSettings: openSettings)
            TabBar()
                .padding(.horizontal, 10).padding(.bottom, 6)
            if let n = state.sound.notice {
                NoticeBar(text: n) { state.sound.notice = nil }
                    .padding(.horizontal, 10).padding(.bottom, 6)
                    .task(id: n) { try? await Task.sleep(nanoseconds: 4_000_000_000); if state.sound.notice == n { state.sound.notice = nil } }
            }
            if let f = state.sound.fallback {
                FallbackBar(text: f.text(state.sound)) { state.sound.retryProcessing() }
                    .padding(.horizontal, 10).padding(.bottom, 6)
            } else if let p = state.sound.problem {
                NoticeBar(text: p, tint: .orange) { state.sound.applyRouting() }
                    .padding(.horizontal, 10).padding(.bottom, 6)
            }
            DisplayNotices()
                .padding(.horizontal, 10)
            AppNotices(openSettings: openSettings)
                .padding(.horizontal, 10).padding(.bottom, 6)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(state.ui.cards(for: state.ui.tab)) { card in
                        CardView(card: card, openSettings: openSettings)
                    }
                    if state.ui.cards(for: state.ui.tab).isEmpty {
                        Text("No cards here. Choose them in Settings › Panel.").font(.callout).foregroundStyle(.secondary).padding()
                    }
                }
                .padding(.horizontal, 10).padding(.bottom, 10)
                .background(GeometryReader { g in Color.clear.preference(key: HeightKey.self, value: g.size.height) })
            }
            .frame(height: min(contentHeight, maxHeight - 90))
            .onPreferenceChange(HeightKey.self) { contentHeight = $0 }
        }
        .frame(width: 360 * scale)
        .background(VisualEffect().clipShape(RoundedRectangle(cornerRadius: 14)))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.08)))
        .overlay(alignment: .top) { if state.ui.seasonalActive { Snow().frame(maxWidth: .infinity).frame(height: 40).allowsHitTesting(false) } }
        .background(ScrollCatcher { steps, fine in
            for _ in 0..<abs(steps) { state.sound.nudgeMaster(up: steps > 0, fine: fine) }
        })
        .onAppear { if state.sound.devices.contains(where: { $0.transport == .bluetooth }) { state.battery.refresh() } }
    }
}

private struct HeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct PanelHeader: View {
    @EnvironmentObject var state: AppState
    var openSettings: (SettingsPage?) -> Void
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "dial.medium.fill").foregroundStyle(state.ui.accentFill)
            Text("GRABWELL").font(.system(size: 12, weight: .bold)).tracking(1.5)
            Spacer()
            SleepTimerButton()
            IconButton(symbol: "gearshape", help: "Settings") { openSettings(nil) }
        }
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 6)
    }
}

struct TabBar: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        let segmented = state.ui.segmentedNavigation ?? (state.ui.size == .compact)
        if segmented {
            Picker("", selection: $state.ui.tab) {
                ForEach(PanelTab.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
        } else {
            HStack(spacing: 2) {
                ForEach(PanelTab.allCases) { t in
                    Button { state.ui.tab = t } label: {
                        Text(t.title).font(.system(size: 12, weight: state.ui.tab == t ? .semibold : .regular))
                            .padding(.vertical, 4).frame(maxWidth: .infinity)
                            .background(RoundedRectangle(cornerRadius: 7).fill(state.ui.tab == t ? Color.primary.opacity(0.1) : .clear))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
    }
}

struct NoticeBar: View {
    var text: String
    var tint: Color = .accentColor
    var action: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: tint == .orange ? "exclamationmark.triangle.fill" : "info.circle.fill").foregroundStyle(tint)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(tint == .orange ? "Retry" : "OK", action: action).controlSize(.small)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(tint.opacity(0.12)))
    }
}

/// Audio processing went back to normal playback (B-24).
struct FallbackBar: View {
    var text: String
    var retry: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                ProgressView().controlSize(.mini)
                Text("Waiting for supported audio").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Retry", action: retry).controlSize(.small)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
    }
}

struct CardView: View {
    let card: PanelCard
    var openSettings: (SettingsPage?) -> Void
    var body: some View {
        switch card {
        case .hero: HeroCard()
        case .outputs: OutputsCard()
        case .apps: AppsCard(openSettings: openSettings)
        case .input: InputCard()
        case .nowPlaying: NowPlayingCard()
        case .inputMix: InputMixCard(openSettings: openSettings)
        case .displays: DisplaysCard()
        case .presets: PresetsCard()
        }
    }
}

/// Gentle falling snow for the seasonal header (15 Dec – 5 Jan, or always if chosen).
struct Snow: View {
    var body: some View {
        GeometryReader { g in
            TimelineView(.animation(minimumInterval: 1 / 20)) { t in
                Canvas { ctx, size in
                    let time = t.date.timeIntervalSinceReferenceDate
                    for i in 0..<18 {
                        let seed = Double(i) * 7.31
                        let x = (sin(seed) * 0.5 + 0.5) * size.width + sin(time * 0.7 + seed) * 6
                        let y = (time * (6 + Double(i % 5)) + seed * 3).truncatingRemainder(dividingBy: size.height + 6) - 3
                        let r = 1.0 + Double(i % 3) * 0.6
                        ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r * 2, height: r * 2)), with: .color(.white.opacity(0.7)))
                    }
                }
                .frame(width: g.size.width, height: g.size.height)
            }
        }
    }
}
