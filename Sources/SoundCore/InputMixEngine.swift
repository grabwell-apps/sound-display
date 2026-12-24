import Foundation
import CoreAudio
import AudioToolbox

/// What Input Mix should capture (E-02, E-03).
public struct InputMixPlan: Codable, Equatable, Sendable {
    public var appPIDs: [Int32] = []
    public var mics: [String] = []
    public var appGain: Float = 1
    public var appMuted = false
    public var micGains: [String: Float] = [:]
    public var micMuted: [String: Bool] = [:]
    /// Short test tone mixed in (to check levels in the recorder).
    public var testTone = false
    /// Also make "Grabwell Split Input" (E-07 "Combined and separate"); false = only the stereo Mix Input.
    public var split = true
    public init() {}
}

/// Makes the two virtual inputs other apps can record from. Real: `TapInputMix`; tests: `FakeInputMix`.
public protocol InputMixEngine: AnyObject {
    var isRunning: Bool { get }
    var problem: String? { get }
    @discardableResult func start(_ plan: InputMixPlan) -> Bool
    func update(_ plan: InputMixPlan)
    func stop()
    /// Peak levels, linear (1 = 0 dBFS; sources can go over before the mix is limited). Keys (E-06):
    /// "apps" and each mic uid: level after gain and mute; "activity:apps", "activity:<uid>": the incoming signal
    /// before gain and mute; "group:apps", "group:mics", "group:combined": the groups and the whole mix before its
    /// 0 dBFS ceiling.
    func levels() -> [String: Float]
}

public final class FakeInputMix: InputMixEngine {
    public private(set) var isRunning = false
    public var problem: String?
    public private(set) var plans: [InputMixPlan] = []
    public var failNext = false
    /// What `levels()` returns while running (tests set it).
    public var fakeLevels: [String: Float] = ["apps": 0.5]
    public init() {}
    public func start(_ plan: InputMixPlan) -> Bool {
        if failNext { problem = "failed"; failNext = false; return false }
        isRunning = true; problem = nil; plans.append(plan); return true
    }
    public func update(_ plan: InputMixPlan) { plans.append(plan) }
    public func stop() { isRunning = false }
    public func levels() -> [String: Float] { isRunning ? fakeLevels : [:] }
}

/// Process ids the sound engine must leave out of its "everything" tap (the Input Mix helper's own sound).
public var engineExcludedPIDs: Set<Int32> = []

public let mixInputUID = ourDevicePrefix + "mix-input"
public let splitInputUID = ourDevicePrefix + "split-input"

/// Input Mix without a driver:
/// - "Grabwell Split Input": a public group of the chosen microphones plus a public tap of the chosen apps
///   (microphones first, then the apps' 2 channels).
/// - "Grabwell Mix Input": a helper process (this app started with `-MixHost`) mixes everything to stereo; a public,
///   muted tap of that helper is the input other apps record from. The helper is never heard on the speakers.
public final class TapInputMix: InputMixEngine {
    public private(set) var isRunning = false
    public private(set) var problem: String?
    private var helper: Process?
    private var helperIn: FileHandle?
    private var peaks: [String: Float] = [:]
    private let peaksLock = NSLock()
    private var objects: [AudioObjectID] = []   // aggregates
    private var taps: [AudioObjectID] = []
    private let executable: String

    public init(executable: String = Bundle.main.executablePath ?? CommandLine.arguments[0]) { self.executable = executable }

    public func start(_ plan: InputMixPlan) -> Bool {
        stop()
        do {
            if plan.split { try makeSplit(plan) }
            try startHelper(plan)
            try makeMix()
            isRunning = true; problem = nil
            return true
        } catch {
            problem = "\(error)"
            stop()
            return false
        }
    }

    public func update(_ plan: InputMixPlan) {
        guard isRunning else { return }
        send(plan)
    }

    public func stop() {
        for a in objects { AudioHardwareDestroyAggregateDevice(a) }
        objects = []
        for t in taps { AudioHardwareDestroyProcessTap(t) }
        taps = []
        if let h = helper {
            engineExcludedPIDs.remove(h.processIdentifier)
            try? helperIn?.close()
            if h.isRunning { h.terminate() }
        }
        helper = nil; helperIn = nil
        isRunning = false
        peaksLock.withLock { peaks = [:] }
    }

    public func levels() -> [String: Float] { peaksLock.withLock { peaks } }

