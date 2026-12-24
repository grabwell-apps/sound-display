import SwiftUI
import AppKit
import AppModel

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt64(s, radix: 16) ?? 0x3D7BF7
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

extension UISettings {
    var accentColor: Color { accent == .system ? .accentColor : Color(hex: accentHex) }
    var accentFill: AnyShapeStyle {
        switch accent {
        case .system: return AnyShapeStyle(Color.accentColor)
        case .custom: return AnyShapeStyle(Color(hex: accentHex))
        case .gradient: return AnyShapeStyle(LinearGradient(colors: [Color(hex: accentHex), Color(hex: accentHex2)], startPoint: .leading, endPoint: .trailing))
        }
    }
}

/// A quiet level slider: a thin bar until the pointer is in its row, then a capsule thumb appears.
struct LevelSlider: View {
    @EnvironmentObject var state: AppState
    var value: Double
    var range: ClosedRange<Double> = 0...1
    var level: Double? = nil
    var marker: Double? = nil
    var locked = false
    var muted = false
    var hovering = false
    var label: String
    /// Double-click puts the slider back to its default (e.g. 0 dB in Input Mix, E-06).
    var onReset: (() -> Void)? = nil
    var onChange: (Double) -> Void
    @State private var dragging = false

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let frac = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12)).frame(height: 6)
                if let level, level > 0.001 {
                    Capsule().fill(Color.green.opacity(0.35)).frame(width: max(0, min(1, level)) * w, height: 6)
                }
                Capsule().fill(muted || locked ? AnyShapeStyle(Color.secondary.opacity(0.5)) : state.ui.accentFill)
                    .frame(width: max(6, min(1, max(0, frac)) * w), height: 6)
                if let marker {
                    let mf = (marker - range.lowerBound) / (range.upperBound - range.lowerBound)
                    Rectangle().fill(state.ui.accentColor.opacity(0.8)).frame(width: 2, height: 10).offset(x: mf * w - 1)
                }
                if (hovering || dragging) && !locked {
                    Capsule().fill(Color.white).shadow(radius: 1)
                        .frame(width: 18, height: 12)
                        .opacity(dragging ? 0.75 : 1)
                        .offset(x: min(max(0, frac * w - 9), w - 18))
                }
            }
            .frame(height: 16)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                guard !locked else { return }
                dragging = true
                let f = min(max(0, d.location.x / w), 1)
                onChange(range.lowerBound + f * (range.upperBound - range.lowerBound))
            }.onEnded { _ in dragging = false })
            .simultaneousGesture(TapGesture(count: 2).onEnded { if !locked { onReset?() } })
        }
        .frame(height: 16)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(Int((value * 100).rounded())) percent")
        .accessibilityAdjustableAction { dir in
            guard !locked else { return }
            onChange(min(max(range.lowerBound, value + (dir == .increment ? 0.05 : -0.05)), range.upperBound))
        }
        .help(locked ? "This device's volume can't be changed" : label)
    }
}

/// Catches scroll-wheel events over a view (SwiftUI has no scroll-wheel handler on macOS).
struct ScrollCatcher: NSViewRepresentable {
    var onScroll: (_ steps: Int, _ fine: Bool) -> Void
    func makeNSView(context: Context) -> CatcherView { let v = CatcherView(); v.onScroll = onScroll; return v }
    func updateNSView(_ v: CatcherView, context: Context) { v.onScroll = onScroll }
    final class CatcherView: NSView {
        var onScroll: (Int, Bool) -> Void = { _, _ in }
        private var remainder: CGFloat = 0
        override func scrollWheel(with e: NSEvent) {
            // Only take vertical scrolls with no momentum leftovers from the list's own scrolling.
            guard abs(e.scrollingDeltaY) > abs(e.scrollingDeltaX) else { super.scrollWheel(with: e); return }
            remainder += e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / 12 : e.scrollingDeltaY
            let steps = Int(remainder)
            if steps != 0 { remainder -= CGFloat(steps); onScroll(steps, e.modifierFlags.contains([.shift, .option])) }
        }
        override func hitTest(_ point: NSPoint) -> NSView? {
            // Let clicks through; scroll events go to the deepest view under the pointer, which is this one.
            NSApp.currentEvent?.type == .scrollWheel ? super.hitTest(point) : nil
        }
    }
}

/// A rounded card with a title and a fold chevron.
struct Card<Content: View, Accessory: View>: View {
    @EnvironmentObject var state: AppState
    let card: PanelCard
    var title: String? = nil
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    var body: some View {
        let folded = state.ui.collapsed.contains(card)
        VStack(alignment: .leading, spacing: 8) {
            if card != .hero {
                HStack(spacing: 6) {
                    Text(title ?? card.title).font(.system(size: 11 * state.ui.scale, weight: .semibold)).foregroundStyle(.secondary)
                        .textCase(.uppercase)
                    Spacer()
                    accessory()
                    Button {
                        if folded { state.ui.collapsed.remove(card) } else { state.ui.collapsed.insert(card) }
                    } label: {
                        Image(systemName: "chevron.down").rotationEffect(.degrees(folded ? -90 : 0))
                            .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    }.buttonStyle(.plain).help(folded ? "Show" : "Fold")
                }
            }
            if !folded || card == .hero { content() }
        }
        .padding(10 * state.ui.scale)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.05)))
    }
}

extension Card where Accessory == EmptyView {
    init(card: PanelCard, title: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.card = card; self.title = title; self.accessory = { EmptyView() }; self.content = content
    }
}

/// A small round icon button.
struct IconButton: View {
    var symbol: String
    var help: String
    var active = false
    var tint: Color? = nil
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint ?? (active ? Color.accentColor : Color.secondary))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }

func readout(_ v: Double, _ mode: Readout) -> String? {
    switch mode {
    case .off: return nil
    case .percent: return percent(v)
    case .decibels:
        guard v > 0.0001 else { return "−∞ dB" }
        return String(format: "%.0f dB", 20 * log10(v))
    }
}

/// Asks for a new name in a small window (used by Rename…).
@MainActor
func askForText(title: String, message: String, value: String) -> String? {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
    field.stringValue = value
    alert.accessoryView = field
    alert.addButton(withTitle: "OK")
    alert.addButton(withTitle: "Cancel")
    alert.window.initialFirstResponder = field
    NSApp.activate(ignoringOtherApps: true)
    return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
}
