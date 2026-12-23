import XCTest
@testable import SoundCore
import CAudioRender

final class EffectsTests: XCTestCase {
    func testPeakFilterGainAtCentre() {
        let b = Biquad.make(EQBand(.peak, 1000, gainDb: 6, q: 1), sampleRate: 48_000)
        XCTAssertEqual(b.response(at: 1000, sampleRate: 48_000), 6, accuracy: 0.01)
        XCTAssertEqual(b.response(at: 20, sampleRate: 48_000), 0, accuracy: 0.1)
    }

    func testShelvesAndPasses() {
        let ls = Biquad.make(EQBand(.lowShelf, 100, gainDb: -4, q: 0.71), sampleRate: 48_000)
        XCTAssertEqual(ls.response(at: 20, sampleRate: 48_000), -4, accuracy: 0.2)
        let hp = Biquad.make(EQBand(.highPass, 200, q: 0.707), sampleRate: 48_000)
        XCTAssertLessThan(hp.response(at: 20, sampleRate: 48_000), -30)
    }

    func testCorrectionProfileParsing() throws {
        let text = """
        Preamp: -6.4 dB
        Filter 1: ON LSC Fc 105 Hz Gain 5.5 dB Q 0.70
        Filter 2: ON PK Fc 2300 Hz Gain -3.2 dB Q 1.41
        Filter 3: OFF PK Fc 4000 Hz Gain 2 dB Q 1
        Filter 4: ON HSC Fc 10000 Hz Gain -2.0 dB
        """
        let r = try CorrectionProfileParser.parse(text)
        XCTAssertEqual(r.preampDb, -6.4)
        XCTAssertEqual(r.bands.map(\.type), [.lowShelf, .peak, .highShelf])
        XCTAssertEqual(r.bands[2].q, 0.71)
        XCTAssertThrowsError(try CorrectionProfileParser.parse("hello"))
    }

    func testRenderMixesRoutesGainDelayAndPairs() {
        let e = gsd_engine_create(48_000)!
        defer { gsd_engine_destroy(e) }
        let frames: UInt32 = 64
        // One stereo interleaved input buffer: L = 0.5, R = 0.25.
        var input = [Float](repeating: 0, count: Int(frames) * 2)
        for i in 0..<Int(frames) { input[2 * i] = 0.5; input[2 * i + 1] = 0.25 }
        var out0 = [Float](repeating: 9, count: Int(frames) * 2)
        var out1 = [Float](repeating: 9, count: Int(frames) * 2)
        input.withUnsafeMutableBytes { inRaw in
        out0.withUnsafeMutableBytes { o0 in
        out1.withUnsafeMutableBytes { o1 in
            let inList = AudioBufferList.allocate(maximumBuffers: 1)
            inList[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(inRaw.count), mData: inRaw.baseAddress)
            let outList = AudioBufferList.allocate(maximumBuffers: 2)
            outList[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(o0.count), mData: o0.baseAddress)
            outList[1] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(o1.count), mData: o1.baseAddress)
            e.pointee.sourceCount = 1
            e.pointee.outputCount = 2
            e.pointee.sources.0 = gsd_source()
            e.pointee.sources.0.active = 1
            e.pointee.sources.0.left = gsd_place(buffer: 0, offset: 0, stride: 2)
            e.pointee.sources.0.right = gsd_place(buffer: 0, offset: 1, stride: 2)
            e.pointee.sources.0.gain = 1; e.pointee.sources.0.current = 1
            e.pointee.sources.0.routes = 0b11
            for k in 0..<2 {
                var o = gsd_output()
                o.active = 1; o.gain = 1; o.current = 1
                o.left = gsd_place(buffer: Int32(k), offset: 0, stride: 2)
                o.right = gsd_place(buffer: Int32(k), offset: 1, stride: 2)
                if k == 0 { e.pointee.outputs.0 = o } else { o.role = 2; e.pointee.outputs.1 = o }
            }
            gsd_output_alloc_delay(e, 0, 0.1)
            e.pointee.outputs.0.delayFrames = 10
            gsd_engine_render(e, UnsafePointer(inList.unsafeMutablePointer), outList.unsafeMutablePointer, frames)
            free(inList.unsafeMutablePointer); free(outList.unsafeMutablePointer)
        }}}
        // Output 0: delayed by 10 frames, then the signal.
        XCTAssertEqual(out0[0], 0); XCTAssertEqual(out0[2 * 9], 0)
        XCTAssertEqual(out0[2 * 10], 0.5, accuracy: 1e-6); XCTAssertEqual(out0[2 * 10 + 1], 0.25, accuracy: 1e-6)
        // Output 1: right speaker of a pair plays the right channel on both sides.
        XCTAssertEqual(out1[0], 0.25, accuracy: 1e-6); XCTAssertEqual(out1[1], 0.25, accuracy: 1e-6)
    }
}
