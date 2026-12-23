// Adapted from Crisp (https://github.com/didriksg/crisp, MIT licence, © 2026 Didrik Galteland; portions from FreeDisplay, MIT). See ThirdPartyNotices.
//
// Virtual displays through the private CGVirtualDisplay class. A virtual display lives exactly as long as
// we hold its object: destroying one is dropping the reference.

import Foundation
import CoreGraphics
import CPrivate

final class VirtualDisplays {
    /// Vendor id stamped on every virtual display we make ("GS"); it must not be 0 or creation fails.
    static let vendorID: UInt32 = 0x4753

    /// Strong references; removing an entry destroys that display.
    private var objects: [CGDirectDisplayID: CGVirtualDisplay] = [:]
    private var nextProduct: UInt32 = 1

    static var isSupported: Bool { NSClassFromString("CGVirtualDisplay") != nil }

    func isOurs(_ id: CGDirectDisplayID) -> Bool {
        objects[id] != nil
    }

    var ids: [CGDirectDisplayID] { Array(objects.keys) }

    /// Must run on the main thread (CGVirtualDisplay's initialiser returns nil elsewhere). `width`/`height`
    /// are pixels; with `hiDPI` the display also offers the half-size 2× mode and starts in it.
    func create(name: String, width: Int, height: Int, refreshRate: Double, hiDPI: Bool) -> CGDirectDisplayID? {
        dispatchPrecondition(condition: .onQueue(.main))
        guard Self.isSupported, let w = UInt32(exactly: width), let h = UInt32(exactly: height), w >= 16, h >= 16 else { return nil }
        let rate = refreshRate > 0 ? refreshRate : 60

        let descriptor = CGVirtualDisplayDescriptor()
        let ppi = 110.0
        descriptor.sizeInMillimeters = CGSize(width: Double(w) / ppi * 25.4, height: Double(h) / ppi * 25.4)
        descriptor.maxPixelsWide = w
        descriptor.maxPixelsHigh = h
        descriptor.name = name.isEmpty ? "Virtual Display" : name
        descriptor.vendorID = Self.vendorID
        // Unique per display in this run, so macOS doesn't merge two of ours.
        descriptor.productID = nextProduct
        descriptor.serialNum = UInt32.random(in: 1...UInt32.max)
        nextProduct &+= 1
        // Queue and colour primaries are left unset on purpose (setting them can stop creation).

        guard let display = CGVirtualDisplay(descriptor: descriptor) else { return nil }
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = hiDPI
        var sizes = [(UInt(w), UInt(h))]
        if hiDPI, w >= 32, h >= 32 { sizes.append((UInt(w / 2), UInt(h / 2))) }
        settings.modes = sizes.compactMap { CGVirtualDisplayMode(width: $0.0, height: $0.1, refreshRate: rate) }
        guard display.apply(settings), display.displayID != kCGNullDirectDisplay else { return nil }
        let id = display.displayID
        objects[id] = display
        if hiDPI { preferHiDPIMode(id, pixelWidth: width, pixelHeight: height, rate: rate, triesLeft: 10) }
        return id
    }

    /// macOS gives a new virtual display a default mode of its own choosing; once it's online, switch to
    /// the 2× mode (retrying for up to ~3 s while it comes up).
    private func preferHiDPIMode(_ id: CGDirectDisplayID, pixelWidth: Int, pixelHeight: Int, rate: Double, triesLeft: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.objects[id] != nil, triesLeft > 0 else { return }
            if let cur = CGDisplayCopyDisplayMode(id), cur.pixelWidth == pixelWidth, cur.width == pixelWidth / 2 { return }
            if let target = DisplayReaders.cgModes(id).first(where: {
                $0.pixelWidth == pixelWidth && $0.pixelHeight == pixelHeight && $0.width == pixelWidth / 2
                    && abs($0.refreshRate - rate) < 0.5
            }), DisplayConfigurator.setMode(id, modeID: target.ioDisplayModeID, permanent: false) {
                return
            }
            self.preferHiDPIMode(id, pixelWidth: pixelWidth, pixelHeight: pixelHeight, rate: rate, triesLeft: triesLeft - 1)
        }
    }

    func destroy(_ id: CGDirectDisplayID) {
        objects[id] = nil
    }
}
