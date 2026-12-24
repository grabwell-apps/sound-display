// Adapted from Crisp (https://github.com/didriksg/crisp, MIT licence, © 2026 Didrik Galteland; portions from FreeDisplay, MIT). See ThirdPartyNotices.
//
// Brightness above 100% with the Metal technique: one invisible, click-through, full-screen window per
// display whose Metal layer holds a single extended-dynamic-range colour and multiplies everything beneath
// it into the screen's HDR headroom. It re-presents at 5 fps for as long as it exists (WindowServer drops
// the effect from an idle layer), and only appears once its first frame has landed, so it never flashes.

import AppKit
import Metal
import QuartzCore

@MainActor
final class EDROverlays {
    private struct Overlay {
        let window: NSWindow
        let layer: CAMetalLayer
        var factor: Double
        var timer: Timer?
        var revealed = false
        var presentsPending = 0
        var lastPresent = Date()
        var renderPending = false
    }

    private var overlays: [CGDirectDisplayID: Overlay] = [:]
    private let device = MTLCreateSystemDefaultDevice()
    private lazy var commandQueue = device?.makeCommandQueue()

    var activeIDs: [CGDirectDisplayID] { Array(overlays.keys) }
    /// A Metal device exists (checked once).
    nonisolated static let metalAvailable = MTLCreateSystemDefaultDevice() != nil

    /// Sets the multiplier; 1 (or less) removes the overlay. Returns false if one was needed but couldn't
    /// be made (no screen or no Metal).
    @discardableResult
    func setFactor(_ factor: Double, for id: CGDirectDisplayID) -> Bool {
        guard factor > 1.001 else { remove(id); return true }
        if overlays[id] == nil { guard make(id) else { return false } }
        guard var o = overlays[id] else { return false }
        guard abs(o.factor - factor) > 0.005 else { return true }
        o.factor = factor
        overlays[id] = o
        render(id)
        return true
    }

    func remove(_ id: CGDirectDisplayID) {
        overlays[id]?.timer?.invalidate()
        overlays[id]?.window.close()
        overlays[id] = nil
    }

    func removeAll() { for id in Array(overlays.keys) { remove(id) } }

    /// Drops overlays of displays that went away and re-fits the rest.
    func refit() {
        for (id, o) in overlays {
            guard let screen = DisplayReaders.screen(id) else { remove(id); continue }
            if o.window.frame != screen.frame {
                o.window.setFrame(screen.frame, display: true)
                o.layer.frame = CGRect(origin: .zero, size: screen.frame.size)
            }
        }
    }

    private func make(_ id: CGDirectDisplayID) -> Bool {
        guard let screen = DisplayReaders.screen(id), let device else { return false }
        let window = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        // Shielding level: above everything, so WindowServer never treats it as idle and drops the filter.
        window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.stationary, .canJoinAllSpaces, .ignoresCycle, .canJoinAllApplications, .fullScreenAuxiliary]
        window.hasShadow = false
        window.alphaValue = 0   // hidden until the first frame lands

        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .rgba16Float
        layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        layer.wantsExtendedDynamicRangeContent = true
        layer.isOpaque = false
        layer.frame = CGRect(origin: .zero, size: screen.frame.size)
        layer.drawableSize = CGSize(width: 1, height: 1)   // one uniform colour: a 1×1 drawable is enough
        layer.compositingFilter = "multiply"

        let host = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        host.wantsLayer = true
        host.layer = layer
        window.contentView = host
        window.orderFrontRegardless()

        overlays[id] = Overlay(window: window, layer: layer, factor: 1)
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.render(id) }
        }
        RunLoop.main.add(timer, forMode: .common)
        overlays[id]?.timer = timer
        // Fallback reveal in case the first frame's completion is slow.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.reveal(id) }
        return true
    }

    private func render(_ id: CGDirectDisplayID) {
        guard var o = overlays[id] else { return }
        if let screen = DisplayReaders.screen(id), o.window.frame != screen.frame {
            o.window.setFrame(screen.frame, display: true)
            o.layer.frame = CGRect(origin: .zero, size: screen.frame.size)
        }
        // At most two presents in flight, so nextDrawable() never blocks the main thread; resets after 1 s
        // of silence (display asleep mid-flight).
        if o.presentsPending >= 2 {
            if Date().timeIntervalSince(o.lastPresent) < 1 {
                o.renderPending = true
                overlays[id] = o
                return
            }
            o.presentsPending = 0
            o.lastPresent = Date()
        }
        guard let commandQueue, let drawable = o.layer.nextDrawable() else { return }
        o.presentsPending += 1
        o.renderPending = false
        overlays[id] = o

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let f = o.factor
        pass.colorAttachments[0].clearColor = MTLClearColor(red: f, green: f, blue: f, alpha: 1)
        guard let cmd = commandQueue.makeCommandBuffer(), let encoder = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.endEncoding()
        drawable.addPresentedHandler { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, var done = self.overlays[id] else { return }
                done.presentsPending = max(0, done.presentsPending - 1)
                done.lastPresent = Date()
                self.overlays[id] = done
                if done.renderPending { self.render(id) }
            }
        }
        cmd.present(drawable)
        if !o.revealed {
            cmd.addCompletedHandler { [weak self] _ in DispatchQueue.main.async { self?.reveal(id) } }
        }
        cmd.commit()
    }

    private func reveal(_ id: CGDirectDisplayID) {
        guard var o = overlays[id], !o.revealed else { return }
        o.revealed = true
        overlays[id] = o
        o.window.alphaValue = 1
    }
}
