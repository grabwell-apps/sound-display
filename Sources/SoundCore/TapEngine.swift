import CoreAudio
import AudioToolbox
import Foundation
import CAudioRender

/// The real processing engine: captures apps' sound with process taps (macOS 14.4+), mixes it in `gsd_render.c`,
/// and plays it through a private group device made of the chosen speakers. Apps' own sound is silenced only while
/// the engine reads it, so if the app quits or crashes the Mac's normal sound comes straight back.
public final class TapEngine: SoundEngine, AudioUnitHost {
    public private(set) var isRunning = false
    public private(set) var problem: String?

    private var engine: UnsafeMutablePointer<gsd_engine>?
    private var taps: [AudioObjectID] = []
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var structure: EnginePlan.Structure?
    private var sourceIndex: [String: Int] = [:]
    private var outputIndex: [String: Int] = [:]
    private var units: [String: AudioUnit] = [:]
    /// Each plug-in's state right after it was created, before the saved state was applied (its defaults, D-11).
    private var defaultStates: [String: Data] = [:]
    private let queue = DispatchQueue(label: "sound-engine", qos: .userInteractive)
    private let aggregateUID = ourDevicePrefix + "engine"

    public init() {}

    deinit { teardown() }

    public func apply(_ plan: EnginePlan?) {
        guard let plan, !plan.outputs.isEmpty else { teardown(); problem = nil; return }
        if plan.structure != structure || !isRunning {
            teardown()
            do { try build(plan) } catch {
                problem = (error as? EngineError)?.description ?? "\(error)"
                teardown()
                return
            }
            problem = nil
        }
        update(plan)
    }

    public func level(source key: String) -> (Float, Float) {
        guard let e = engine, let i = sourceIndex[key] else { return (0, 0) }
        let s = sourcePtr(e, i).pointee
        return (s.peakL, s.peakR)
    }

    public func level(output uid: String) -> (Float, Float) {
        guard let e = engine, let i = outputIndex[uid] else { return (0, 0) }
        let o = outputPtr(e, i).pointee
        return (o.peakL, o.peakR)
    }

    // MARK: Building

    enum EngineError: Error, CustomStringConvertible {
        case noOwnProcess, tapFailed(OSStatus), aggregateFailed(OSStatus), ioFailed(OSStatus), missingDevice(String)
        var description: String {
            switch self {
            case .noOwnProcess: return "The sound engine couldn't start (this app isn't known to the sound system yet)."
            case .tapFailed(let s): return "macOS refused to share apps' sound (\(s)). Check System Settings › Privacy & Security › Screen & System Audio Recording."
            case .aggregateFailed(let s): return "Couldn't combine the speakers (\(s))."
            case .ioFailed(let s): return "Couldn't start playing (\(s))."
            case .missingDevice(let n): return "\(n) isn't connected."
            }
        }
    }

    private func sourcePtr(_ e: UnsafeMutablePointer<gsd_engine>, _ i: Int) -> UnsafeMutablePointer<gsd_source> {
        UnsafeMutableRawPointer(e).advanced(by: MemoryLayout<gsd_engine>.offset(of: \gsd_engine.sources)!)
            .assumingMemoryBound(to: gsd_source.self).advanced(by: i)
    }

    private func outputPtr(_ e: UnsafeMutablePointer<gsd_engine>, _ i: Int) -> UnsafeMutablePointer<gsd_output> {
        UnsafeMutableRawPointer(e).advanced(by: MemoryLayout<gsd_engine>.offset(of: \gsd_engine.outputs)!)
            .assumingMemoryBound(to: gsd_output.self).advanced(by: i)
    }

