// Adapted from Crisp (https://github.com/didriksg/crisp, MIT licence, © 2026 Didrik Galteland; portions from FreeDisplay, MIT). See ThirdPartyNotices.
//
// Writes each display's combined gamma state (dim × gamma upscale, see GammaMath) to its transfer table.
// The display's own table is read once before the first change and used as the base, so a calibrated
// profile keeps its curve; going back to neutral writes that base back.

import Foundation
import CoreGraphics

final class GammaController {
    private let lock = NSLock()
    private var states: [CGDirectDisplayID: GammaState] = [:]
    private var bases: [CGDirectDisplayID: (r: [Float], g: [Float], b: [Float])] = [:]

    func state(_ id: CGDirectDisplayID) -> GammaState { lock.withLock { states[id] ?? GammaState() } }

    func update(_ id: CGDirectDisplayID, _ change: (inout GammaState) -> Void) {
        var s = state(id)
        change(&s)
        lock.withLock { states[id] = s.isNeutral ? nil : s }
        apply(id, s)
    }

    /// Writes the state again (macOS resets tables after mode changes, reconnects and wake).
    func reapply(active: [CGDirectDisplayID]) {
        let live = Set(active)
        let snapshot: [(CGDirectDisplayID, GammaState)] = lock.withLock {
            // Ids get reused: a stale entry would leak onto whichever display inherits the id.
            for id in states.keys where !live.contains(id) { states[id] = nil; bases[id] = nil }
            return states.map { ($0.key, $0.value) }
        }
        for (id, s) in snapshot { apply(id, s) }
    }

    /// Forgets everything without writing (the caller restores ColorSync for all displays at once).
    func forgetAll() { lock.withLock { states.removeAll(); bases.removeAll() } }

    private func apply(_ id: CGDirectDisplayID, _ s: GammaState) {
        let base = baseTable(id, capture: !s.isNeutral)
        if s.isNeutral {
            // Back to the display's own table, then forget it.
            if let base {
                var r = base.r, g = base.g, b = base.b
                CGSetDisplayTransferByTable(id, UInt32(r.count), &r, &g, &b)
                lock.withLock { _ = bases.removeValue(forKey: id) }
            }
            return
        }
        let ramp = GammaMath.identity()
        var r = GammaMath.table(base: base?.r ?? ramp, state: s)
        var g = GammaMath.table(base: base?.g ?? ramp, state: s)
        var b = GammaMath.table(base: base?.b ?? ramp, state: s)
        CGSetDisplayTransferByTable(id, UInt32(r.count), &r, &g, &b)
    }

    private func baseTable(_ id: CGDirectDisplayID, capture: Bool) -> (r: [Float], g: [Float], b: [Float])? {
        if let b = lock.withLock({ bases[id] }) { return b }
        guard capture else { return nil }
        let capacity = UInt32(CGDisplayGammaTableCapacity(id))
        let size = Int(max(2, min(capacity, 1024)))
        var r = [CGGammaValue](repeating: 0, count: size), g = r, b = r
        var count: UInt32 = 0
        var base: (r: [Float], g: [Float], b: [Float])
        if CGGetDisplayTransferByTable(id, UInt32(size), &r, &g, &b, &count) == .success, count > 1 {
            base = (Array(r.prefix(Int(count))), Array(g.prefix(Int(count))), Array(b.prefix(Int(count))))
        } else {
            let ramp = GammaMath.identity()
            base = (ramp, ramp, ramp)
        }
        lock.withLock { bases[id] = base }
        return base
    }
}
