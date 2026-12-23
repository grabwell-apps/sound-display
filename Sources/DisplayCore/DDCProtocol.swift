// Adapted from Crisp (https://github.com/didriksg/crisp, MIT licence, © 2026 Didrik Galteland; portions from FreeDisplay, MIT). See ThirdPartyNotices.
//
// DDC/CI messages, reply checking, value scaling and channel-to-display pairing. Pure logic: nothing
// here talks to hardware, so all of it is unit-tested.

import Foundation
import CoreGraphics

/// VCP feature codes (MCCS standard) that we use.
enum VCP {
    static let brightness: UInt8 = 0x10
    static let volume: UInt8 = 0x62
    static let mute: UInt8 = 0x8D
    /// Values for `mute`: 1 = muted, 2 = sound on.
    static let muteOn: UInt16 = 1
    static let muteOff: UInt16 = 2
}

enum DDCPacket {
    /// "Set VCP feature" as written to I2C address 0x37, sub-address 0x51:
    /// [0x84, 0x03, code, value high, value low, checksum]; the checksum is XOR from 0x6E ^ 0x51.
    static func setVCP(_ code: UInt8, value: UInt16) -> [UInt8] {
        let payload: [UInt8] = [0x84, 0x03, code, UInt8(value >> 8), UInt8(value & 0xFF)]
        return payload + [checksum(seed: 0x6E ^ 0x51, payload)]
    }

    /// "Get VCP feature" request: [0x82, 0x01, code, checksum].
    static func getVCP(_ code: UInt8) -> [UInt8] {
        let payload: [UInt8] = [0x82, 0x01, code]
        return payload + [checksum(seed: 0x6E ^ 0x51, payload)]
    }

    static func checksum(seed: UInt8, _ bytes: [UInt8]) -> UInt8 {
        bytes.reduce(seed, ^)
    }

    /// Length of the reply buffer to read.
    static let replyLength = 11

    /// Checks a reply and returns (current, max), or nil when it isn't a real answer to `code`.
    /// Reply: [0x6E, length, 0x02, result, code echo, type, max hi, max lo, cur hi, cur lo, checksum].
    /// A monitor can acknowledge the read yet return stale EDID bytes or an empty frame, so the header, the
    /// echo and the checksum (0x50 seed over bytes 0…9) must all match, and a max of 0 is rejected too.
    static func parseReply(_ reply: [UInt8], for code: UInt8) -> (current: UInt16, max: UInt16)? {
        guard reply.count >= replyLength,
              reply[0] == 0x6E, reply[2] == 0x02, reply[3] == 0x00, reply[4] == code else { return nil }
        guard checksum(seed: 0x50, Array(reply[0...9])) == reply[10] else { return nil }
        let max = UInt16(reply[6]) << 8 | UInt16(reply[7])
        let current = UInt16(reply[8]) << 8 | UInt16(reply[9])
        guard max > 0 else { return nil }
        return (current, max)
    }
}

enum DDCScale {
    /// A monitor's raw value as 0…1 of its reported maximum.
    static func unit(current: UInt16, max: UInt16) -> Double {
        guard max > 0 else { return 0 }
        return Swift.min(1, Swift.max(0, Double(current) / Double(max)))
    }

    /// 0…1 to the monitor's raw range (rounded; out-of-range input is clamped).
    static func raw(_ unit: Double, max: UInt16) -> UInt16 {
        let clamped = unit.isFinite ? Swift.min(1, Swift.max(0, unit)) : 0
        return UInt16((clamped * Double(max)).rounded())
    }

    /// The speaker volume maximum to scale by: only the low byte of the reply, since some firmware fills
    /// the high byte wrongly; a low byte of 0 would turn every level into mute, so 100 is used instead.
    static func volumeMax(_ reported: UInt16) -> UInt16 {
        let low = reported & 0xFF
        return low == 0 ? 100 : low
    }
}

/// Pairs DDC channels (found in IORegistry order) with external displays (in online-list order).
/// Neither list may be re-sorted before matching.
enum DDCChannelMatcher {
    struct Identity: Equatable {
        var vendor: UInt32
        var product: UInt32
        var serial: UInt32
        /// IORegistry path / CoreDisplay location, when macOS gives one.
        var location: String?

        init(vendor: UInt32, product: UInt32, serial: UInt32, location: String? = nil) {
            self.vendor = vendor; self.product = product; self.serial = serial; self.location = location
        }
    }

    /// Channel index for each display. A `nil` service identity means its framebuffer showed none.
    /// Order of preference: same location, then same vendor+product+serial, then same vendor+product;
    /// whatever is left is paired in order.
    static func match(services: [Identity?], displays: [(id: CGDirectDisplayID, identity: Identity)]) -> [CGDirectDisplayID: Int] {
        var result: [CGDirectDisplayID: Int] = [:]
        var used = Set<CGDirectDisplayID>()
        var unmatched: [Int] = []
        for i in services.indices {
            guard let s = services[i] else { unmatched.append(i); continue }
            let free = displays.filter { !used.contains($0.id) }
            let byLocation = free.first { d in
                guard let l = s.location, !l.isEmpty else { return false }
                return d.identity.location == l
            }
            let bySerial = byLocation ?? free.first {
                s.serial != 0 && $0.identity.serial == s.serial
                    && $0.identity.vendor == s.vendor && $0.identity.product == s.product
            }
            let byModel = bySerial ?? free.first { $0.identity.vendor == s.vendor && $0.identity.product == s.product }
            if let d = byModel { result[d.id] = i; used.insert(d.id) } else { unmatched.append(i) }
        }
        let leftovers = displays.map(\.id).filter { !used.contains($0) }.sorted()
        for (n, i) in unmatched.enumerated() where n < leftovers.count { result[leftovers[n]] = i }
        return result
    }
}