    enum MixError: Error, CustomStringConvertible {
        case tap(OSStatus), aggregate(OSStatus), helper(String)
        var description: String {
            switch self {
            case .tap(let s): return "Couldn't capture the apps (\(s)). Allow System Audio Recording in Settings › Permissions."
            case .aggregate(let s): return "macOS didn't create the virtual input (\(s))."
            case .helper(let m): return m
            }
        }
    }

    private func publicTap(_ processes: [AudioObjectID], name: String, mute: CATapMuteBehavior) throws -> String {
        let desc = CATapDescription(stereoMixdownOfProcesses: processes)
        desc.uuid = UUID()
        desc.name = name
        desc.isPrivate = false
        desc.muteBehavior = mute
        var tap = AudioObjectID(kAudioObjectUnknown)
        let st = AudioHardwareCreateProcessTap(desc, &tap)
        guard st == noErr else { throw MixError.tap(st) }
        taps.append(tap)
        return desc.uuid.uuidString
    }

    private func publicAggregate(name: String, uid: String, subdevices: [String], taps tapUIDs: [String]) throws {
        var desc: [String: Any] = [
            kAudioAggregateDeviceNameKey: name,
            kAudioAggregateDeviceUIDKey: uid,
            kAudioAggregateDeviceIsPrivateKey: 0,
            kAudioAggregateDeviceIsStackedKey: 0,
            kAudioAggregateDeviceTapListKey: tapUIDs.map { [kAudioSubTapUIDKey: $0, kAudioSubTapDriftCompensationKey: 1] as [String: Any] },
            kAudioAggregateDeviceTapAutoStartKey: true,
        ]
        if let clock = subdevices.first {
            desc[kAudioAggregateDeviceMainSubDeviceKey] = clock
            desc[kAudioAggregateDeviceClockDeviceKey] = clock
            desc[kAudioAggregateDeviceSubDeviceListKey] = subdevices.map {
                [kAudioSubDeviceUIDKey: $0, kAudioSubDeviceDriftCompensationKey: $0 == clock ? 0 : 1] as [String: Any]
            }
        }
        var agg = AudioObjectID(kAudioObjectUnknown)
        let st = AudioHardwareCreateAggregateDevice(desc as CFDictionary, &agg)
        guard st == noErr else { throw MixError.aggregate(st) }
        objects.append(agg)
    }

    private func makeSplit(_ plan: InputMixPlan) throws {
        let procs = plan.appPIDs.map { CA.process(forPID: $0) }.filter { $0 != kAudioObjectUnknown }
        var tapUIDs: [String] = []
        if !procs.isEmpty { tapUIDs.append(try publicTap(procs, name: "Grabwell Split apps", mute: .unmuted)) }
        let mics = plan.mics.filter { CA.device(forUID: $0) != kAudioObjectUnknown }
        guard !mics.isEmpty || !tapUIDs.isEmpty else { return }
        try publicAggregate(name: "Grabwell Split Input", uid: splitInputUID, subdevices: mics, taps: tapUIDs)
    }

    private func startHelper(_ plan: InputMixPlan) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = ["-MixHost"]
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { throw MixError.helper("The mixing helper didn't start: \(error.localizedDescription)") }
        helper = p
        helperIn = inPipe.fileHandleForWriting
        engineExcludedPIDs.insert(p.processIdentifier)
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard !d.isEmpty, let self else { return }
            for line in d.split(separator: 0x0A) {
                if let obj = try? JSONDecoder().decode([String: Float].self, from: Data(line)) {
                    self.peaksLock.withLock { self.peaks = obj }
                }
            }
        }
        send(plan)
    }

    private func send(_ plan: InputMixPlan) {
        guard var d = try? JSONEncoder().encode(plan) else { return }
        d.append(0x0A)
        try? helperIn?.write(contentsOf: d)
    }

    private func makeMix() throws {
        guard let h = helper else { return }
        // The helper's audio process appears once it starts playing.
        var proc = AudioObjectID(kAudioObjectUnknown)
        for _ in 0..<40 {
            proc = CA.process(forPID: h.processIdentifier)
            if proc != kAudioObjectUnknown { break }
            usleep(50_000)
        }
        guard proc != kAudioObjectUnknown else { throw MixError.helper("The mixing helper didn't start playing.") }
        let tap = try publicTap([proc], name: "Grabwell Mix", mute: .muted)
        try publicAggregate(name: "Grabwell Mix Input", uid: mixInputUID, subdevices: [], taps: [tap])
    }
}

