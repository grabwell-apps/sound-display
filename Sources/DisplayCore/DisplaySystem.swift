import Foundation
import CoreGraphics

/// How a display's brightness can be changed.
public enum BrightnessControl: String, Codable, Sendable {
    /// The Mac's own control (built-in screens, Apple Studio/Pro displays).
    case native
    /// DDC/CI commands over the cable (most external monitors on Apple silicon).
    case ddc
    /// Only by dimming the picture (gamma); shown with a half-circle icon.
    case software
    /// Nothing works (shown with a lock).
    case none
}

public enum UpscaleTechnique: String, Codable, CaseIterable, Sendable {
    /// Gamma tables: instant, lighter on battery (default; the only one for external HDR monitors).
    case gamma
    /// A Metal overlay using the screen's extended dynamic range: higher peak.
    case metal
}

/// Whether brightness above 100% can be shown on a display right now (Q-20, Q-21).
public enum UpscaleReadiness: String, Equatable, Sendable {
    /// It can, and what was asked for is showing.
    case ready
    /// The screen hasn't made its extra (EDR/HDR) range available yet: after wake or reconnect, while macOS
    /// switches the screen into EDR for the Metal overlay, or while an external monitor's HDR is off.
    case waitingForEDR
    /// It can't be applied for now: the screen isn't ready, Metal isn't available, or macOS refused the table.
    case unavailable
}

public struct DisplayMode: Hashable, Codable, Sendable, Identifiable {
    /// The system's mode number (what switching uses).
    public var id: Int32
    /// Size in points (what the desktop looks like).
    public var width: Int
    public var height: Int
    /// Size in pixels.
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var refreshRate: Double
    public var hiDPI: Bool
    /// Variable refresh rate (ProMotion/Adaptive-Sync) variant of a fixed mode with the same size and rate.
    public var isVRR: Bool
    public var isNative: Bool
    public var isDefault: Bool

    public init(id: Int32, width: Int, height: Int, pixelWidth: Int, pixelHeight: Int, refreshRate: Double, hiDPI: Bool,
                isVRR: Bool = false, isNative: Bool = false, isDefault: Bool = false) {
        self.id = id; self.width = width; self.height = height; self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight
        self.refreshRate = refreshRate; self.hiDPI = hiDPI; self.isVRR = isVRR; self.isNative = isNative; self.isDefault = isDefault
    }

    public var sizeLabel: String { "\(width) × \(height)" }
    public var rateLabel: String {
        let r = refreshRate.rounded() == refreshRate ? String(Int(refreshRate)) : String(format: "%.2f", refreshRate)
        return isVRR ? "\(r) Hz (variable)" : "\(r) Hz"
    }
}

public struct DisplayInfo: Identifiable, Equatable, Sendable {
    /// The current display id (changes across reconnects; use `uuid` to remember a display).
    public var id: CGDirectDisplayID
    /// Stable identity across reconnects and restarts.
    public var uuid: String
    public var name: String
    public var isBuiltIn: Bool
    public var isMain: Bool
    public var isVirtual: Bool
    /// A virtual display this app made.
    public var isOurVirtual: Bool
    public var control: BrightnessControl
    /// The monitor's speakers can be set over DDC (Apple silicon).
    public var hasVolume: Bool
    /// How far above 100% brightness the screen can go (1 = not at all; e.g. 2 on XDR screens).
    public var maxUpscale: Double
    public var modes: [DisplayMode]
    public var currentMode: DisplayMode?
    /// Can be switched off without unplugging (Apple silicon, macOS 15+; never the main or the last active screen).
    public var canDisconnect: Bool
    /// Where it sits in the arrangement, in points; the main display's top-left corner is (0, 0).
    public var bounds: CGRect