    private func build(_ plan: EnginePlan) throws {
        let me = CA.process(forPID: getpid())
        guard me != kAudioObjectUnknown else { throw EngineError.noOwnProcess }
        for o in plan.outputs where CA.device(forUID: o.uid) == kAudioObjectUnknown { throw EngineError.missingDevice(o.uid) }

        // One tap per source. "everything" taps the whole Mac except this app and the apps with their own source.
        let ownPIDs = Set(plan.sources.filter { $0.key != "everything" }.flatMap(\.pids)).union(engineExcludedPIDs)
        var tapUIDs: [String] = []
        for s in plan.sources.prefix(Int(GSD_MAX_SOURCES)) {
            let desc: CATapDescription
            if s.key == "everything" {
                let excluded = [me] + ownPIDs.map { CA.process(forPID: $0) }.filter { $0 != kAudioObjectUnknown }
                desc = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
            } else {
                let objs = s.pids.map { CA.process(forPID: $0) }.filter { $0 != kAudioObjectUnknown }
                desc = CATapDescription(stereoMixdownOfProcesses: objs)
            }
            desc.uuid = UUID()
            desc.name = "Grabwell tap \(s.key)"
            desc.isPrivate = true
            desc.muteBehavior = .mutedWhenTapped
            var tap = AudioObjectID(kAudioObjectUnknown)
            let st = AudioHardwareCreateProcessTap(desc, &tap)
            guard st == noErr else { throw EngineError.tapFailed(st) }
            taps.append(tap)
            tapUIDs.append(desc.uuid.uuidString)
        }

        let outs = Array(plan.outputs.prefix(Int(GSD_MAX_OUTPUTS)))
        let clock = outs.contains(where: { $0.uid == plan.clock }) ? plan.clock : outs[0].uid
        let desc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Grabwell Sound Engine",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0,
            kAudioAggregateDeviceMainSubDeviceKey: clock,
            kAudioAggregateDeviceClockDeviceKey: clock,
            kAudioAggregateDeviceSubDeviceListKey: outs.map {
                [kAudioSubDeviceUIDKey: $0.uid, kAudioSubDeviceDriftCompensationKey: $0.uid == clock ? 0 : 1] as [String: Any]
            },
            kAudioAggregateDeviceTapListKey: tapUIDs.map {
                [kAudioSubTapUIDKey: $0, kAudioSubTapDriftCompensationKey: 1] as [String: Any]
            },
            kAudioAggregateDeviceTapAutoStartKey: true,
        ]
        let st = AudioHardwareCreateAggregateDevice(desc as CFDictionary, &aggregate)
        guard st == noErr else { throw EngineError.aggregateFailed(st) }

        let rate = CA.get(aggregate, CA.addr(kAudioDevicePropertyNominalSampleRate), Float64(48_000))
        guard let e = gsd_engine_create(rate) else { throw EngineError.aggregateFailed(-1) }
        engine = e

        // Sources: taps are the last input streams of the group device, one stereo interleaved stream each.
        let inputStreams = streamLayout(aggregate, output: false)
        let firstTap = max(0, inputStreams.count - tapUIDs.count)
        for (i, s) in plan.sources.prefix(tapUIDs.count).enumerated() {
            let p = sourcePtr(e, i)
            let layout = firstTap + i < inputStreams.count ? inputStreams[firstTap + i] : (channels: 2, index: firstTap + i)
            let stride = Int32(max(1, layout.channels))
            p.pointee.left = gsd_place(buffer: Int32(layout.index), offset: 0, stride: stride)
            p.pointee.right = gsd_place(buffer: Int32(layout.index), offset: layout.channels > 1 ? 1 : 0, stride: stride)
            p.pointee.active = 1
            p.pointee.current = 0
            sourceIndex[s.key] = i
        }
        e.pointee.sourceCount = Int32(min(tapUIDs.count, plan.sources.count))

