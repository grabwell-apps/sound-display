import XCTest
@testable import DisplayCore

// Pure logic only: nothing here touches a real display (no brightness, gamma, mode, disconnect or
// virtual display calls, and no reads either).

final class DDCPacketTests: XCTestCase {
    func testSetVCPChecksum() {
        XCTAssertEqual(DDCPacket.setVCP(0x10, value: 50), [0x84, 0x03, 0x10, 0x00, 0x32, 0x9A])
        XCTAssertEqual(DDCPacket.setVCP(0x62, value: 0x0102).prefix(5), [0x84, 0x03, 0x62, 0x01, 0x02])
    }

    func testGetVCPRequest() {
        XCTAssertEqual(DDCPacket.getVCP(0x10), [0x82, 0x01, 0x10, 0xAC])
    }

    private let good: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x32, 0xF2]

    func testParsesValidReply() {
        let r = DDCPacket.parseReply(good, for: 0x10)
        XCTAssertEqual(r?.current, 50)
        XCTAssertEqual(r?.max, 100)
    }

    func testRejectsBadReplies() {
        var badChecksum = good; badChecksum[10] ^= 1
        XCTAssertNil(DDCPacket.parseReply(badChecksum, for: 0x10))
        XCTAssertNil(DDCPacket.parseReply(good, for: 0x62), "echo of another code")
        XCTAssertNil(DDCPacket.parseReply(Array(good.prefix(9)), for: 0x10), "short")
        var error = good; error[3] = 0x01; error[10] ^= 0x01
        XCTAssertNil(DDCPacket.parseReply(error, for: 0x10), "result code says unsupported")
        var zeroMax = good; zeroMax[7] = 0; zeroMax[10] ^= 0x64
        XCTAssertNil(DDCPacket.parseReply(zeroMax, for: 0x10), "max 0")
        XCTAssertNil(DDCPacket.parseReply([UInt8](repeating: 0, count: 11), for: 0x10), "null frame")
    }

    func testScaling() {
        XCTAssertEqual(DDCScale.unit(current: 50, max: 100), 0.5)
        XCTAssertEqual(DDCScale.unit(current: 120, max: 100), 1)
        XCTAssertEqual(DDCScale.unit(current: 5, max: 0), 0)
        XCTAssertEqual(DDCScale.raw(0.5, max: 100), 50)
        XCTAssertEqual(DDCScale.raw(0.333, max: 255), 85)
        XCTAssertEqual(DDCScale.raw(1.5, max: 100), 100)
        XCTAssertEqual(DDCScale.raw(-1, max: 100), 0)
        XCTAssertEqual(DDCScale.raw(.nan, max: 100), 0)
        XCTAssertEqual(DDCScale.volumeMax(0x0164), 0x64, "high byte ignored")
        XCTAssertEqual(DDCScale.volumeMax(0x0100), 100, "low byte 0 falls back to 100")
    }
}

final class DDCChannelMatcherTests: XCTestCase {
    typealias ID = DDCChannelMatcher.Identity

    func testMatchesByLocationThenSerialThenModel() {
        let displays: [(id: CGDirectDisplayID, identity: ID)] = [
            (5, ID(vendor: 1, product: 2, serial: 0, location: "loc-B")),
            (7, ID(vendor: 1, product: 2, serial: 99)),
            (9, ID(vendor: 3, product: 4, serial: 0)),
        ]
        let services: [ID?] = [ID(vendor: 3, product: 4, serial: 0), ID(vendor: 1, product: 2, serial: 99),
                               ID(vendor: 1, product: 2, serial: 0, location: "loc-B")]
        XCTAssertEqual(DDCChannelMatcher.match(services: services, displays: displays), [9: 0, 7: 1, 5: 2])
    }

    func testUnknownChannelsFallBackToOrder() {
        let displays: [(id: CGDirectDisplayID, identity: ID)] = [(8, ID(vendor: 1, product: 1, serial: 0)),
                                                                 (4, ID(vendor: 2, product: 2, serial: 0))]
        XCTAssertEqual(DDCChannelMatcher.match(services: [nil, nil], displays: displays), [4: 0, 8: 1])
        XCTAssertEqual(DDCChannelMatcher.match(services: [nil], displays: displays), [4: 0])
    }
}

final class ModeListTests: XCTestCase {
    func testCGSDescriptionLayout() {
        XCTAssertEqual(DisplayReaders.cgsDescriptionSize, 212)
    }

    private func raw(_ id: Int32, _ w: Int, _ h: Int, _ pw: Int, _ ph: Int, _ hz: Double = 60,
                     usable: Bool = true, def: Bool = false) -> RawMode {
        RawMode(id: id, width: w, height: h, pixelWidth: pw, pixelHeight: ph, refreshRate: hz, usable: usable, isDefault: def)
    }

