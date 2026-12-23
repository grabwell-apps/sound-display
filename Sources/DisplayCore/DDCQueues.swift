// Adapted from Crisp (https://github.com/didriksg/crisp, MIT licence, © 2026 Didrik Galteland; portions from FreeDisplay, MIT). See ThirdPartyNotices.
//
// Per-display serial queues for DDC traffic (one slow monitor never stalls another), a "hold" that parks
// them all around a display switch-off/on, and a writer that coalesces rapid writes (last value wins).

import Foundation
import CoreGraphics

/// One serial queue per display, kept for the life of the process: a reused display id must land on the
/// same queue, or a new operation could overlap one still running.
final class DDCQueuePool: @unchecked Sendable {
    private final class Hold: @unchecked Sendable {
        let gate = DispatchSemaphore(value: 0)
        var parked = 0
    }

    private let lock = NSLock()
    private var queues: [CGDirectDisplayID: DispatchQueue] = [:]
    private var holds: [Hold] = []
    /// A lost release can never wedge DDC for longer than this.
    static let holdSafetyCap: TimeInterval = 20

    func queue(for id: CGDirectDisplayID) -> DispatchQueue {
        lock.lock()
        if let q = queues[id] { lock.unlock(); return q }
        let q = DispatchQueue(label: "gsd.ddc.\(id)", qos: .userInitiated)
        queues[id] = q
        // A display whose first operation arrives during a hold is held too.
        let active = holds
        for h in active { h.parked += 1 }
        lock.unlock()
        for h in active { q.async { _ = h.gate.wait(timeout: .now() + Self.holdSafetyCap) } }
        return q
    }

    /// Parks every queue (present and future) and waits up to `wait` seconds for the work already queued
    /// to finish. Returns whether DDC went idle in time, and the closure that lets the queues go again.
    /// WindowServer's display enable can wait behind an I2C transaction and freeze the whole Mac with it,
    /// so a display switch-off/on must run only while DDC is idle.
    func hold(wait: TimeInterval) -> (idle: Bool, release: () -> Void) {
        let hold = Hold()
        lock.lock()
        holds.append(hold)
        let existing = Array(queues.values)
        hold.parked = existing.count
        lock.unlock()

        let idle = DispatchGroup()
        for q in existing {
            idle.enter()
            q.async {
                idle.leave()
                _ = hold.gate.wait(timeout: .now() + Self.holdSafetyCap)
            }
        }
        let wentIdle = idle.wait(timeout: .now() + wait) == .success
        let release: () -> Void = { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let parked = hold.parked
            hold.parked = 0
            self.holds.removeAll { $0 === hold }
            self.lock.unlock()
            for _ in 0..<parked { hold.gate.signal() }
        }
        return (wentIdle, release)
    }
}

/// Coalesces writes per key: while one write runs, newer values replace each other and only the latest
/// is written next. Writes are spaced by `spacing` (MCCS asks for about 50 ms between commands).
final class CoalescingWriter<Key: Hashable>: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [Key: UInt16] = [:]
    private var running = Set<Key>()
    let spacing: TimeInterval

    init(spacing: TimeInterval = 0.05) { self.spacing = spacing }

    /// The value waiting to be written for `key`, if any.
    func pendingValue(_ key: Key) -> UInt16? { lock.withLock { pending[key] } }
    var isBusy: Bool { lock.withLock { !running.isEmpty || !pending.isEmpty } }

    /// Queues `value`; `write` runs on `queue` with the latest value. `done` gets each write's result.
    func submit(_ key: Key, _ value: UInt16, on queue: DispatchQueue,
                write: @escaping (UInt16) -> Bool, done: ((UInt16, Bool) -> Void)? = nil) {
        lock.lock()
        pending[key] = value
        guard !running.contains(key) else { lock.unlock(); return }
        running.insert(key)
        lock.unlock()
        queue.async { self.drain(key, on: queue, write: write, done: done) }
    }

    private func drain(_ key: Key, on queue: DispatchQueue, write: @escaping (UInt16) -> Bool, done: ((UInt16, Bool) -> Void)?) {
        lock.lock()
        guard let value = pending.removeValue(forKey: key) else {
            running.remove(key)
            lock.unlock()
            return
        }
        lock.unlock()
        let ok = write(value)
        done?(value, ok)
        if spacing > 0 { Thread.sleep(forTimeInterval: spacing) }
        // Re-queued rather than looped, so other work for this display (e.g. volume) gets a turn.
        queue.async { self.drain(key, on: queue, write: write, done: done) }
    }
}
