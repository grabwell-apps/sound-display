import Foundation

/// What a speaker plays in a stereo pair or surround layout (B-10, B-22). The engine receives stereo from apps, so
/// the centre, surround and subwoofer roles are made from the left and right channels.
public enum SpeakerRole: Int, Codable, CaseIterable, Sendable, Identifiable {
    /// Not part of a layout: plays the full stereo sound (also called "Unassigned").
    case full = 0
    case frontLeft = 1, frontRight = 2, center = 3, surroundLeft = 4, surroundRight = 5, subwoofer = 6
    public var id: Int { rawValue }
    public var title: String {
        switch self {
        case .full: return "Unassigned"
        case .frontLeft: return "Front Left"
        case .frontRight: return "Front Right"
        case .center: return "Center"
        case .surroundLeft: return "Left Surround"
        case .surroundRight: return "Right Surround"
        case .subwoofer: return "Subwoofer"
        }
    }
    /// Badge text on an output row.
    public var short: String {
        switch self {
        case .full: return "L+R"
        case .frontLeft: return "L"
        case .frontRight: return "R"
        case .center: return "C"
        case .surroundLeft: return "LS"
        case .surroundRight: return "RS"
        case .subwoofer: return "Sub"
        }
    }
    /// The role on the other side (for swapping sides).
    public var mirrored: SpeakerRole {
        switch self {
        case .frontLeft: return .frontRight
        case .frontRight: return .frontLeft
        case .surroundLeft: return .surroundRight
        case .surroundRight: return .surroundLeft
        default: return self
        }
    }
}

/// Speaker layouts (B-22).
public enum SpeakerLayout: String, Codable, CaseIterable, Sendable, Identifiable {
    case stereo, quad, surround51
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .stereo: return "2.0 Stereo"
        case .quad: return "4.0 Surround"
        case .surround51: return "5.1 Surround"
        }
    }
    /// The roles this layout uses, in the order the channel test walks through them.
    public var roles: [SpeakerRole] {
        switch self {
        case .stereo: return [.frontLeft, .frontRight]
        case .quad: return [.frontLeft, .frontRight, .surroundLeft, .surroundRight]
        case .surround51: return [.frontLeft, .frontRight, .center, .surroundLeft, .surroundRight, .subwoofer]
        }
    }
}

/// What the processing engine should do, as plain values. `SoundModel` builds it from the user's choices; an engine
/// (real or fake) turns it into sound. Two plans with the same `structure` can be switched without a dropout.
public struct EnginePlan: Equatable, Sendable {
    public struct Source: Equatable, Sendable {
        /// "everything" for the rest of the Mac's sound, otherwise the app's bundle id.
        public var key: String
        /// Process ids captured by this source (for "everything": the processes left out of it).
        public var pids: [Int32]
        public var gain: Float
        public var muted: Bool
        public var limit: Bool
        /// Output UIDs this source plays on.
        public var routes: [String]
        public var effects: EffectChain
        public init(key: String, pids: [Int32], gain: Float = 1, muted: Bool = false, limit: Bool = false,
                    routes: [String], effects: EffectChain = EffectChain()) {
            self.key = key; self.pids = pids; self.gain = gain; self.muted = muted; self.limit = limit
            self.routes = routes; self.effects = effects
        }
    }

    public struct Output: Equatable, Sendable {
        public var uid: String
        /// Software gain (1 when the device's own volume control does the job).
        public var gain: Float
        public var muted: Bool
        /// A `SpeakerRole` raw value: 0 full stereo, 1 front left, 2 front right, 3 centre, 4/5 surrounds, 6 sub.
        public var role: Int
        public var balance: Float
        public var delayMs: Double
        public var effects: EffectChain
        /// Left and right change places on this speaker (B-23).
        public var swap: Bool
        /// The device's physical channels (1-based) that play left and right; nil = the device's own stereo pair.
        public var leftChannel: Int?
        public var rightChannel: Int?
        public init(uid: String, gain: Float = 1, muted: Bool = false, role: Int = 0, balance: Float = 0,
                    delayMs: Double = 0, effects: EffectChain = EffectChain(), swap: Bool = false,
                    leftChannel: Int? = nil, rightChannel: Int? = nil) {
            self.uid = uid; self.gain = gain; self.muted = muted; self.role = role; self.balance = balance
            self.delayMs = delayMs; self.effects = effects; self.swap = swap
            self.leftChannel = leftChannel; self.rightChannel = rightChannel
        }
    }