    func testDeduplicatesAndMarksNativeAndDefault() {
        let modes = ModeList.build(publicModes: [
            raw(1, 3840, 2160, 3840, 2160),
            raw(2, 1920, 1080, 3840, 2160),
            raw(3, 1920, 1080, 3840, 2160, def: true),    // same look as 2, default: wins
            raw(2, 1920, 1080, 3840, 2160),               // same id twice
            raw(4, 640, 480, 640, 480, usable: false),    // not usable
            raw(5, 2560, 1440, 2560, 1440, 0),            // 0 Hz = display default
        ], cgsRecords: [])
        XCTAssertEqual(modes.map(\.id), [1, 5, 3])
        XCTAssertTrue(modes[0].isNative)
        XCTAssertFalse(modes[0].hiDPI)
        XCTAssertFalse(modes[2].isNative, "a HiDPI mode is not native when a 1:1 one exists")
        XCTAssertTrue(modes[2].isDefault && modes[2].hiDPI)
        XCTAssertEqual(modes[1].refreshRate, 60)
    }

    func testAddsHiddenHiDPIModesOfThePanelAspectOnly() {
        let cgs = [
            CGSModeRecord(id: 1, width: 3840, height: 2160, freq: 60, density: 1, flags: 0),          // already public
            CGSModeRecord(id: 20, width: 2560, height: 1440, freq: 60, density: 2, flags: 0),         // hidden HiDPI
            CGSModeRecord(id: 21, width: 1600, height: 1200, freq: 60, density: 2, flags: 0),         // 4:3, dropped
            CGSModeRecord(id: 22, width: 3008, height: 1692, freq: 60, density: 2, flags: 0x4000_0000), // unusable
            CGSModeRecord(id: 23, width: 1280, height: 720, freq: 60, density: 1, flags: 0),          // not HiDPI
        ]
        let modes = ModeList.build(publicModes: [raw(1, 3840, 2160, 3840, 2160)], cgsRecords: cgs)
        XCTAssertEqual(modes.map(\.id), [1, 20])
        XCTAssertEqual(modes[1].pixelWidth, 5120)
        XCTAssertTrue(modes[1].hiDPI)
    }

    func testVariableRefreshPairs() {
        let pair = [CGSModeRecord(id: 30, width: 2560, height: 1440, freq: 144, density: 1, flags: 0x4),
                    CGSModeRecord(id: 31, width: 2560, height: 1440, freq: 144, density: 1, flags: 0)]
        XCTAssertEqual(ModeList.variableModeIDs(pair), [31], "the twin without the default flag")
        XCTAssertEqual(ModeList.variableModeIDs(pair) { $0 == 30 }, [30], "WindowServer's answer wins")
        let scaled = [CGSModeRecord(id: 41, width: 1920, height: 1080, freq: 60, density: 2, flags: 0),
                      CGSModeRecord(id: 40, width: 1920, height: 1080, freq: 60, density: 2, flags: 0)]
        XCTAssertEqual(ModeList.variableModeIDs(scaled), [40], "lower number when flags match")
        XCTAssertTrue(ModeList.variableModeIDs([pair[0]]).isEmpty, "a lone mode is fixed")

        let modes = ModeList.build(publicModes: [raw(30, 2560, 1440, 2560, 1440, 144, def: true),
                                                 raw(31, 2560, 1440, 2560, 1440, 144)], cgsRecords: pair)
        XCTAssertEqual(modes.map(\.id), [31, 30], "variable twin is kept and listed first")
        XCTAssertTrue(modes[0].isVRR)
        XCTAssertEqual(modes[0].rateLabel, "144 Hz (variable)")
    }

    func testSortsLargestFirst() {
        let modes = ModeList.build(publicModes: [raw(1, 1280, 720, 1280, 720), raw(2, 1920, 1080, 1920, 1080, 50),
                                                 raw(3, 1920, 1080, 1920, 1080, 60)], cgsRecords: [])
        XCTAssertEqual(modes.map(\.id), [3, 2, 1])
    }

    func testCurrentModeLookup() {
        let modes = ModeList.build(publicModes: [raw(1, 1920, 1080, 1920, 1080), raw(2, 1280, 720, 1280, 720)], cgsRecords: [])
        XCTAssertEqual(ModeList.current(raw(2, 1280, 720, 1280, 720), in: modes).id, 2)
        XCTAssertEqual(ModeList.current(raw(99, 1920, 1080, 1920, 1080), in: modes).id, 1, "same look, other number")
        XCTAssertEqual(ModeList.current(raw(77, 800, 600, 800, 600), in: modes).id, 77, "not listed: made from the raw mode")
    }

