// Adapted from Crisp (https://github.com/didriksg/crisp, MIT licence, © 2026 Didrik Galteland; portions from FreeDisplay, MIT). See ThirdPartyNotices.
//
// DDC/CI over the cable on Apple silicon: finds each external display's I2C channel (IOAVService) in the
// IORegistry and reads/writes VCP values through it. Everything here blocks, so it runs only on the
// per-display DDC queues (DDCQueuePool), never on the main thread. Intel Macs get no DDC (software only).

import Foundation
import CoreGraphics
import IOKit
import CPrivate

final class DDCChannels: @unchecked Sendable {
    private let lock = NSLock()
    /// Serialises registry walks so only one publishes a channel map at a time.
    private let walkLock = NSLock()
    private var channels: [CGDirectDisplayID: CFTypeRef] = [:]
    /// A recent "no channel" answer, so a display without one isn't re-walked on every operation.
    private var noChannelSince: [CGDirectDisplayID: Date] = [:]
    private let noChannelRetry: TimeInterval = 20
    /// Bumped by `invalidate`, so a walk that started before a topology change can't publish stale pairs.
    private var generation: UInt64 = 0

    // Reads that keep failing are quarantined (fail fast, no I2C traffic) for a while; writes are not.
    private var readFailStreak: [CGDirectDisplayID: Int] = [:]
    private var readQuarantineUntil: [CGDirectDisplayID: Date] = [:]
    private let quarantineAfter = 6
    private let quarantineFor: TimeInterval = 600
    /// A failed attempt this slow is a channel that doesn't answer at all (the call gives up after ~6 s).
    private let deafAttempt: TimeInterval = 3

    static var isSupported: Bool {
        #if arch(arm64)
        return gsd_ddc_available()
        #else
        return false
        #endif
    }

    /// Forgets every pairing (call on any display reconfiguration: ids and channels can move).
    func invalidate() {
        lock.withLock {
            generation &+= 1
            channels.removeAll()
            noChannelSince.removeAll()
            readFailStreak.removeAll()
            readQuarantineUntil.removeAll()
        }
    }

    // MARK: - Read / write (blocking; DDC queues only)

    /// Set VCP. Sent twice, 10 ms before each copy: some monitors act only on the second.
    func write(_ id: CGDirectDisplayID, code: UInt8, value: UInt16) -> Bool {
        guard let service = channel(for: id) else { return false }
        var buf = DDCPacket.setVCP(code, value: value)
        return send(service, &buf) == kIOReturnSuccess
    }

    /// Get VCP: (current, max) from a checked reply, or nil.
    func read(_ id: CGDirectDisplayID, code: UInt8) -> (current: UInt16, max: UInt16)? {
        if lock.withLock({ readQuarantineUntil[id].map { Date() < $0 } ?? false }) { return nil }
        guard let service = channel(for: id) else { return nil }
        let start = Date()
        var result: (current: UInt16, max: UInt16)?
        var request = DDCPacket.getVCP(code)
        if send(service, &request) == kIOReturnSuccess {
            Thread.sleep(forTimeInterval: 0.05)
            var reply = [UInt8](repeating: 0, count: DDCPacket.replyLength)
            if gsd_av_read_i2c(service, 0x37, 0x51, &reply, UInt32(reply.count)) == kIOReturnSuccess {
                result = DDCPacket.parseReply(reply, for: code)
            }
        }
        let slow = Date().timeIntervalSince(start) >= deafAttempt
        lock.withLock {
            if result == nil {
                let streak = max(readFailStreak[id, default: 0] + 1, slow ? quarantineAfter : 0)
                readFailStreak[id] = streak
                if streak >= quarantineAfter { readQuarantineUntil[id] = Date().addingTimeInterval(quarantineFor) }
            } else {
                readFailStreak[id] = 0
            }
        }
        return result
    }

    private func send(_ service: CFTypeRef, _ buf: inout [UInt8]) -> IOReturn {
        var ret = kIOReturnSuccess
        for _ in 0..<2 {
            Thread.sleep(forTimeInterval: 0.01)
            ret = gsd_av_write_i2c(service, 0x37, 0x51, &buf, UInt32(buf.count))
            // A deaf channel can take seconds per call, so a failed first copy ends it.
            guard ret == kIOReturnSuccess else { break }
        }
        return ret
    }