/// The helper process: mixes the chosen microphones and apps to stereo and plays it (silently: the main app taps
/// and mutes it). Reads plans as JSON lines on stdin; writes peak levels as JSON lines on stdout. Ends when stdin
/// closes.
public enum MixHost {
    final class Shared {
        var appGain: Float = 1
        var micGains: [Float] = Array(repeating: 1, count: 8)
        var tone = false
        var phase: Float = 0
        var peaks: [Float] = Array(repeating: 0, count: 9)   // after gain and mute: 0 = apps, 1… = mics
        var activity: [Float] = Array(repeating: 0, count: 9) // incoming, before gain and mute
        var groups: [Float] = [0, 0]                          // microphones together, the whole mix before its ceiling
    }

    public static func run() -> Never {
        let shared = Shared()
        var current = InputMixPlan()
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        var tapID = AudioObjectID(kAudioObjectUnknown)
        var procID: AudioDeviceIOProcID?
        var micChannels: [Int] = []
        var micUIDs: [String] = []

        func teardown() {
            if let p = procID { AudioDeviceStop(aggregate, p); AudioDeviceDestroyIOProcID(aggregate, p) }
            procID = nil
            if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
            aggregate = AudioObjectID(kAudioObjectUnknown)
            if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
            tapID = AudioObjectID(kAudioObjectUnknown)
        }

        func build(_ plan: InputMixPlan) {
            teardown()
            guard let outUID: String = {
                let id: AudioObjectID = CA.get(CA.system, CA.addr(kAudioHardwarePropertyDefaultOutputDevice), AudioObjectID(kAudioObjectUnknown))
                return id == kAudioObjectUnknown ? nil : CA.string(id, CA.addr(kAudioDevicePropertyDeviceUID))
            }() else { return }
            micUIDs = plan.mics.filter { CA.device(forUID: $0) != kAudioObjectUnknown }
            micChannels = micUIDs.map { CA.channelCount(CA.device(forUID: $0), output: false) }
            var tapUIDs: [String] = []
            let procs = plan.appPIDs.map { CA.process(forPID: $0) }.filter { $0 != kAudioObjectUnknown }
            if !procs.isEmpty {
                let d = CATapDescription(stereoMixdownOfProcesses: procs)
                d.uuid = UUID(); d.isPrivate = true; d.muteBehavior = .unmuted; d.name = "Grabwell Mix apps"
                if AudioHardwareCreateProcessTap(d, &tapID) == noErr { tapUIDs.append(d.uuid.uuidString) }
            }
            let subs = micUIDs + [outUID]
            let desc: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Grabwell Mixer", kAudioAggregateDeviceUIDKey: ourDevicePrefix + "mixer",
                kAudioAggregateDeviceIsPrivateKey: 1, kAudioAggregateDeviceIsStackedKey: 0,
                kAudioAggregateDeviceMainSubDeviceKey: outUID, kAudioAggregateDeviceClockDeviceKey: outUID,
                kAudioAggregateDeviceSubDeviceListKey: subs.map { [kAudioSubDeviceUIDKey: $0, kAudioSubDeviceDriftCompensationKey: $0 == outUID ? 0 : 1] as [String: Any] },
                kAudioAggregateDeviceTapListKey: tapUIDs.map { [kAudioSubTapUIDKey: $0, kAudioSubTapDriftCompensationKey: 1] as [String: Any] },
                kAudioAggregateDeviceTapAutoStartKey: true,
            ]
            guard AudioHardwareCreateAggregateDevice(desc as CFDictionary, &aggregate) == noErr else { return }
            let rate = Float(CA.get(aggregate, CA.addr(kAudioDevicePropertyNominalSampleRate), Float64(48_000)))
            let micCount = micUIDs.count
            let chans = micChannels
            let hasTap = !tapUIDs.isEmpty
            let block: AudioDeviceIOBlock = { _, input, _, output, _ in
                let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
                let outs = UnsafeMutableAudioBufferListPointer(output)
                guard let o = outs.first, let od = o.mData?.assumingMemoryBound(to: Float.self) else { return }
                let oc = Int(max(1, o.mNumberChannels))
                let frames = Int(o.mDataByteSize) / (4 * oc)
                memset(od, 0, Int(o.mDataByteSize))
                // Input streams: one per microphone (in order), then the apps' tap.
                var stream = 0
                for m in 0..<micCount {
                    guard stream < ins.count, let d = ins[stream].mData?.assumingMemoryBound(to: Float.self) else { stream += 1; continue }
                    let c = Int(max(1, ins[stream].mNumberChannels))
                    let g = shared.micGains[min(m, 7)]
                    var peak: Float = 0, incoming: Float = 0
                    for f in 0..<frames {
                        let rl = d[f * c], rr = chans[m] > 1 && c > 1 ? d[f * c + 1] : d[f * c]
                        let l = rl * g, r = rr * g
                        od[f * oc] += l
                        if oc > 1 { od[f * oc + 1] += r }
                        peak = max(peak, abs(l), abs(r))
                        incoming = max(incoming, abs(rl), abs(rr))
                    }
                    shared.peaks[1 + min(m, 7)] = max(shared.peaks[1 + min(m, 7)], peak)
                    shared.activity[1 + min(m, 7)] = max(shared.activity[1 + min(m, 7)], incoming)
                    stream += 1
                }
                // Only the microphones are in the buffer so far: their group level.
                var micGroup: Float = 0
                for i in 0..<(frames * oc) { micGroup = max(micGroup, abs(od[i])) }
                shared.groups[0] = max(shared.groups[0], micGroup)
                if hasTap, ins.count > 0, let d = ins[ins.count - 1].mData?.assumingMemoryBound(to: Float.self) {
                    let c = Int(max(1, ins[ins.count - 1].mNumberChannels))
                    let g = shared.appGain
                    var peak: Float = 0, incoming: Float = 0
                    for f in 0..<frames {
                        let rl = d[f * c], rr = c > 1 ? d[f * c + 1] : d[f * c]
                        let l = rl * g, r = rr * g
                        od[f * oc] += l
                        if oc > 1 { od[f * oc + 1] += r }
                        peak = max(peak, abs(l), abs(r))
                        incoming = max(incoming, abs(rl), abs(rr))
                    }
                    shared.peaks[0] = max(shared.peaks[0], peak)
                    shared.activity[0] = max(shared.activity[0], incoming)
                }
                if shared.tone {
                    for f in 0..<frames {
                        let s = sinf(shared.phase) * 0.25
                        shared.phase += 2 * .pi * 440 / rate
                        if shared.phase > 2 * .pi { shared.phase -= 2 * .pi }
                        od[f * oc] += s
                        if oc > 1 { od[f * oc + 1] += s }
                    }
                }
                // The whole mix before its ceiling (over 1 = cut here), then a ceiling so the sum never wraps.
                var combined: Float = 0
                for i in 0..<(frames * oc) { let x = od[i]; combined = max(combined, abs(x)); od[i] = x > 1 ? 1 : x < -1 ? -1 : x }
                shared.groups[1] = max(shared.groups[1], combined)
            }
            var p: AudioDeviceIOProcID?
            guard AudioDeviceCreateIOProcIDWithBlock(&p, aggregate, DispatchQueue(label: "mixhost", qos: .userInteractive), block) == noErr, let p else { return }
            procID = p
            AudioDeviceStart(aggregate, p)
        }