    func testAllScaledPanelMarksFullSizeAsNative() {
        let modes = ModeList.build(publicModes: [raw(1, 1512, 982, 3024, 1964), raw(2, 1728, 1117, 3456, 2234)], cgsRecords: [])
        XCTAssertEqual(modes.filter(\.isNative).map(\.id), [2])
    }
}

final class GammaMathTests: XCTestCase {
    func testNeutralStateIsTheBaseTable() {
        let base = GammaMath.identity()
        XCTAssertEqual(GammaMath.table(base: base, state: GammaState()), base)
        XCTAssertTrue(GammaState().isNeutral)
    }

    func testDimScalesAndZeroIsBlack() {
        let base = GammaMath.identity()
        let half = GammaMath.table(base: base, state: GammaState(dim: 0.5))
        XCTAssertEqual(half.last!, 0.5, accuracy: 1e-6)
        XCTAssertEqual(half[128], base[128] * 0.5, accuracy: 1e-6)
        XCTAssertTrue(GammaMath.table(base: base, state: GammaState(dim: 0)).allSatisfy { $0 == 0 })
    }

    func testUpscaleLiftsPastOneByLightFactor() {
        let s = GammaState(upscale: 2)
        let k = pow(2.0, 1 / 2.2)
        XCTAssertEqual(s.ceiling, k, accuracy: 1e-9)
        let t = GammaMath.table(base: GammaMath.identity(), state: s)
        XCTAssertEqual(Double(t.last!), k, accuracy: 1e-5)
        XCTAssertEqual(GammaMath.tableScale(forLight: 0.5), 1, "upscale never darkens")
    }

    func testDimAndUpscaleCombine() {
        let s = GammaState(dim: 0.5, upscale: 2)
        XCTAssertFalse(s.isNeutral)
        XCTAssertEqual(s.gain, 0.5 * pow(2.0, 1 / 2.2), accuracy: 1e-9)
        let t = GammaMath.table(base: GammaMath.identity(), state: s)
        XCTAssertEqual(Double(t.last!), s.gain, accuracy: 1e-5)
    }

    func testCalibratedBaseIsKeptAndClamped() {
        let base: [Float] = [0, 0.2, 0.9, 1.0]
        XCTAssertEqual(GammaMath.table(base: base, state: GammaState(dim: 0.5)), [0, 0.1, 0.45, 0.5])
        let lifted = GammaMath.table(base: [0, 1.2], state: GammaState())
        XCTAssertEqual(lifted, [0, 1], "clamped to 1 without upscale")
    }
}

final class DDCQueueTests: XCTestCase {
    func testCoalescingWritesOnlyFirstAndLast() {
        let writer = CoalescingWriter<Int>(spacing: 0)
        let queue = DispatchQueue(label: "test.coalesce")
        let firstStarted = DispatchSemaphore(value: 0), letFirstFinish = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var written: [UInt16] = []
        let done = expectation(description: "last value written")
        let write: (UInt16) -> Bool = { v in
            lock.withLock { written.append(v) }
            if v == 1 { firstStarted.signal(); letFirstFinish.wait() }
            if v == 9 { done.fulfill() }
            return true
        }
        writer.submit(0, 1, on: queue, write: write)
        firstStarted.wait()
        for v: UInt16 in 2...9 { writer.submit(0, v, on: queue, write: write) }
        XCTAssertEqual(writer.pendingValue(0), 9)
        letFirstFinish.signal()
        wait(for: [done], timeout: 5)
        queue.sync {}
        XCTAssertEqual(lock.withLock { written }, [1, 9])
    }

    func testHoldWaitsForIdleAndParksNewWork() {
        let pool = DDCQueuePool()
        let q = pool.queue(for: 1)
        let lock = NSLock()
        var log: [String] = []
        q.async { Thread.sleep(forTimeInterval: 0.1); lock.withLock { log.append("before") } }
        let hold = pool.hold(wait: 2)
        XCTAssertTrue(hold.idle)
        XCTAssertEqual(lock.withLock { log }, ["before"])
        q.async { lock.withLock { log.append("after") } }
        pool.queue(for: 2).async { lock.withLock { log.append("new display") } }
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertEqual(lock.withLock { log }, ["before"], "nothing runs during the hold")
        hold.release()
        q.sync {}
        pool.queue(for: 2).sync {}
        XCTAssertEqual(Set(lock.withLock { log }), ["before", "after", "new display"])
    }
}