    // MARK: - Finding the channel

    private func channel(for id: CGDirectDisplayID) -> CFTypeRef? {
        guard Self.isSupported, CGDisplayIsBuiltin(id) == 0 else { return nil }
        lock.lock()
        if let c = channels[id] { lock.unlock(); return c }
        if let since = noChannelSince[id], Date().timeIntervalSince(since) < noChannelRetry { lock.unlock(); return nil }
        lock.unlock()

        walkLock.lock()
        defer { walkLock.unlock() }
        lock.lock()
        if let c = channels[id] { lock.unlock(); return c }
        let startGeneration = generation
        lock.unlock()

        let map = walkRegistry()

        lock.lock()
        defer { lock.unlock() }
        guard startGeneration == generation else { return nil }
        for (display, service) in map { channels[display] = service }
        let found = channels[id]
        noChannelSince[id] = found == nil ? Date() : nil
        return found
    }

    /// Walks the whole IOService plane depth-first. Each framebuffer node that shows a display identity
    /// sets the "current identity"; each external DCPAVServiceProxy after it is a DDC channel with that
    /// identity. Channels are only listed here, never probed (probing can block for seconds).
    private func walkRegistry() -> [CGDirectDisplayID: CFTypeRef] {
        let externals = Self.onlineDisplays().filter { CGDisplayIsBuiltin($0) == 0 }
        guard !externals.isEmpty else { return [:] }

        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryCreateIterator(root, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively),
                                            &iterator) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iterator) }

        var services: [CFTypeRef] = []
        var identities: [DDCChannelMatcher.Identity?] = []
        var current: DDCChannelMatcher.Identity?

        var entry = IOIteratorNext(iterator)
        while entry != IO_OBJECT_NULL {
            if let attrs = IORegistryEntryCreateCFProperty(entry, "DisplayAttributes" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
               let product = attrs["ProductAttributes"] as? [String: Any],
               let identity = Self.identity(product, location: Self.registryPath(entry)) {
                current = identity
            }
            if Self.className(entry) == "DCPAVServiceProxy" {
                let location = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? String
                // Some drivers leave out "Location"; try those too. Skip ones marked other than External.
                if location == nil || location == "External", let service = gsd_av_service_create(entry) {
                    services.append(service)
                    identities.append(current)
                }
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iterator)
        }
        guard !services.isEmpty else { return [:] }

        let displays = externals.map { id in
            (id: id, identity: DDCChannelMatcher.Identity(vendor: CGDisplayVendorNumber(id), product: CGDisplayModelNumber(id),
                                                         serial: CGDisplaySerialNumber(id), location: DisplayReaders.location(id)))
        }
        var map: [CGDirectDisplayID: CFTypeRef] = [:]
        for (display, index) in DDCChannelMatcher.match(services: identities, displays: displays) { map[display] = services[index] }
        return map
    }

    /// Vendor/product/serial from a ProductAttributes dictionary; some monitors report them as negative ints.
    static func identity(_ attrs: [String: Any], location: String?) -> DDCChannelMatcher.Identity? {
        func u32(_ v: Any?) -> UInt32? {
            if let v = v as? UInt32 { return v }
            if let v = v as? Int { return UInt32(bitPattern: Int32(truncatingIfNeeded: v)) }
            if let v = v as? NSNumber { return v.uint32Value }
            return nil
        }
        guard let vendor = u32(attrs["LegacyManufacturerID"]), let product = u32(attrs["ProductID"]) else { return nil }
        return .init(vendor: vendor, product: product, serial: u32(attrs["SerialNumber"]) ?? 0, location: location)
    }

    private static func registryPath(_ entry: io_registry_entry_t) -> String? {
        var path = [CChar](repeating: 0, count: 1024)
        guard IORegistryEntryGetPath(entry, kIOServicePlane, &path) == KERN_SUCCESS else { return nil }
        return String(cString: path)
    }

    private static func className(_ entry: io_registry_entry_t) -> String? {
        var name = [CChar](repeating: 0, count: 128)
        guard IOObjectGetClass(entry, &name) == KERN_SUCCESS else { return nil }
        return String(cString: name)
    }

    static func onlineDisplays() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }
}