        func apply(_ plan: InputMixPlan) {
            shared.appGain = plan.appMuted ? 0 : plan.appGain
            for (i, uid) in plan.mics.prefix(8).enumerated() {
                shared.micGains[i] = (plan.micMuted[uid] ?? false) ? 0 : (plan.micGains[uid] ?? 1)
            }
            shared.tone = plan.testTone
        }

        DispatchQueue.global().async {
            while let line = readLine() {
                guard let d = line.data(using: .utf8), let plan = try? JSONDecoder().decode(InputMixPlan.self, from: d) else { continue }
                DispatchQueue.main.async {
                    let rebuild = plan.appPIDs != current.appPIDs || plan.mics != current.mics || procID == nil
                    current = plan
                    apply(plan)
                    if rebuild { build(plan) }
                }
            }
            DispatchQueue.main.async { teardown(); exit(0) }
        }
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            var out: [String: Float] = ["apps": shared.peaks[0], "activity:apps": shared.activity[0],
                                        "group:apps": shared.peaks[0], "group:mics": shared.groups[0], "group:combined": shared.groups[1]]
            for (i, uid) in micUIDs.prefix(8).enumerated() { out[uid] = shared.peaks[1 + i]; out["activity:" + uid] = shared.activity[1 + i] }
            for i in shared.peaks.indices { shared.peaks[i] *= 0.6; shared.activity[i] *= 0.6 }
            for i in shared.groups.indices { shared.groups[i] *= 0.6 }
            if let d = try? JSONEncoder().encode(out) {
                FileHandle.standardOutput.write(d + Data([0x0A]))
            }
        }
        signal(SIGTERM) { _ in exit(0) }
        RunLoop.main.run()
        exit(0)
    }
}
