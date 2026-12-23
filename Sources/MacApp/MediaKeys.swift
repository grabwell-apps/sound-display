import AppKit
import ApplicationServices
import AppModel
import SoundCore

/// Takes over the keyboard's volume and brightness keys so they change the whole speaker group (and every chosen
/// display), with our HUD. Needs Accessibility; without it the keys keep working the normal macOS way.
/// If a key can't be handled safely (e.g. no speaker has a usable volume), macOS gets it unchanged.
@MainActor
final class MediaKeys {
    let state: AppState
    let hud: HUDController
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var retry: Timer?
    /// Brightness keys are handed to the display controller (M4) when it is set.
    /// Returns false when there's nothing to adjust (the key then works the normal macOS way, down and up alike).
    var brightness: ((_ up: Bool, _ fine: Bool, _ down: Bool) -> Bool)?

    init(state: AppState, hud: HUDController) { self.state = state; self.hud = hud }

    static var trusted: Bool { AXIsProcessTrusted() }

    static func requestAccess() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func start() {
        guard tap == nil else { return }
        guard Self.trusted else {
            // Try again quietly every few seconds, so granting access in System Settings takes effect without a restart.
            if retry == nil {
                retry = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { if Self.trusted { self?.retry?.invalidate(); self?.retry = nil; self?.start() } }
                }
            }
            return
        }
        let mask = CGEventMask(1 << 14) // NX_SYSDEFINED
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: { _, type, event, ref in
            guard let ref else { return Unmanaged.passUnretained(event) }
            let keys = Unmanaged<MediaKeys>.fromOpaque(ref).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = keys.tap { CGEvent.tapEnable(tap: t, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            return MainActor.assumeIsolated { keys.handle(event) } ? nil : Unmanaged.passUnretained(event)
        }, userInfo: me) else { return }
        tap = t
        source = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
    }

    /// True when the key was used here (macOS then doesn't see it).
    private func handle(_ event: CGEvent) -> Bool {
        guard let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else { return false }
        let code = (ns.data1 & 0xFFFF0000) >> 16
        let down = ((ns.data1 & 0xFF00) >> 8) == 0xA
        let fine = ns.modifierFlags.contains([.shift, .option])
        let s = state.sound
        switch code {
        case 0, 1: // volume up, down
            guard !s.activeGroup.compactMap(s.volume).isEmpty else { return false }
            if down {
                if s.masterMuted { s.setMasterMuted(false) }
                s.nudgeMaster(up: code == 0, fine: fine)
                hud.showVolume()
            }
            return true
        case 7: // mute
            guard !s.activeGroup.isEmpty else { return false }
            if down { s.setMasterMuted(!s.masterMuted); hud.showVolume() }
            return true
        case 2, 3: // brightness up, down
            guard let b = brightness else { return false }
            return b(code == 2, fine, down)
        default:
            return false
        }
    }
}