    /// A test tone on one output (B-23): left, right or both of its channels.
    public struct TestTone: Equatable, Sendable {
        public enum Side: Int, Sendable { case left = 1, right = 2, both = 3 }
        public var uid: String
        public var side: Side
        public init(uid: String, side: Side) { self.uid = uid; self.side = side }
    }

    public var sources: [Source]
    public var outputs: [Output]
    /// The output whose clock the others follow.
    public var clock: String
    /// A channel test running now (B-23).
    public var testTone: TestTone?

    public init(sources: [Source], outputs: [Output], clock: String, testTone: TestTone? = nil) {
        self.sources = sources; self.outputs = outputs; self.clock = clock; self.testTone = testTone
    }

    /// The parts that need the engine rebuilt when they change (taps and devices); the rest changes live.
    public struct Structure: Equatable, Sendable {
        public var sources: [String: [Int32]]
        /// The outputs in the engine, sorted: a speaker that joins or leaves the group while it stays in the engine
        /// (a prepared output, D-10) only changes routes, which happens live.
        public var outputs: [String]
        public var clock: String
        public var units: [String]
        /// Physical channel choices, set when the engine starts.
        public var channels: [String: [Int]]
    }

    public var structure: Structure {
        Structure(sources: Dictionary(uniqueKeysWithValues: sources.map { ($0.key, $0.pids.sorted()) }),
                  outputs: outputs.map(\.uid).sorted(), clock: clock,
                  units: (sources.map(\.effects) + outputs.map(\.effects)).flatMap { $0.unitKeys },
                  channels: outputs.reduce(into: [:]) { m, o in
                      if o.leftChannel != nil || o.rightChannel != nil { m[o.uid] = [o.leftChannel ?? 0, o.rightChannel ?? 0] }
                  })
    }
}

/// How the running engine is doing (B-24), checked every few seconds while it runs.
public enum EngineHealth: Equatable, Sendable {
    case ok
    /// The engine stopped on its own (a device went away, the sound system restarted…).
    case stopped(String)
    /// It runs, but the apps' sound doesn't reach it.
    case noAudio
}

/// Runs an `EnginePlan`.
public protocol SoundEngine: AnyObject {
    var isRunning: Bool { get }
    /// Last problem, in words for the user (nil when fine).
    var problem: String? { get }
    func apply(_ plan: EnginePlan?)
    /// How it is doing since the last check (B-24).
    func health() -> EngineHealth
    /// Peak levels 0…1 for a source key or output uid (for the meters).
    func level(source key: String) -> (Float, Float)
    func level(output uid: String) -> (Float, Float)
}

/// Records plans for tests.
public final class FakeSoundEngine: SoundEngine {
    public private(set) var plans: [EnginePlan?] = []
    public private(set) var rebuilds = 0
    public private(set) var isRunning = false
    public var problem: String?
    /// Test helper: the next starts fail with this message (nil = they work).
    public var failToStart: String?
    /// Test helper: what the next health check reports.
    public var nextHealth: EngineHealth = .ok
    public init() {}
    public func apply(_ plan: EnginePlan?) {
        if plans.last.flatMap({ $0 })?.structure != plan?.structure { rebuilds += 1 }
        plans.append(plan)
        if plan != nil, let f = failToStart { isRunning = false; problem = f; return }
        isRunning = plan != nil
        problem = nil
    }
    public func health() -> EngineHealth { defer { nextHealth = .ok }; return isRunning ? nextHealth : .ok }
    public var current: EnginePlan? { isRunning ? plans.last.flatMap { $0 } : nil }
    public func level(source key: String) -> (Float, Float) { (0, 0) }
    public func level(output uid: String) -> (Float, Float) { (0, 0) }
}

/// Room in each output's delay line: enough to line local speakers up with AirPlay (about 2 s late).
public let engineDelayBufferSeconds = 2.6