    public init(id: CGDirectDisplayID, uuid: String, name: String, isBuiltIn: Bool = false, isMain: Bool = false,
                isVirtual: Bool = false, isOurVirtual: Bool = false, control: BrightnessControl = .software,
                hasVolume: Bool = false, maxUpscale: Double = 1, modes: [DisplayMode] = [], currentMode: DisplayMode? = nil,
                canDisconnect: Bool = false, bounds: CGRect? = nil) {
        self.id = id; self.uuid = uuid; self.name = name; self.isBuiltIn = isBuiltIn; self.isMain = isMain
        self.isVirtual = isVirtual; self.isOurVirtual = isOurVirtual; self.control = control; self.hasVolume = hasVolume
        self.maxUpscale = maxUpscale; self.modes = modes; self.currentMode = currentMode; self.canDisconnect = canDisconnect
        self.bounds = bounds ?? CGRect(x: 0, y: 0, width: currentMode?.width ?? 1920, height: currentMode?.height ?? 1080)
    }
}

/// Everything the app needs from the Mac's displays. `CoreDisplaySystem` is the real one (low-level parts adapted
/// from Crisp, MIT); tests use `FakeDisplaySystem`, so no test changes a real screen.
public protocol DisplaySystem: AnyObject {
    /// Connected, active displays (including virtual ones).
    func displays() -> [DisplayInfo]
    /// Displays switched off with `disconnect` (they keep their uuid and name).
    func disconnectedDisplays() -> [DisplayInfo]
    /// Called on the main queue after displays are added, removed, woken or reconfigured.
    var onChange: (() -> Void)? { get set }

    /// Hardware brightness 0…1 (native or DDC), nil when it can't be read.
    func brightness(_ id: CGDirectDisplayID) -> Double?
    /// Sets hardware brightness 0…1 (native or DDC). Returns false when the display has no hardware control.
    @discardableResult func setBrightness(_ id: CGDirectDisplayID, _ value: Double) -> Bool
    /// Dims the picture in software: 1 = normal, 0 = black. Used below the hardware minimum ("Extra Dim") and for
    /// displays with no hardware control.
    func setDim(_ id: CGDirectDisplayID, _ factor: Double)
    /// Brightness above 100%: 1 = off, up to `maxUpscale`.
    func setUpscale(_ id: CGDirectDisplayID, _ factor: Double, technique: UpscaleTechnique)
    /// Whether brightness above 100% can show on this display now, with this technique. Asked before and after
    /// `setUpscale` (the Metal overlay is what asks the screen for its extended range).
    func upscaleReadiness(_ id: CGDirectDisplayID, technique: UpscaleTechnique) -> UpscaleReadiness

    func volume(_ id: CGDirectDisplayID) -> Double?
    func setVolume(_ id: CGDirectDisplayID, _ value: Double)
    func setMuted(_ id: CGDirectDisplayID, _ muted: Bool)

    /// Switches mode. Returns false if the system refused.
    @discardableResult func setMode(_ id: CGDirectDisplayID, _ mode: DisplayMode) -> Bool
    @discardableResult func setMain(_ id: CGDirectDisplayID) -> Bool
    /// Moves a display in the arrangement (top-left corner, in points). Returns false if refused.
    @discardableResult func setOrigin(_ id: CGDirectDisplayID, _ origin: CGPoint) -> Bool
    /// Switches a display off without unplugging (Apple silicon). Returns false if refused.
    @discardableResult func disconnect(_ id: CGDirectDisplayID) -> Bool
    /// Switches a display back on, by its uuid.
    @discardableResult func reconnect(uuid: String) -> Bool

    /// A virtual display (for testing, or a headless setup). Returns its id.
    func createVirtualDisplay(name: String, width: Int, height: Int, refreshRate: Double, hiDPI: Bool) -> CGDirectDisplayID?
    func destroyVirtualDisplay(_ id: CGDirectDisplayID)

    /// Puts every screen back to normal (gamma, overlays, disconnected displays): on quit.
    func restoreAll()
}

