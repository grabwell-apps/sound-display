import Foundation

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
        /// 0 stereo, 1 left of a pair, 2 right of a pair.
        public var role: Int
        public var balance: Float
        public var delayMs: Double
        public var effects: EffectChain
        public init(uid: String, gain: Float = 1, muted: Bool = false, role: Int = 0, balance: Float = 0,
                    delayMs: Double = 0, effects: EffectChain = EffectChain()) {
            self.uid = uid; self.gain = gain; self.muted = muted; self.role = role; self.balance = balance
            self.delayMs = delayMs; self.effects = effects
        }
    }

    public var sources: [Source]
    public var outputs: [Output]
    /// The output whose clock the others follow.
    public var clock: String

    public init(sources: [Source], outputs: [Output], clock: String) {
        self.sources = sources; self.outputs = outputs; self.clock = clock
    }

    /// The parts that need the engine rebuilt when they change (taps and devices); the rest changes live.
    public struct Structure: Equatable, Sendable {
        public var sources: [String: [Int32]]
        public var outputs: [String]
        public var clock: String
        public var units: [String]
    }

    public var structure: Structure {
        Structure(sources: Dictionary(uniqueKeysWithValues: sources.map { ($0.key, $0.pids.sorted()) }),
                  outputs: outputs.map(\.uid), clock: clock,
                  units: (sources.map(\.effects) + outputs.map(\.effects)).flatMap { $0.unitKeys })
    }
}

/// Runs an `EnginePlan`.
public protocol SoundEngine: AnyObject {
    var isRunning: Bool { get }
    /// Last problem, in words for the user (nil when fine).
    var problem: String? { get }
    func apply(_ plan: EnginePlan?)
    /// Peak levels 0…1 for a source key or output uid (for the meters).
    func level(source key: String) -> (Float, Float)
    func level(output uid: String) -> (Float, Float)
}

/// Records plans for tests.
public final class FakeSoundEngine: SoundEngine {
    public private(set) var plans: [EnginePlan?] = []
    public private(set) var rebuilds = 0
    public var isRunning: Bool { plans.last.flatMap { $0 } != nil }
    public var problem: String?
    public init() {}
    public func apply(_ plan: EnginePlan?) {
        if plans.last.flatMap({ $0 })?.structure != plan?.structure { rebuilds += 1 }
        plans.append(plan)
    }
    public var current: EnginePlan? { plans.last.flatMap { $0 } }
    public func level(source key: String) -> (Float, Float) { (0, 0) }
    public func level(output uid: String) -> (Float, Float) { (0, 0) }
}

/// Room in each output's delay line: enough to line local speakers up with AirPlay (about 2 s late).
public let engineDelayBufferSeconds = 2.6
