// Adapted from Crisp (https://github.com/didriksg/crisp, MIT licence, © 2026 Didrik Galteland; portions from FreeDisplay, MIT). See ThirdPartyNotices.
//
// Builds the mode list a display offers: the public modes plus the HiDPI modes macOS hides, with variable
// refresh, native and default marked, duplicates removed. Pure logic (the readers in DisplayReaders.swift
// feed it), so it is unit-tested.

import Foundation

/// One mode as the public CoreGraphics list reports it.
struct RawMode: Equatable {
    var id: Int32
    var width: Int
    var height: Int
    var pixelWidth: Int
    var pixelHeight: Int
    var refreshRate: Double
    var usable: Bool = true
    var isDefault: Bool = false
}

/// One row of the private CGS mode list.
struct CGSModeRecord: Equatable {
    var id: Int32
    var width: Int
    var height: Int
    var freq: Int
    var density: Float
    var flags: UInt32

    static let unusableFlag: UInt32 = 0x4000_0000
    /// The display's default (EDID-preferred) timing.
    static let defaultFlag: UInt32 = 0x0000_0004
    var usable: Bool { flags & Self.unusableFlag == 0 }
    var isDefault: Bool { flags & Self.defaultFlag != 0 }
}

enum ModeList {
    /// Rate shown for a mode that reports 0 Hz ("the display's default", usually a built-in LCD).
    static let defaultRate = 60.0

    static func build(publicModes: [RawMode], cgsRecords: [CGSModeRecord],
                      isVRR: ((Int32) -> Bool)? = nil) -> [DisplayMode] {
        let usablePublic = publicModes.filter(\.usable)
        let native = nativePixels(usablePublic.isEmpty ? publicModes : usablePublic)
        let aspect = nativeAspect(usablePublic.isEmpty ? publicModes : usablePublic)
        let variable = variableModeIDs(cgsRecords, isVRR: isVRR)

        var out: [DisplayMode] = []
        var seenIDs = Set<Int32>()
        func add(_ m: DisplayMode) {
            guard seenIDs.insert(m.id).inserted else { return }
            // Same size, pixels, rate and kind under another number: keep one, preferring the default.
            if let i = out.firstIndex(where: { sameLook($0, m) }) {
                if m.isDefault && !out[i].isDefault { out[i] = m }
                return
            }
            out.append(m)
        }

        for r in usablePublic {
            add(DisplayMode(id: r.id, width: r.width, height: r.height, pixelWidth: r.pixelWidth, pixelHeight: r.pixelHeight,
                            refreshRate: r.refreshRate > 0 ? r.refreshRate : defaultRate, hiDPI: r.pixelWidth > r.width,
                            isVRR: variable.contains(r.id), isDefault: r.isDefault))
        }
        // GPU-scaled HiDPI modes CG leaves out; same number space, switched through CGSConfigureDisplayMode.
        for c in cgsRecords where c.usable && c.density >= 1.5 && !seenIDs.contains(c.id) && c.height > 0 {
            // Panel aspect only: off-aspect HiDPI modes would show pillar-boxed.
            if aspect > 0, abs(Double(c.width) / Double(c.height) - aspect) / aspect >= 0.02 { continue }
            let pw = Int((Float(c.width) * c.density).rounded()), ph = Int((Float(c.height) * c.density).rounded())
            add(DisplayMode(id: c.id, width: c.width, height: c.height, pixelWidth: pw, pixelHeight: ph,
                            refreshRate: c.freq > 0 ? Double(c.freq) : defaultRate, hiDPI: pw > c.width,
                            isVRR: variable.contains(c.id), isDefault: c.isDefault))
        }

        // Native: the panel's full pixel size shown 1:1. If no 1:1 mode exists, the full-size HiDPI ones.
        if let native {
            var any = false
            for i in out.indices where !out[i].hiDPI && out[i].pixelWidth == native.w && out[i].pixelHeight == native.h {
                out[i].isNative = true; any = true
            }
            if !any {
                for i in out.indices where out[i].pixelWidth == native.w && out[i].pixelHeight == native.h { out[i].isNative = true }
            }
        }

        return out.sorted { a, b in
            if a.width != b.width { return a.width > b.width }
            if a.height != b.height { return a.height > b.height }
            if a.refreshRate != b.refreshRate { return a.refreshRate > b.refreshRate }
            if a.isVRR != b.isVRR { return a.isVRR }
            if a.hiDPI != b.hiDPI { return a.hiDPI }
            return a.id < b.id
        }
    }

    static func sameLook(_ a: DisplayMode, _ b: DisplayMode) -> Bool {
        a.width == b.width && a.height == b.height && a.pixelWidth == b.pixelWidth && a.pixelHeight == b.pixelHeight
            && abs(a.refreshRate - b.refreshRate) < 0.01 && a.isVRR == b.isVRR
    }

    /// The panel's pixel size: the largest 1:1 mode, or the largest mode if all are scaled.
    static func nativePixels(_ modes: [RawMode]) -> (w: Int, h: Int)? {
        let unscaled = modes.filter { $0.pixelWidth == $0.width && $0.pixelHeight == $0.height }
        let pool = unscaled.isEmpty ? modes : unscaled
        guard let m = pool.max(by: { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }) else { return nil }
        return (m.pixelWidth, m.pixelHeight)
    }

    static func nativeAspect(_ modes: [RawMode]) -> Double {
        guard let n = nativePixels(modes), n.h > 0 else { return 0 }
        return Double(n.w) / Double(n.h)
    }

    /// The variable-refresh member of each pair of otherwise identical usable modes (same size, rate and
    /// density). WindowServer's answer (`isVRR`) wins when it marks exactly one of the pair; otherwise the
    /// one without the default flag is variable, else the lower number. Panels without variable refresh
    /// have no such pairs.
    static func variableModeIDs(_ records: [CGSModeRecord], isVRR: ((Int32) -> Bool)? = nil) -> Set<Int32> {
        var groups: [String: [CGSModeRecord]] = [:]
        for r in records where r.usable {
            groups["\(r.width)x\(r.height)@\(r.freq)@\(String(format: "%.2f", r.density))", default: []].append(r)
        }
        var out = Set<Int32>()
        for pair in groups.values where pair.count == 2 {
            if let isVRR {
                let marked = pair.filter { isVRR($0.id) }
                if marked.count == 1 { out.insert(marked[0].id); continue }
            }
            let defaults = pair.filter(\.isDefault)
            if defaults.count == 1, let other = pair.first(where: { !$0.isDefault }) {
                out.insert(other.id)
            } else if let lower = pair.min(by: { $0.id < $1.id }) {
                out.insert(lower.id)
            }
        }
        return out
    }

    /// The listed mode that is the display's current one: by number, else by look.
    static func current(_ raw: RawMode, in modes: [DisplayMode]) -> DisplayMode {
        if let m = modes.first(where: { $0.id == raw.id }) { return m }
        let rate = raw.refreshRate > 0 ? raw.refreshRate : defaultRate
        let made = DisplayMode(id: raw.id, width: raw.width, height: raw.height, pixelWidth: raw.pixelWidth,
                               pixelHeight: raw.pixelHeight, refreshRate: rate, hiDPI: raw.pixelWidth > raw.width,
                               isDefault: raw.isDefault)
        return modes.first(where: { sameLook($0, made) }) ?? made
    }
}