/// In-memory displays for tests and snapshots.
public final class FakeDisplaySystem: DisplaySystem {
    public var list: [DisplayInfo]
    public var off: [DisplayInfo] = []
    public var hardware: [CGDirectDisplayID: Double] = [:]
    public var dims: [CGDirectDisplayID: Double] = [:]
    public var upscales: [CGDirectDisplayID: Double] = [:]
    public var volumes: [CGDirectDisplayID: Double] = [:]
    public var onChange: (() -> Void)?
    public private(set) var log: [String] = []
    private var nextVirtual: CGDirectDisplayID = 9000
    /// Test knobs. `refuse`: these operations return false ("mode", "origin", "brightness", "disconnect",
    /// "reconnect"). `stall`: these return true but only take effect at `settle()` (a display that is slow to
    /// answer, for timeouts). `upscaleReady`: what `upscaleReadiness` answers per display (default ready).
    public var refuse: Set<String> = []
    public var stall: Set<String> = []
    public var upscaleReady: [CGDirectDisplayID: UpscaleReadiness] = [:]
    private var stalled: [() -> Void] = []

    public init(_ list: [DisplayInfo] = FakeDisplaySystem.sample) {
        self.list = list
        for d in list where d.control == .native || d.control == .ddc { hardware[d.id] = 0.6 }
        for d in list where d.hasVolume { volumes[d.id] = 0.5 }
    }

    public static let sampleModes: [DisplayMode] = [
        DisplayMode(id: 1, width: 1512, height: 982, pixelWidth: 3024, pixelHeight: 1964, refreshRate: 120, hiDPI: true, isDefault: true),
        DisplayMode(id: 2, width: 1728, height: 1117, pixelWidth: 3456, pixelHeight: 2234, refreshRate: 120, hiDPI: true),
        DisplayMode(id: 3, width: 1512, height: 982, pixelWidth: 3024, pixelHeight: 1964, refreshRate: 60, hiDPI: true),
        DisplayMode(id: 4, width: 3024, height: 1964, pixelWidth: 3024, pixelHeight: 1964, refreshRate: 120, hiDPI: false, isNative: true),
    ]

    public static let dellModes: [DisplayMode] = [
        DisplayMode(id: 10, width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 60, hiDPI: true, isDefault: true),
        DisplayMode(id: 11, width: 3840, height: 2160, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 60, hiDPI: false, isNative: true),
    ]

    public static let sample: [DisplayInfo] = [
        DisplayInfo(id: 1, uuid: "BUILTIN", name: "Built-in Retina Display", isBuiltIn: true, isMain: true, control: .native,
                    maxUpscale: 2, modes: sampleModes, currentMode: sampleModes[0], bounds: CGRect(x: 0, y: 0, width: 1512, height: 982)),
        DisplayInfo(id: 2, uuid: "DELL", name: "DELL U2723QE", control: .ddc, hasVolume: true,
                    modes: dellModes, currentMode: dellModes[0], canDisconnect: true, bounds: CGRect(x: 1512, y: 0, width: 2560, height: 1440)),
        DisplayInfo(id: 3, uuid: "TV", name: "Living Room TV", control: .software, canDisconnect: true,
                    bounds: CGRect(x: -1920, y: 0, width: 1920, height: 1080)),
    ]

