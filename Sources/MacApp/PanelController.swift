import AppKit
import SwiftUI
import Combine
import AppModel

/// The panel under the menu bar icon. It closes when the user clicks elsewhere.
@MainActor
final class PanelController: NSObject, NSWindowDelegate {
    let state: AppState
    let window: NSPanel
    var anchor: () -> NSRect? = { nil }
    private var outsideMonitor: Any?
    private var keyMonitor: Any?
    private var bag: Set<AnyCancellable> = []

    init(state: AppState, openSettings: @escaping (SettingsPage?) -> Void) {
        self.state = state
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 400),
                         styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless], backing: .buffered, defer: true)
        super.init()
        window.isFloatingPanel = true
        window.level = .popUpMenu
        window.hasShadow = true
        window.backgroundColor = .clear
        window.isOpaque = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        window.isMovable = false
        window.hidesOnDeactivate = false
        window.delegate = self
        let root = PanelView(openSettings: { page in openSettings(page) }, close: { [weak self] in self?.hide() })
            .environmentObject(state)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = [.intrinsicContentSize, .preferredContentSize]
        window.contentView = host
        // Follow the content's size, keeping the top edge under the menu bar.
        host.publisher(for: \.intrinsicContentSize).sink { [weak self] _ in self?.position() }.store(in: &bag)
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.position() }
        }
    }

    var isVisible: Bool { window.isVisible }

    func toggle() { isVisible ? hide() : show() }

    func show() {
        position()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.window.isKeyWindow else { return e }
            switch e.keyCode {
            case 53: self.hide(); return nil                                     // Esc
            case 123, 124:                                                        // ← →: switch tabs
                if e.window?.firstResponder is NSTextView { return e }
                let tabs = PanelTab.allCases
                if let i = tabs.firstIndex(of: self.state.ui.tab) {
                    self.state.ui.tab = tabs[(i + (e.keyCode == 124 ? 1 : tabs.count - 1)) % tabs.count]
                }
                return nil
            default: return e
            }
        }
    }

    func hide() {
        window.orderOut(nil)
        if let m = outsideMonitor { NSEvent.removeMonitor(m) }
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        outsideMonitor = nil; keyMonitor = nil
    }

    func position() {
        guard let content = window.contentView else { return }
        let size = content.fittingSize
        let screen = NSScreen.screens.first { s in anchor().map { s.frame.intersects($0) } ?? false } ?? NSScreen.main
        guard let vis = screen?.visibleFrame else { return }
        let h = min(size.height, vis.height - 12)
        let a = anchor() ?? NSRect(x: vis.maxX - 200, y: vis.maxY, width: 0, height: 0)
        var x = a.midX - size.width / 2
        x = min(max(x, vis.minX + 8), vis.maxX - size.width - 8)
        window.setFrame(NSRect(x: x, y: vis.maxY - h - 4, width: size.width, height: h), display: true)
    }

    func windowDidResignKey(_ notification: Notification) {
        // Keep the panel while a menu or popover from it is open; close when another app takes over.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, !NSApp.isActive else { return }
            self.hide()
        }
    }
}
