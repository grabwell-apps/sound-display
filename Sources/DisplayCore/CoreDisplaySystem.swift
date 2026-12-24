// Adapted from Crisp (https://github.com/didriksg/crisp, MIT licence, © 2026 Didrik Galteland; portions from FreeDisplay, MIT). See ThirdPartyNotices.
//
// The real display backend. Our own small class around low-level pieces adapted from Crisp:
//   brightness   native (DisplayServices) for the built-in and Apple displays; DDC/CI (IOAVService, Apple
//                silicon) for other monitors, probed in the background; otherwise software only.
//   dim/upscale  one combined gamma table per display (GammaController); upscale can instead use an EDR
//                Metal overlay (EDROverlays).
//   volume/mute  DDC VCP 0x62 / 0x8D.
//   modes, main display, disconnect/reconnect   DisplayConfigurator; virtual displays   VirtualDisplays.
// Expected to be called from the main thread, like the rest of the app; DDC traffic never runs there.

import AppKit
import CoreGraphics
import CPrivate

public final class CoreDisplaySystem: DisplaySystem {
    public var onChange: (() -> Void)?

    // DDC: per-display queues, channels, and a last-value-wins writer per (display, VCP code).
    private struct DDCKey: Hashable { let id: CGDirectDisplayID; let code: UInt8 }
    private let pool = DDCQueuePool()
    private let channels = DDCChannels()
    private let ddcWriter = CoalescingWriter<DDCKey>()
    // Native brightness writes are IPC; they go through their own queue, coalesced the same way.
    private let nativeWriter = CoalescingWriter<CGDirectDisplayID>(spacing: 0)
    private let nativeQueue = DispatchQueue(label: "gsd.native-brightness", qos: .userInitiated)
    private static let nativeSteps = 10_000.0

    private let gamma = GammaController()
    /// Displays asked for brightness above 100%, and how (main thread only).
    private var requestedUpscale: [CGDirectDisplayID: UpscaleTechnique] = [:]
    private let virtuals = VirtualDisplays()
    /// Created on the main thread when first needed.
    private var overlays: EDROverlays?

    /// What a background DDC probe found for a display (guarded by `lock`).
    private struct VCPValue { var current: UInt16; var max: UInt16 }
    private struct Probe {
        var running = true
        var attempts = 0
        var brightness: VCPValue?
        var volume: VCPValue?
        var readAt = Date.distantPast
        var refreshing = false
    }
    private let lock = NSLock()
    private var probes: [CGDirectDisplayID: Probe] = [:]
    /// Volume to put back on unmute (raw DDC value).
    private var preMuteVolume: [CGDirectDisplayID: UInt16] = [:]

    /// Displays we switched off, by uuid; kept (with the last known id) across launches so they can be
    /// listed and switched back on after a crash or restart.
    private var disconnected: [String: DisplayInfo] = [:]
    private static let disconnectedKey = "DisplayCore.disconnectedDisplays"

    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var pendingReconfigure: DispatchWorkItem?
    private var pendingNotify: DispatchWorkItem?
    private var callbackBox: Unmanaged<CallbackBox>?