    public func displays() -> [DisplayInfo] { list }
    public func disconnectedDisplays() -> [DisplayInfo] { off }
    public func brightness(_ id: CGDirectDisplayID) -> Double? { hardware[id] }
    public func setBrightness(_ id: CGDirectDisplayID, _ value: Double) -> Bool {
        guard hardware[id] != nil, !refuse.contains("brightness") else { return false }
        hardware[id] = max(0, min(1, value)); log.append("brightness \(id) \(String(format: "%.2f", value))"); return true
    }
    public func setDim(_ id: CGDirectDisplayID, _ factor: Double) { dims[id] = factor; log.append("dim \(id) \(String(format: "%.2f", factor))") }
    public func setUpscale(_ id: CGDirectDisplayID, _ factor: Double, technique: UpscaleTechnique) {
        upscales[id] = factor; log.append("upscale \(id) \(String(format: "%.2f", factor)) \(technique.rawValue)")
    }
    public func upscaleReadiness(_ id: CGDirectDisplayID, technique: UpscaleTechnique) -> UpscaleReadiness { upscaleReady[id] ?? .ready }
    public func volume(_ id: CGDirectDisplayID) -> Double? { volumes[id] }
    public func setVolume(_ id: CGDirectDisplayID, _ value: Double) { if volumes[id] != nil { volumes[id] = value } }
    public func setMuted(_ id: CGDirectDisplayID, _ muted: Bool) { log.append("mute \(id) \(muted)") }
    public func setMode(_ id: CGDirectDisplayID, _ mode: DisplayMode) -> Bool {
        guard !refuse.contains("mode"), let i = list.firstIndex(where: { $0.id == id }), list[i].modes.contains(mode) else { return false }
        log.append("mode \(id) \(mode.id)")
        return later("mode") { [self] in
            guard let i = list.firstIndex(where: { $0.id == id }) else { return }
            list[i].currentMode = mode
            list[i].bounds.size = CGSize(width: mode.width, height: mode.height)
        }
    }
    public func setOrigin(_ id: CGDirectDisplayID, _ origin: CGPoint) -> Bool {
        guard !refuse.contains("origin"), list.contains(where: { $0.id == id }) else { return false }
        log.append("origin \(id) \(Int(origin.x)),\(Int(origin.y))")
        return later("origin") { [self] in
            if let i = list.firstIndex(where: { $0.id == id }) { list[i].bounds.origin = origin }
        }
    }
    /// Applies a change now, or at `settle()` when that kind is stalled; then announces it.
    private func later(_ kind: String, _ change: @escaping () -> Void) -> Bool {
        let run = { [weak self] in change(); self?.onChange?() }
        if stall.contains(kind) { stalled.append(run) } else { run() }
        return true
    }
    /// Test helper: the stalled changes take effect.
    public func settle() { let s = stalled; stalled = []; for r in s { r() } }
    public func setMain(_ id: CGDirectDisplayID) -> Bool {
        guard list.contains(where: { $0.id == id }) else { return false }
        for i in list.indices { list[i].isMain = list[i].id == id }
        log.append("main \(id)"); onChange?(); return true
    }
    public func disconnect(_ id: CGDirectDisplayID) -> Bool {
        guard !refuse.contains("disconnect"), let i = list.firstIndex(where: { $0.id == id }), list[i].canDisconnect, !list[i].isMain,
              list.count > 1 else { return false }
        log.append("disconnect \(id)")
        return later("disconnect") { [self] in
            if let i = list.firstIndex(where: { $0.id == id }) { off.append(list.remove(at: i)) }
        }
    }
    public func reconnect(uuid: String) -> Bool {
        guard !refuse.contains("reconnect"), off.contains(where: { $0.uuid == uuid }) else { return false }
        log.append("reconnect \(uuid)")
        return later("reconnect") { [self] in
            if let i = off.firstIndex(where: { $0.uuid == uuid }) { list.append(off.remove(at: i)) }
        }
    }
    public func createVirtualDisplay(name: String, width: Int, height: Int, refreshRate: Double, hiDPI: Bool) -> CGDirectDisplayID? {
        nextVirtual += 1
        let m = DisplayMode(id: 1, width: hiDPI ? width / 2 : width, height: hiDPI ? height / 2 : height, pixelWidth: width,
                            pixelHeight: height, refreshRate: refreshRate, hiDPI: hiDPI, isDefault: true)
        list.append(DisplayInfo(id: nextVirtual, uuid: "VIRTUAL-\(nextVirtual)", name: name, isVirtual: true, isOurVirtual: true,
                                control: .software, modes: [m], currentMode: m, canDisconnect: false))
        onChange?(); return nextVirtual
    }
    public func destroyVirtualDisplay(_ id: CGDirectDisplayID) { list.removeAll { $0.id == id && $0.isOurVirtual }; onChange?() }
    public func restoreAll() { dims = [:]; upscales = [:]; log.append("restore") }
    /// Test helper: plug and unplug.
    public func plug(_ d: DisplayInfo) { list.append(d); onChange?() }
    public func unplug(_ id: CGDirectDisplayID) { list.removeAll { $0.id == id }; onChange?() }
}