        // Outputs: each speaker's streams follow one another in the group device, in the order given.
        var streamBase = 0
        for (i, o) in outs.enumerated() {
            let dev = CA.device(forUID: o.uid)
            let streams = streamLayout(dev, output: true)
            let stereo = CA.array(dev, CA.addr(kAudioDevicePropertyPreferredChannelsForStereo, kAudioObjectPropertyScopeOutput), UInt32.self)
            func place(_ channel: Int) -> gsd_place {
                var first = 1
                for (k, s) in streams.enumerated() {
                    if channel < first + s.channels {
                        return gsd_place(buffer: Int32(streamBase + k), offset: Int32(channel - first), stride: Int32(max(1, s.channels)))
                    }
                    first += s.channels
                }
                return gsd_place(buffer: Int32(streamBase), offset: 0, stride: Int32(max(1, streams.first?.channels ?? 1)))
            }
            let total = streams.reduce(0) { $0 + $1.channels }
            // The user's physical channel choice (B-23) wins over the device's own stereo pair.
            let valid: (Int?) -> Int? = { c in c.flatMap { (1...max(1, total)).contains($0) ? $0 : nil } }
            let lc = valid(o.leftChannel) ?? (stereo.count == 2 ? Int(stereo[0]) : 1)
            let rc = valid(o.rightChannel) ?? (stereo.count == 2 ? Int(stereo[1]) : min(2, max(1, total)))
            let p = outputPtr(e, i)
            p.pointee.left = place(lc)
            p.pointee.right = place(rc)
            p.pointee.active = 1
            p.pointee.current = 0
            gsd_output_alloc_delay(e, Int32(i), engineDelayBufferSeconds)
            outputIndex[o.uid] = i
            streamBase += streams.count
        }
        e.pointee.outputCount = Int32(outs.count)
        e.pointee.inputsNeeded = Int32(max(inputStreams.count, tapUIDs.count))
        lastRenders = 0; lastStarved = 0; quietChecks = 0

        // Plug-ins, created before the sound starts.
        for chain in plan.sources.map(\.effects) + outs.map(\.effects) {
            for slot in chain.slots { if case .unit(let ref) = slot.effect { units[slot.id.uuidString] = makeUnit(ref, rate: rate, key: slot.id.uuidString) } }
        }