    public init() {
        loadDisconnected()
        let box = Unmanaged.passRetained(CallbackBox(self))
        callbackBox = box
        CGDisplayRegisterReconfigurationCallback(reconfigurationCallback, box.toOpaque())

        let nc = NotificationCenter.default
        observers.append((nc, nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                             queue: .main) { [weak self] _ in self?.scheduleReconfigure() }))
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            observers.append((ws, ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.scheduleReconfigure()
            }))
        }
    }

    deinit {
        if let box = callbackBox {
            CGDisplayRemoveReconfigurationCallback(reconfigurationCallback, box.toOpaque())
            box.release()
        }
        for (center, token) in observers { center.removeObserver(token) }
    }

    // MARK: - Listing

    public func displays() -> [DisplayInfo] {
        let active = DisplayReaders.activeDisplays()
        let infos = Dictionary(uniqueKeysWithValues: active.map { ($0, DisplayReaders.info($0)) })
        let virtualIDs = Set(active.filter { virtuals.isOurs($0) || DisplayReaders.isVirtual($0, info: infos[$0] ?? nil) })
        let physicalCount = active.count - virtualIDs.count
        forgetReconnected(active)

        return active.map { id in
            let info = infos[id] ?? nil
            let isVirtual = virtualIDs.contains(id)
            let modes = DisplayReaders.modes(id)
            let probe = lock.withLock { probes[id] }
            let control = control(id, isVirtual: isVirtual, probe: probe)
            if control != .native, !isVirtual { startProbe(id) }
            return DisplayInfo(
                id: id, uuid: DisplayReaders.uuid(id) ?? "id-\(id)", name: DisplayReaders.name(id, info: info),
                isBuiltIn: CGDisplayIsBuiltin(id) != 0, isMain: CGDisplayIsMain(id) != 0,
                isVirtual: isVirtual, isOurVirtual: virtuals.isOurs(id), control: control,
                hasVolume: probe?.volume != nil, maxUpscale: DisplayReaders.maxUpscale(id),
                modes: modes.all, currentMode: modes.current,
                canDisconnect: canDisconnect(id, isVirtual: isVirtual, isOurVirtual: virtuals.isOurs(id),
                                             activeCount: active.count, physicalCount: physicalCount),
                bounds: CGDisplayBounds(id))
        }
    }

    public func disconnectedDisplays() -> [DisplayInfo] {
        let online = Set(DDCChannels.onlineDisplays())
        forgetReconnected(DisplayReaders.activeDisplays())
        var out = Array(disconnected.values)
        // Also anything switched off by another app or a previous run (not the closed-lid built-in, which
        // is off for a reason of its own).
        for id in DisplayReaders.allDisplaysIncludingDisabled() where !online.contains(id) {
            let uuid = DisplayReaders.uuid(id)
            if let i = out.firstIndex(where: { $0.uuid == uuid || (uuid == nil && $0.id == id) }) {
                out[i].id = id
                continue
            }
            guard CGDisplayIsBuiltin(id) == 0 else { continue }
            out.append(DisplayInfo(id: id, uuid: uuid ?? "id-\(id)", name: DisplayReaders.name(id, info: DisplayReaders.info(id)),
                                   control: .none))
        }
        return out.sorted { $0.name < $1.name }
    }

    private func control(_ id: CGDirectDisplayID, isVirtual: Bool, probe: Probe?) -> BrightnessControl {
        if DisplayReaders.hasNativeBrightness(id) { return .native }
        if !isVirtual, probe?.brightness != nil { return .ddc }
        return .software
    }

    /// Apple silicon, macOS 15+, never the main display, never the last real screen, never our own virtual
    /// display (destroy it instead).
    private func canDisconnect(_ id: CGDirectDisplayID, isVirtual: Bool, isOurVirtual: Bool,
                               activeCount: Int, physicalCount: Int) -> Bool {
        #if arch(arm64)
        guard #available(macOS 15, *) else { return false }
        guard CGDisplayIsMain(id) == 0, activeCount > 1, !isOurVirtual else { return false }
        // A virtual display alone can't be looked at: keep at least one real screen lit.
        return isVirtual || physicalCount > 1
        #else
        return false
        #endif
    }

    // MARK: - DDC probing

    /// Reads VCP 0x10 (and 0x62 when that works) on the display's DDC queue. Until it answers, the display
    /// is reported as software-only; a success announces a change so the app picks up DDC control.
    private func startProbe(_ id: CGDirectDisplayID) {
        guard DDCChannels.isSupported, CGDisplayIsBuiltin(id) == 0 else { return }
        let go: Bool = lock.withLock {
            guard probes[id] == nil else { return false }
            probes[id] = Probe()
            return true
        }
        guard go else { return }
        runProbe(id)
    }

    private func runProbe(_ id: CGDirectDisplayID) {
        pool.queue(for: id).async { [weak self] in
            guard let self else { return }
            var b = self.channels.read(id, code: VCP.brightness)
            if b == nil { Thread.sleep(forTimeInterval: 0.05); b = self.channels.read(id, code: VCP.brightness) }
            // Only ask for volume when DDC works at all (a deaf channel takes seconds per read).
            let v = b == nil ? nil : self.channels.read(id, code: VCP.volume)
            let attempts: Int = self.lock.withLock {
                var p = self.probes[id] ?? Probe()
                p.running = false
                p.attempts += 1
                p.brightness = b.map { VCPValue(current: $0.current, max: $0.max) }
                p.volume = v.map { VCPValue(current: $0.current, max: DDCScale.volumeMax($0.max)) }
                p.readAt = Date()
                self.probes[id] = p
                return p.attempts
            }
            if b != nil {
                self.notifyChange()
            } else if attempts < 2 {
                // A monitor that just came up often needs a few seconds before DDC answers.
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    guard let self, DisplayReaders.activeDisplays().contains(id) else { return }
                    let again: Bool = self.lock.withLock {
                        guard var p = self.probes[id], !p.running, p.brightness == nil else { return false }
                        p.running = true
                        self.probes[id] = p
                        return true
                    }
                    if again { self.runProbe(id) }
                }
            }
        }
    }

    /// Re-reads a cached DDC value in the background when it is older than a few seconds (the monitor's
    /// own buttons can change it). Skipped while a write for it is waiting.
    private func refreshIfStale(_ id: CGDirectDisplayID, code: UInt8) {
        let go: Bool = lock.withLock {
            guard var p = probes[id], !p.running, !p.refreshing, Date().timeIntervalSince(p.readAt) > 5 else { return false }
            p.refreshing = true
            probes[id] = p
            return true
        }
        guard go else { return }
        pool.queue(for: id).async { [weak self] in
            guard let self else { return }
            let r = self.ddcWriter.pendingValue(DDCKey(id: id, code: code)) == nil ? self.channels.read(id, code: code) : nil
            self.lock.withLock {
                guard var p = self.probes[id] else { return }
                p.refreshing = false
                p.readAt = Date()
                if let r, self.ddcWriter.pendingValue(DDCKey(id: id, code: code)) == nil {
                    if code == VCP.brightness { p.brightness = VCPValue(current: r.current, max: r.max) }
                    if code == VCP.volume { p.volume = VCPValue(current: r.current, max: DDCScale.volumeMax(r.max)) }
                }
                self.probes[id] = p
            }
        }
    }

    private func ddcWrite(_ id: CGDirectDisplayID, code: UInt8, value: UInt16) {
        ddcWriter.submit(DDCKey(id: id, code: code), value, on: pool.queue(for: id)) { [weak self] value in
            guard let self else { return false }
            for attempt in 0..<3 {
                if self.channels.write(id, code: code, value: value) { return true }
                if attempt < 2 { Thread.sleep(forTimeInterval: 0.05) }
            }
            return false
        }
    }

    // MARK: - Brightness

    public func brightness(_ id: CGDirectDisplayID) -> Double? {
        if DisplayReaders.hasNativeBrightness(id) {
            if let pending = nativeWriter.pendingValue(id) { return Double(pending) / Self.nativeSteps }
            let v = gsd_get_brightness(id)
            return v >= 0 ? Double(min(1, v)) : nil
        }
        guard let b = lock.withLock({ probes[id]?.brightness }) else { return nil }
        refreshIfStale(id, code: VCP.brightness)
        return DDCScale.unit(current: b.current, max: b.max)
    }

    @discardableResult
    public func setBrightness(_ id: CGDirectDisplayID, _ value: Double) -> Bool {
        let v = value.isFinite ? max(0, min(1, value)) : 0
        if DisplayReaders.hasNativeBrightness(id) {
            nativeWriter.submit(id, UInt16((v * Self.nativeSteps).rounded()), on: nativeQueue) { raw in
                gsd_set_brightness(id, Float(Double(raw) / Self.nativeSteps))
            }
            return true
        }
        let raw: UInt16? = lock.withLock {
            guard var p = probes[id], let b = p.brightness else { return nil }
            let raw = DDCScale.raw(v, max: b.max)
            p.brightness?.current = raw     // what brightness() returns from now on
            probes[id] = p
            return raw
        }
        guard let raw else { return false }
        ddcWrite(id, code: VCP.brightness, value: raw)
        return true
    }

    // MARK: - Software dimming and upscaling

    public func setDim(_ id: CGDirectDisplayID, _ factor: Double) {
        let f = factor.isFinite ? max(0, min(1, factor)) : 1
        gamma.update(id) { $0.dim = f }
    }

    public func setUpscale(_ id: CGDirectDisplayID, _ factor: Double, technique: UpscaleTechnique) {
        let f = factor.isFinite ? max(1, min(16, factor)) : 1
        requestedUpscale[id] = f > 1.001 ? technique : nil
        switch technique {
        case .gamma:
            onMain { $0.remove(id) }
            gamma.update(id) { $0.upscale = f }
        case .metal:
            if gamma.state(id).upscale != 1 { gamma.update(id) { $0.upscale = 1 } }
            onMain { $0.setFactor(f, for: id) }
        }
    }

    /// Q-20 / Q-21. Unavailable: the screen isn't listed (yet), or Metal is missing, or the Metal overlay that was
    /// asked for couldn't be made. Waiting for EDR: the screen reports no extended range right now (after wake or
    /// reconnect, or an external monitor with HDR off), or the overlay is up but macOS hasn't switched the screen
    /// into its extended range yet (its current headroom is still 1).
    public func upscaleReadiness(_ id: CGDirectDisplayID, technique: UpscaleTechnique) -> UpscaleReadiness {
        guard Thread.isMainThread, let screen = DisplayReaders.screen(id) else { return .unavailable }
        if technique == .metal, !EDROverlays.metalAvailable { return .unavailable }
        guard screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.05 else { return .waitingForEDR }
        if technique == .metal, requestedUpscale[id] == .metal {
            guard MainActor.assumeIsolated({ overlays?.activeIDs.contains(id) ?? false }) else { return .unavailable }
            if screen.maximumExtendedDynamicRangeColorComponentValue <= 1.01 { return .waitingForEDR }
        }
        return .ready
    }

    /// Runs `work` with the overlay manager on the main thread (now, if already there).
    private func onMain(_ work: @escaping @MainActor (EDROverlays) -> Void) {
        let run = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let o = self.overlays ?? EDROverlays()
                self.overlays = o
                work(o)
            }
        }
        if Thread.isMainThread { run() } else { DispatchQueue.main.async(execute: run) }
    }

    // MARK: - Volume (DDC)

    public func volume(_ id: CGDirectDisplayID) -> Double? {
        guard let v = lock.withLock({ probes[id]?.volume }) else { return nil }
        refreshIfStale(id, code: VCP.volume)
        return DDCScale.unit(current: v.current, max: v.max)
    }

    public func setVolume(_ id: CGDirectDisplayID, _ value: Double) {
        let v = value.isFinite ? max(0, min(1, value)) : 0
        let raw: UInt16? = lock.withLock {
            guard var p = probes[id], let vol = p.volume else { return nil }
            let raw = DDCScale.raw(v, max: vol.max)
            p.volume?.current = raw
            probes[id] = p
            return raw
        }
        if let raw { ddcWrite(id, code: VCP.volume, value: raw) }
    }

    /// Sends the standard mute command (VCP 0x8D) and, because many monitors ignore it, also takes the
    /// volume to 0 and back to the level it had.
    public func setMuted(_ id: CGDirectDisplayID, _ muted: Bool) {
        let restore: UInt16? = lock.withLock {
            guard var p = probes[id], let vol = p.volume else { return nil }
            if muted {
                if vol.current > 0 { preMuteVolume[id] = vol.current }
                p.volume?.current = 0
            } else {
                p.volume?.current = preMuteVolume[id] ?? vol.current
            }
            probes[id] = p
            return p.volume?.current
        }
        guard let restore else { return }
        ddcWrite(id, code: VCP.mute, value: muted ? VCP.muteOn : VCP.muteOff)
        ddcWrite(id, code: VCP.volume, value: restore)
    }

    // MARK: - Modes and arrangement

    @discardableResult
    public func setMode(_ id: CGDirectDisplayID, _ mode: DisplayMode) -> Bool {
        guard DisplayReaders.activeDisplays().contains(id) else { return false }
        let isVirtual = virtuals.isOurs(id) || DisplayReaders.isVirtual(id, info: DisplayReaders.info(id))
        return DisplayConfigurator.setMode(id, modeID: mode.id, permanent: !isVirtual)
    }

    @discardableResult
    public func setMain(_ id: CGDirectDisplayID) -> Bool {
        let active = DisplayReaders.activeDisplays()
        guard active.contains(id) else { return false }
        if CGDisplayIsMain(id) != 0 { return true }
        return DisplayConfigurator.setMain(id, among: active)
    }

    /// The main display stays at (0, 0); moving it would move every other display instead.
    @discardableResult
    public func setOrigin(_ id: CGDirectDisplayID, _ origin: CGPoint) -> Bool {
        guard DisplayReaders.activeDisplays().contains(id), CGDisplayIsMain(id) == 0,
              origin.x.isFinite, origin.y.isFinite else { return false }
        return DisplayConfigurator.setOrigin(id, x: Int32(origin.x.rounded()), y: Int32(origin.y.rounded()))
    }

    // MARK: - Disconnect / reconnect

    @discardableResult
    public func disconnect(_ id: CGDirectDisplayID) -> Bool {
        let active = DisplayReaders.activeDisplays()
        guard active.contains(id) else { return false }
        let virtual = active.filter { virtuals.isOurs($0) || DisplayReaders.isVirtual($0, info: DisplayReaders.info($0)) }
        let isVirtual = virtual.contains(id)
        guard canDisconnect(id, isVirtual: isVirtual, isOurVirtual: virtuals.isOurs(id),
                            activeCount: active.count, physicalCount: active.count - virtual.count) else { return false }
        // Snapshot first: once off, the display is gone from the normal lists.
        guard var snapshot = displays().first(where: { $0.id == id }) else { return false }
        snapshot.isMain = false
        snapshot.canDisconnect = false
        snapshot.currentMode = nil

        guard switchEnabled(id, false) else { return false }
        disconnected[snapshot.uuid] = snapshot
        saveDisconnected()
        lock.withLock { probes[id] = nil }
        onMain { $0.remove(id) }
        return true
    }

    @discardableResult
    public func reconnect(uuid: String) -> Bool {
        let online = Set(DDCChannels.onlineDisplays())
        let off = DisplayReaders.allDisplaysIncludingDisabled().filter { !online.contains($0) }
        var target = off.first { DisplayReaders.uuid($0) == uuid }
        if target == nil, let known = disconnected[uuid]?.id, off.contains(known) { target = known }
        if target == nil, uuid.hasPrefix("id-"), let n = UInt32(uuid.dropFirst(3)), off.contains(n) { target = n }
        guard let target else { return false }
        guard switchEnabled(target, true) else { return false }
        disconnected[uuid] = nil
        saveDisconnected()
        return true
    }

    /// Runs the switch-off/on only while every DDC queue is idle and parked: WindowServer's enable can wait
    /// behind an I2C transaction and freeze the whole Mac. Refuses if DDC doesn't go idle within ~7 s.
    private func switchEnabled(_ id: CGDirectDisplayID, _ enabled: Bool) -> Bool {
        let hold = pool.hold(wait: 7)
        defer { hold.release() }
        guard hold.idle else { return false }
        let ok = DisplayConfigurator.setEnabled(id, enabled)
        if ok { channels.invalidate() }
        return ok
    }

    /// Drops records of displays that are back on (reconnected by the user elsewhere or by unplugging).
    private func forgetReconnected(_ active: [CGDirectDisplayID]) {
        guard !disconnected.isEmpty else { return }
        let back = Set(active.compactMap(DisplayReaders.uuid))
        let before = disconnected.count
        disconnected = disconnected.filter { !back.contains($0.key) }
        if disconnected.count != before { saveDisconnected() }
    }

    private func saveDisconnected() {
        let rows = disconnected.values.map { ["uuid": $0.uuid, "name": $0.name, "id": Int($0.id), "builtIn": $0.isBuiltIn] as [String: Any] }
        UserDefaults.standard.set(rows, forKey: Self.disconnectedKey)
    }

    private func loadDisconnected() {
        let rows = UserDefaults.standard.array(forKey: Self.disconnectedKey) as? [[String: Any]] ?? []
        for row in rows {
            guard let uuid = row["uuid"] as? String, let name = row["name"] as? String, let id = row["id"] as? Int else { continue }
            disconnected[uuid] = DisplayInfo(id: CGDirectDisplayID(truncatingIfNeeded: id), uuid: uuid, name: name,
                                             isBuiltIn: row["builtIn"] as? Bool ?? false, control: .none)
        }
    }

    // MARK: - Virtual displays

    public func createVirtualDisplay(name: String, width: Int, height: Int, refreshRate: Double, hiDPI: Bool) -> CGDirectDisplayID? {
        if Thread.isMainThread {
            return virtuals.create(name: name, width: width, height: height, refreshRate: refreshRate, hiDPI: hiDPI)
        }
        return DispatchQueue.main.sync {
            virtuals.create(name: name, width: width, height: height, refreshRate: refreshRate, hiDPI: hiDPI)
        }
    }

    public func destroyVirtualDisplay(_ id: CGDirectDisplayID) {
        let drop = { [self] in
            onMain { $0.remove(id) }
            virtuals.destroy(id)
        }
        if Thread.isMainThread { drop() } else { DispatchQueue.main.async(execute: drop) }
    }

    // MARK: - Restore

    public func restoreAll() {
        CGDisplayRestoreColorSyncSettings()
        gamma.forgetAll()
        onMain { $0.removeAll() }
        for uuid in Array(disconnected.keys) { _ = reconnect(uuid: uuid) }
    }

    // MARK: - Change notifications

    /// Display reconfiguration (plug, unplug, mode, arrangement, wake): debounced, then pairing is redone,
    /// gamma re-applied (macOS resets tables), overlays re-fitted, and `onChange` called on main.
    fileprivate func scheduleReconfigure() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingReconfigure?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.reconfigure() }
            self.pendingReconfigure = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }
    }

    private func reconfigure() {
        channels.invalidate()
        let active = DisplayReaders.activeDisplays()
        let live = Set(active)
        lock.withLock {
            for id in probes.keys where !live.contains(id) { probes[id] = nil; preMuteVolume[id] = nil }
        }
        gamma.reapply(active: active)
        if let overlays { MainActor.assumeIsolated { overlays.refit() } }
        pendingNotify?.cancel()
        onChange?()
    }

    /// A change only we know of (a DDC probe answered): tell the app, debounced, on main.
    private func notifyChange() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingNotify?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.onChange?() }
            self.pendingNotify = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }
    }
}

/// Lets the C callback reach the system without keeping it alive.
private final class CallbackBox {
    weak var system: CoreDisplaySystem?
    init(_ system: CoreDisplaySystem) { self.system = system }
}

private func reconfigurationCallback(_ display: CGDirectDisplayID, _ flags: CGDisplayChangeSummaryFlags,
                                     _ userInfo: UnsafeMutableRawPointer?) {
    guard let userInfo, !flags.contains(.beginConfigurationFlag) else { return }
    Unmanaged<CallbackBox>.fromOpaque(userInfo).takeUnretainedValue().system?.scheduleReconfigure()
}
