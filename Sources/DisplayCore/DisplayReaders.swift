// Adapted from Crisp (https://github.com/didriksg/crisp, MIT licence, © 2026 Didrik Galteland; portions from FreeDisplay, MIT). See ThirdPartyNotices.
//
// Read-only questions about a display: ids, uuid, name, kind, modes, EDR headroom. Nothing here changes
// anything.

import AppKit
import ColorSync
import CoreGraphics
import CPrivate

enum DisplayReaders {
    /// Apple's EDID vendor id ("APP"); the built-in panel reports it too.
    static let appleVendor: UInt32 = 0x0610

    static func activeDisplays() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    /// Every display the window server knows, including switched-off ones.
    static func allDisplaysIncludingDisabled() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 64)
        let n = gsd_all_displays(&ids, UInt32(ids.count))
        return Array(ids.prefix(Int(n)))
    }

    static func uuid(_ id: CGDirectDisplayID) -> String? {
        guard let cf = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, cf) as String?
    }

    static func info(_ id: CGDirectDisplayID) -> [String: Any]? {
        gsd_display_info(id) as? [String: Any]
    }

    /// The stable physical location CoreDisplay reports (nil for virtual displays and when unknown).
    static func location(_ id: CGDirectDisplayID) -> String? {
        info(id)?["IODisplayLocation"] as? String
    }

    static func screen(_ id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
    }

    static func name(_ id: CGDirectDisplayID, info: [String: Any]?) -> String {
        if let n = screen(id)?.localizedName, !n.isEmpty { return n }
        if let names = info?["DisplayProductName"] as? [String: String] {
            if let n = names["en_US"] ?? names.values.first, !n.isEmpty { return n }
        }
        if let n = info?["DisplayProductName"] as? String, !n.isEmpty { return n }
        return CGDisplayIsBuiltin(id) != 0 ? "Built-in Display" : "Display \(id)"
    }

    /// Virtual: CoreDisplay says so (CGVirtualDisplay, Sidecar-style devices) or it's an AirPlay screen.
    static func isVirtual(_ id: CGDirectDisplayID, info: [String: Any]?) -> Bool {
        if CGDisplayIsBuiltin(id) != 0 { return false }
        if (info?["kCGDisplayIsVirtualDevice"] as? Bool) == true { return true }
        if (info?["kCGDisplayIsAirPlay"] as? Bool) == true { return true }
        return false
    }

    /// macOS changes this display's backlight itself: the built-in, and Apple externals (Studio Display,
    /// Pro Display XDR). Every other monitor goes to DDC.
    static func hasNativeBrightness(_ id: CGDirectDisplayID) -> Bool {
        guard gsd_native_brightness_available() else { return false }
        if CGDisplayIsBuiltin(id) != 0 { return true }
        return CGDisplayVendorNumber(id) == appleVendor && gsd_can_change_brightness(id)
    }

    /// How far above SDR white the screen can go (1 = not at all). Below 1.05 is noise; capped at 2 (200%)
    /// so the boost range is spent evenly, as Crisp does.
    static func maxUpscale(_ id: CGDirectDisplayID) -> Double {
        guard let s = screen(id) else { return 1 }
        let headroom = Double(s.maximumPotentialExtendedDynamicRangeColorComponentValue)
        return headroom > 1.05 ? min(headroom, 2) : 1
    }

    // MARK: - Modes

    static let modeOptions = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
    /// kDisplayModeDefaultFlag in a CGDisplayMode's IOKit flags.
    static let defaultIOFlag: UInt32 = 0x4

    static func cgModes(_ id: CGDirectDisplayID) -> [CGDisplayMode] {
        (CGDisplayCopyAllDisplayModes(id, modeOptions) as? [CGDisplayMode]) ?? []
    }

    static func raw(_ m: CGDisplayMode) -> RawMode {
        RawMode(id: m.ioDisplayModeID, width: m.width, height: m.height, pixelWidth: m.pixelWidth,
                pixelHeight: m.pixelHeight, refreshRate: m.refreshRate, usable: m.isUsableForDesktopGUI(),
                isDefault: m.ioFlags & defaultIOFlag != 0)
    }

    /// Must be 212 bytes, the size the private call is told (checked by a unit test).
    static let cgsDescriptionSize = MemoryLayout<GSDModeDescription>.size

    static func cgsRecords(_ id: CGDirectDisplayID) -> [CGSModeRecord] {
        let count = gsd_mode_count(id)
        guard count > 0 else { return [] }
        var out: [CGSModeRecord] = []
        out.reserveCapacity(Int(count))
        for i in 0..<count {
            var d = GSDModeDescription()
            guard gsd_mode_description(id, i, &d) else { continue }
            out.append(CGSModeRecord(id: Int32(bitPattern: d.modeNumber), width: Int(d.width), height: Int(d.height),
                                     freq: Int(d.freq), density: d.density, flags: d.flags))
        }
        return out
    }

    static func modes(_ id: CGDirectDisplayID) -> (all: [DisplayMode], current: DisplayMode?) {
        let all = ModeList.build(publicModes: cgModes(id).map(raw), cgsRecords: cgsRecords(id)) { mode in
            gsd_mode_is_vrr(id, mode) == 1
        }
        let current = CGDisplayCopyDisplayMode(id).map { ModeList.current(raw($0), in: all) }
        return (all, current)
    }
}