        var proc: AudioDeviceIOProcID?
        let block: AudioDeviceIOBlock = { _, input, _, output, _ in
            let buf = output.pointee.mBuffers
            let frames = buf.mNumberChannels > 0 ? buf.mDataByteSize / (buf.mNumberChannels * 4) : 0
            gsd_engine_render(e, input, output, frames)
        }
        var st2 = AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, queue, block)
        guard st2 == noErr, let proc else { throw EngineError.ioFailed(st2) }
        procID = proc
        structure = plan.structure
        update(plan)
        st2 = AudioDeviceStart(aggregate, proc)
        guard st2 == noErr else { throw EngineError.ioFailed(st2) }
        isRunning = true
    }

    /// (channels, buffer index) of each stream of a device, in order.
    private func streamLayout(_ device: AudioObjectID, output: Bool) -> [(channels: Int, index: Int)] {
        let scope = output ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeInput
        return CA.array(device, CA.addr(kAudioDevicePropertyStreams, scope), AudioObjectID.self).enumerated().map { i, s in
            let f: AudioStreamBasicDescription = CA.get(s, CA.addr(kAudioStreamPropertyVirtualFormat), AudioStreamBasicDescription())
            return (Int(max(1, f.mChannelsPerFrame)), i)
        }
    }

    private func makeUnit(_ ref: UnitRef, rate: Double, key: String) -> AudioUnit? {
        var d = AudioComponentDescription(componentType: ref.type, componentSubType: ref.subtype,
                                          componentManufacturer: ref.manufacturer, componentFlags: 0, componentFlagsMask: 0)
        guard let comp = AudioComponentFindNext(nil, &d) else { return nil }
        var unit: AudioUnit?
        guard AudioComponentInstanceNew(comp, &unit) == noErr, let unit else { return nil }
        var fmt = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
                                              mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
                                              mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                                              mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        let size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &fmt, size)
        AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &fmt, size)
        var maxFrames = UInt32(GSD_MAX_FRAMES)
        AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxFrames, 4)
        if let d = Self.classInfo(unit) { defaultStates[key] = d }
        if let data = ref.state { _ = Self.setClassInfo(unit, data) }
        guard AudioUnitInitialize(unit) == noErr else { AudioComponentInstanceDispose(unit); defaultStates[key] = nil; return nil }
        return unit
    }

    static func classInfo(_ unit: AudioUnit) -> Data? {
        var plist: Unmanaged<CFPropertyList>?
        var size = UInt32(MemoryLayout<CFPropertyList>.size)
        guard AudioUnitGetProperty(unit, kAudioUnitProperty_ClassInfo, kAudioUnitScope_Global, 0, &plist, &size) == noErr,
              let value = plist?.takeRetainedValue() else { return nil }
        return try? PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
    }

    static func setClassInfo(_ unit: AudioUnit, _ data: Data) -> Bool {
        guard var plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as CFPropertyList? else { return false }
        let st = withUnsafeMutablePointer(to: &plist) {
            AudioUnitSetProperty(unit, kAudioUnitProperty_ClassInfo, kAudioUnitScope_Global, 0, $0, UInt32(MemoryLayout<CFPropertyList>.size))
        }
        if st == noErr { notifyAllParametersChanged(unit) }
        return st == noErr
    }

    /// Tells the plug-in's own window that every parameter may have changed (after a preset or state change).
    static func notifyAllParametersChanged(_ unit: AudioUnit) {
        var change = AudioUnitParameter(mAudioUnit: unit, mParameterID: kAUParameterListener_AnyParameter,
                                        mScope: kAudioUnitScope_Global, mElement: 0)
        AUParameterListenerNotify(nil, nil, &change)
    }

    // MARK: Plug-in presets, parameters and state (D-11, D-13)

    public func isLoaded(slot: UUID) -> Bool { units[slot.uuidString] != nil }

    public func presets(slot: UUID) -> [UnitPreset] {
        guard let unit = units[slot.uuidString] else { return [] }
        var list: [UnitPreset] = []
        var array: Unmanaged<CFArray>?
        var size = UInt32(MemoryLayout<CFArray>.size)
        if AudioUnitGetProperty(unit, kAudioUnitProperty_FactoryPresets, kAudioUnitScope_Global, 0, &array, &size) == noErr,
           let cf = array?.takeRetainedValue() {
            for i in 0..<CFArrayGetCount(cf) {
                guard let raw = CFArrayGetValueAtIndex(cf, i) else { continue }
                let p = raw.assumingMemoryBound(to: AUPreset.self).pointee
                list.append(UnitPreset(number: p.presetNumber, name: p.presetName.map { $0.takeUnretainedValue() as String } ?? "Preset \(p.presetNumber)"))
            }
        }
        // User presets: .aupreset files in ~/Library/Audio/Presets/<manufacturer>/<plug-in>/ (where hosts save them).
        if let comp = AudioComponentInstanceGetComponent(unit) as AudioComponent? {
            var name: Unmanaged<CFString>?
            if AudioComponentCopyName(comp, &name) == noErr, let full = name?.takeRetainedValue() as String? {
                let parts = full.components(separatedBy: ": ")
                if parts.count >= 2 {
                    let dir = FileManager.default.homeDirectoryForCurrentUser
                        .appendingPathComponent("Library/Audio/Presets/\(parts[0])/\(parts.dropFirst().joined(separator: ": "))")
                    let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
                    for (i, f) in files.filter({ $0.pathExtension == "aupreset" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).enumerated() {
                        list.append(UnitPreset(number: Int32(-1 - i), name: f.deletingPathExtension().lastPathComponent, file: f.path))
                    }
                }
            }
        }
        return list
    }

    public func currentPreset(slot: UUID) -> UnitPreset? {
        guard let unit = units[slot.uuidString] else { return nil }
        var p = AUPreset(presetNumber: 0, presetName: nil)
        var size = UInt32(MemoryLayout<AUPreset>.size)
        guard AudioUnitGetProperty(unit, kAudioUnitProperty_PresentPreset, kAudioUnitScope_Global, 0, &p, &size) == noErr,
              let name = p.presetName?.takeRetainedValue() as String? else { return nil }
        return UnitPreset(number: p.presetNumber, name: name)
    }

    public func setPreset(_ preset: UnitPreset, slot: UUID) -> Bool {
        guard let unit = units[slot.uuidString] else { return false }
        if let file = preset.file {
            guard let data = FileManager.default.contents(atPath: file), setClassInfoKeepingName(unit, data, preset) else { return false }
            return true
        }
        var p = AUPreset(presetNumber: preset.number, presetName: Unmanaged.passUnretained(preset.name as CFString))
        let st = AudioUnitSetProperty(unit, kAudioUnitProperty_PresentPreset, kAudioUnitScope_Global, 0, &p, UInt32(MemoryLayout<AUPreset>.size))
        if st == noErr { Self.notifyAllParametersChanged(unit) }
        return st == noErr
    }

    private func setClassInfoKeepingName(_ unit: AudioUnit, _ data: Data, _ preset: UnitPreset) -> Bool {
        guard Self.setClassInfo(unit, data) else { return false }
        var p = AUPreset(presetNumber: preset.number, presetName: Unmanaged.passUnretained(preset.name as CFString))
        AudioUnitSetProperty(unit, kAudioUnitProperty_PresentPreset, kAudioUnitScope_Global, 0, &p, UInt32(MemoryLayout<AUPreset>.size))
        return true
    }

    public func parameters(slot: UUID) -> [UnitParameter] {
        guard let unit = units[slot.uuidString] else { return [] }
        var size: UInt32 = 0
        var w: DarwinBoolean = false
        guard AudioUnitGetPropertyInfo(unit, kAudioUnitProperty_ParameterList, kAudioUnitScope_Global, 0, &size, &w) == noErr, size > 0 else { return [] }
        var ids = [AudioUnitParameterID](repeating: 0, count: Int(size) / MemoryLayout<AudioUnitParameterID>.size)
        guard AudioUnitGetProperty(unit, kAudioUnitProperty_ParameterList, kAudioUnitScope_Global, 0, &ids, &size) == noErr else { return [] }
        return ids.compactMap { id in
            var info = AudioUnitParameterInfo()
            var s = UInt32(MemoryLayout<AudioUnitParameterInfo>.size)
            guard AudioUnitGetProperty(unit, kAudioUnitProperty_ParameterInfo, kAudioUnitScope_Global, id, &info, &s) == noErr else { return nil }
            let name = info.cfNameString.map { $0.takeUnretainedValue() as String }
                ?? withUnsafeBytes(of: info.name) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            var v: Float = 0
            AudioUnitGetParameter(unit, id, kAudioUnitScope_Global, 0, &v)
            return UnitParameter(id: id, name: name, min: info.minValue, max: info.maxValue, value: v, unit: Self.unitName(info))
        }
    }

    static func unitName(_ info: AudioUnitParameterInfo) -> String {
        switch info.unit {
        case .decibels: return "dB"
        case .hertz: return "Hz"
        case .percent: return "%"
        case .milliseconds: return "ms"
        case .seconds: return "s"
        case .cents: return "cents"
        case .customUnit: return info.unitName.map { $0.takeUnretainedValue() as String } ?? ""
        default: return ""
        }
    }

    public func setParameter(_ id: UInt32, _ value: Float, slot: UUID) {
        guard let unit = units[slot.uuidString] else { return }
        AudioUnitSetParameter(unit, id, kAudioUnitScope_Global, 0, value, 0)
        var change = AudioUnitParameter(mAudioUnit: unit, mParameterID: id, mScope: kAudioUnitScope_Global, mElement: 0)
        AUParameterListenerNotify(nil, nil, &change)
    }

    public func state(slot: UUID) -> Data? { units[slot.uuidString].flatMap(Self.classInfo) }

    @discardableResult public func setState(_ state: Data?, slot: UUID) -> Bool {
        let key = slot.uuidString
        guard let unit = units[key], let data = state ?? defaultStates[key] else { return false }
        return Self.setClassInfo(unit, data)
    }

    /// A live plug-in instance (for showing its own window).
    public func unit(for slot: UUID) -> AudioUnit? { units[slot.uuidString] }

    // MARK: Live changes

    private func update(_ plan: EnginePlan) {
        guard let e = engine else { return }
        let rate = e.pointee.sampleRate
        for s in plan.sources {
            guard let i = sourceIndex[s.key] else { continue }
            let p = sourcePtr(e, i)
            p.pointee.gain = s.gain
            p.pointee.muted = s.muted ? 1 : 0
            p.pointee.limit = s.limit ? 1 : 0
            var mask: UInt64 = 0
            for r in s.routes { if let o = outputIndex[r] { mask |= 1 << UInt64(o) } }
            p.pointee.routes = mask
            fill(&p.pointee.fx, s.effects, rate: rate)
        }
        for o in plan.outputs {
            guard let i = outputIndex[o.uid] else { continue }
            let p = outputPtr(e, i)
            p.pointee.gain = o.gain
            p.pointee.muted = o.muted ? 1 : 0
            p.pointee.role = Int32(o.role)
            p.pointee.balance = o.balance
            p.pointee.swap = o.swap ? 1 : 0
            // The delay line holds engineDelayBufferSeconds; AirPlay line-up needs up to 2.5 s.
            p.pointee.delayFrames = Int32(max(0, min(engineDelayBufferSeconds * 1000 - 100, o.delayMs)) / 1000 * rate)
            fill(&p.pointee.fx, o.effects, rate: rate)
        }
        let test = plan.testTone.flatMap { t in outputIndex[t.uid].map { (Int32($0), Int32(t.side.rawValue)) } } ?? (-1, 0)
        if test.0 != e.pointee.testOutput || test.1 != e.pointee.testSide {
            e.pointee.testEnvelope = 0
            e.pointee.testSide = test.1
            e.pointee.testOutput = test.0
        }
    }

    // MARK: Health (B-24)

    private var lastRenders: UInt64 = 0
    private var lastStarved: UInt64 = 0
    private var quietChecks = 0

    public func health() -> EngineHealth {
        guard isRunning, let e = engine else { return .ok }
        let renders = e.pointee.renders, starved = e.pointee.starved
        defer { lastRenders = renders; lastStarved = starved }
        if renders == lastRenders {
            // No sound pass since the last check: allow one miss (a check right after starting).
            quietChecks += 1
            return quietChecks >= 2 ? .stopped("The speakers stopped taking sound.") : .ok
        }
        quietChecks = 0
        let passes = renders &- lastRenders, missing = starved &- lastStarved
        return passes > 0 && missing == passes ? .noAudio : .ok
    }

    private func fill(_ chain: inout gsd_chain, _ spec: EffectChain, rate: Double) {
        let slots = Array(spec.slots.prefix(Int(GSD_MAX_STAGES)))
        withUnsafeMutablePointer(to: &chain.stages) { stagesPtr in
            stagesPtr.withMemoryRebound(to: gsd_stage.self, capacity: Int(GSD_MAX_STAGES)) { stages in
                for (i, slot) in slots.enumerated() {
                    let st = stages.advanced(by: i)
                    st.pointee.bypass = spec.isSkipped(slot) ? 1 : 0
                    switch slot.effect {
                    case .equalizer(let bands, let pre), .correction(_, let bands, let pre, _):
                        st.pointee.kind = Int32(GSD_STAGE_BIQUADS.rawValue)
                        let coefs = bands.prefix(Int(GSD_MAX_BANDS)).map { b -> gsd_coefs in
                            let q = Biquad.make(b, sampleRate: rate)
                            return gsd_coefs(b0: Float(q.b0), b1: Float(q.b1), b2: Float(q.b2), a1: Float(q.a1), a2: Float(q.a2))
                        }
                        coefs.withUnsafeBufferPointer { gsd_stage_set_biquads(st, $0.baseAddress, Int32($0.count), Float(pow(10, pre / 20))) }
                    case .balance(let b):
                        st.pointee.kind = Int32(GSD_STAGE_BALANCE.rawValue)
                        st.pointee.balance = Float(max(-1, min(1, b)))
                    case .unit:
                        st.pointee.kind = Int32(GSD_STAGE_AU.rawValue)
                        st.pointee.unit = units[slot.id.uuidString]
                    }
                }
            }
        }
        chain.count = Int32(slots.count)
    }

    private func teardown() {
        if let procID, aggregate != kAudioObjectUnknown {
            AudioDeviceStop(aggregate, procID)
            AudioDeviceDestroyIOProcID(aggregate, procID)
        }
        procID = nil
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        aggregate = AudioObjectID(kAudioObjectUnknown)
        for t in taps { AudioHardwareDestroyProcessTap(t) }
        taps = []
        for (_, u) in units { AudioUnitUninitialize(u); AudioComponentInstanceDispose(u) }
        units = [:]
        defaultStates = [:]
        if let e = engine { gsd_engine_destroy(e) }
        engine = nil
        sourceIndex = [:]; outputIndex = [:]
        structure = nil
        isRunning = false
    }
}
