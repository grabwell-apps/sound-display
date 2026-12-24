import Foundation
import SoundCore

// Sound outputs, milestone M11: alert output and volume (B-20), offline outputs (B-21), surround layouts (B-22),
// channel tools (B-23), fallback when processing fails (B-24) and automatic delay alignment (B-25).

/// Why processing went back to normal playback (B-24).
public enum ProcessingFallback: Equatable, Sendable {
    /// The engine stopped on its own while playing.
    case stopped(String)
    /// The engine couldn't start.
    case couldNotStart(String)
    /// The engine ran but got none of the apps' sound.
    case noAudio
    /// An output uses a format the engine can't use (the output's UID).
    case unsupported(String)
}

/// A channel test in progress (B-23): a quiet tone walks through these steps.
public struct ChannelTest: Equatable, Sendable {
    public struct Step: Equatable, Sendable {
        public var uid: String
        public var side: EnginePlan.TestTone.Side
        /// What is playing now, e.g. "Left" or "Front Right".
        public var label: String
    }
    public var steps: [Step]
    public var index = 0
    public var current: Step { steps[min(index, steps.count - 1)] }
}

/// Where alert sounds and sound effects play (B-20).
public enum AlertTarget: Hashable, Sendable {
    /// The same speaker as everything else (the group's first real speaker).
    case followSound
    /// Whatever macOS has chosen; this app leaves it alone.
    case system
    case device(String)
}

/// Automatic delays for speakers playing the same sound (B-25).
public struct Alignment: Equatable, Sendable {
    /// Extra delay in ms per output UID.
    public var delays: [String: Double] = [:]
    /// Set when automatic compensation is off, with the reason.
    public var note: String?
}

extension SoundModel {
    /// Seconds between checks of the running engine (B-24).
    public static let healthCheckSeconds = 2.0
    /// Seconds per step of the channel test (B-23).
    public static let channelTestStepSeconds = 1.5
    /// Lowest and highest sample rates the engine takes (B-24).
    public static let engineRates = 44_100.0...192_000.0
    /// The largest gap automatic alignment makes up (B-25). macOS's AirPlay device plays about 2 s late, so a group
    /// whose slowest member is AirPlay may be lined up to the engine's limit.
    public static let alignmentLimitSeconds = 1.0
    public static var airPlayAlignmentLimitSeconds: Double { maxDelayMs / 1000 }

    // MARK: B-21 offline outputs

    /// Remembers every device seen, with its name and last sample rate.
    func rememberDevices() {
        for d in devices {
            let k = KnownDevice(d)
            if settings.knownDevices[d.uid] != k { settings.knownDevices[d.uid] = k }
        }
    }

    /// Outputs that aren't connected now: devices seen before and group members, in the list's order.
    public var offlineOutputs: [String] {
        var uids = settings.knownDevices.filter { $0.value.hasOutput }.map(\.key)
        for uid in settings.group where !uids.contains(uid) { uids.append(uid) }
        let off = uids.filter { !isConnected($0) && !(settings.devices[$0]?.hidden ?? false) }
        return off.sorted { a, b in
            let ia = settings.order.firstIndex(of: a) ?? .max, ib = settings.order.firstIndex(of: b) ?? .max
            return ia != ib ? ia < ib : name(a).localizedCaseInsensitiveCompare(name(b)) == .orderedAscending
        }
    }

    /// The sample rate a device used when last seen.
    public func lastSampleRate(_ uid: String) -> Double? {
        device(uid)?.sampleRate ?? settings.knownDevices[uid]?.sampleRate
    }

    /// "2 offline outputs", "All offline", or nil when every one is connected.
    public func offlineSummary(_ uids: [String]) -> String? {
        let off = uids.filter { !isConnected($0) }.count
        if off == 0 { return nil }
        if off == uids.count { return "All offline" }
        return off == 1 ? "1 offline output" : "\(off) offline outputs"
    }

    /// Forgets an offline device: it leaves the lists, the group and the priority lists.
    public func forgetDevice(_ uid: String) {
        guard !isConnected(uid) else { return }
        settings.knownDevices[uid] = nil
        settings.knownNames[uid] = nil
        settings.group.removeAll { $0 == uid }
        settings.previousGroup.removeAll { $0 == uid }
        settings.guardSettings.priority.removeAll { $0 == uid }
        settings.guardSettings.inputPriority.removeAll { $0 == uid }
        settings.order.removeAll { $0 == uid }
        if settings.alertOutput == uid { settings.alertOutput = nil }
    }

    // MARK: B-20 alert output and volume

    public var alertTarget: AlertTarget {
        if settings.alertsFollowOutput { return .followSound }
        return settings.alertOutput.map { .device($0) } ?? .system
    }

    /// The output macOS plays alerts on right now.
    public var alertDevice: String? { system.defaultDevice(.systemOutput) }

    public func setAlertTarget(_ t: AlertTarget) {
        switch t {
        case .followSound:
            settings.alertsFollowOutput = true; settings.alertOutput = nil
            if let first = activeGroup.first(where: { $0 != multiUID }) { system.setDefaultDevice(.systemOutput, uid: first) }
        case .system:
            settings.alertsFollowOutput = false; settings.alertOutput = nil
        case .device(let uid):
            settings.alertsFollowOutput = false; settings.alertOutput = uid
            if isConnected(uid), system.defaultDevice(.systemOutput) != uid {
                expectedAlert = uid
                system.setDefaultDevice(.systemOutput, uid: uid)
            }
        }
    }

    /// Keeps a chosen alert output: puts it back when it reconnects, and takes on a choice made in System Settings.
    func followAlertOutput(arrived: Set<String>) {
        guard case .device(let want) = alertTarget, isConnected(want), let current = system.defaultDevice(.systemOutput),
              current != want else { return }
        if arrived.contains(want) || current == multiUID || !isConnected(current) {
            expectedAlert = want
            system.setDefaultDevice(.systemOutput, uid: want)
        } else if current != expectedAlert {
            settings.alertOutput = current   // changed in System Settings: that is the new choice
            expectedAlert = current
        }
    }

    /// Reads macOS's alert volume again (Settings and `gsd alert` call this before showing it).
    public func refreshAlertVolume() { alertVolume = system.alertVolume() }

    public func setAlertVolume(_ v: Float) {
        let v = max(0, min(1, v))
        system.setAlertVolume(v)
        alertVolume = v
    }

    // MARK: B-22 layouts and roles

    /// Roles that take effect now: in a group of two or more, roles of the current layout only, and only once both
    /// front speakers are assigned (until then every speaker plays full stereo, B-10).
    public var effectiveRoles: [String: SpeakerRole] {
        let active = activeGroup
        guard active.count > 1 else { return [:] }
        let allowed = Set(settings.layout.roles)
        var m: [String: SpeakerRole] = [:]
        for uid in active {
            let r = deviceSettings(uid).speakerRole
            if r != .full, allowed.contains(r) { m[uid] = r }
        }
        let have = Set(m.values)
        return have.contains(.frontLeft) && have.contains(.frontRight) ? m : [:]
    }

    /// The role a speaker plays now (`.full` when it plays full stereo).
    public func effectiveRole(_ uid: String) -> SpeakerRole { effectiveRoles[uid] ?? .full }

    /// A note when roles are set but can't form the layout yet.
    public var layoutNote: String? {
        let active = activeGroup
        guard active.count > 1, active.contains(where: { deviceSettings($0).role != 0 }), effectiveRoles.isEmpty else { return nil }
        return "Choose a Front Left and a Front Right speaker. Until then every speaker plays the full sound in sync."
    }

    /// Bluetooth speakers in a layout (their timing wanders, so the stereo image may move).
    public var unstableLayoutSpeakers: [String] {
        effectiveRoles.keys.filter { device($0)?.transport == .bluetooth }.sorted()
    }

    /// Changes the layout; roles the new layout doesn't have go back to full stereo.
    public func setLayout(_ layout: SpeakerLayout) {
        settings.layout = layout
        let allowed = Set(layout.roles)
        for (uid, ds) in settings.devices where ds.role != 0 && !allowed.contains(ds.speakerRole) {
            settings.devices[uid]?.role = 0
        }
        applyRouting()
    }

    /// Gives a speaker a role. A role belongs to one speaker: whoever had it goes back to full stereo.
    public func setRole(_ uid: String, _ role: SpeakerRole) {
        if role != .full {
            for (other, ds) in settings.devices where other != uid && ds.role == role.rawValue { settings.devices[other]?.role = 0 }
        }
        edit(uid) { $0.role = role.rawValue }
    }

    /// Left and right speakers change places (front and surround pairs).
    public func swapSides() {
        for (uid, ds) in settings.devices where ds.role != 0 {
            settings.devices[uid]?.role = ds.speakerRole.mirrored.rawValue
        }
        applyRouting()
    }

    /// Clears every role (all speakers play full stereo again).
    public func clearRoles() {
        for (uid, ds) in settings.devices where ds.role != 0 { settings.devices[uid]?.role = 0 }
        applyRouting()
    }

    // MARK: B-23 channel tools

    public func setSwapChannels(_ uid: String, _ on: Bool) { edit(uid) { $0.swapChannels = on } }

    /// Chooses the physical channels (1-based) a speaker's left and right play on; nil = the device's own pair.
    /// A speaker with a role plays one signal, so it usually gets the same channel for both.
    public func setPhysicalChannels(_ uid: String, left: Int?, right: Int?) {
        let count = device(uid)?.outputChannels ?? 2
        let ok: (Int?) -> Int? = { c in c.flatMap { (1...max(1, count)).contains($0) ? $0 : nil } }
        edit(uid) { $0.leftChannel = ok(left); $0.rightChannel = ok(right) }
    }

    /// Back to the device's own channels, not swapped.
    public func resetChannels(_ uid: String) {
        edit(uid) { $0.swapChannels = false; $0.leftChannel = nil; $0.rightChannel = nil }
    }

    /// Starts a channel test: for one speaker, a tone on its left then right channel; with no speaker, one tone per
    /// role of the layout. Returns a message when it can't run.
    @discardableResult public func startChannelTest(_ uid: String? = nil) -> String? {
        guard canProcess else { return "The channel test needs the System Audio Recording permission." }
        if let f = fallback { return f.message }
        var steps: [ChannelTest.Step] = []
        if let uid {
            guard isConnected(uid) else { return "\(name(uid)) isn't connected." }
            steps = [ChannelTest.Step(uid: uid, side: .left, label: "Left"), ChannelTest.Step(uid: uid, side: .right, label: "Right")]
        } else {
            let roles = effectiveRoles
            for r in settings.layout.roles {
                if let u = roles.first(where: { $0.value == r })?.key { steps.append(ChannelTest.Step(uid: u, side: .both, label: r.title)) }
            }
            if steps.isEmpty { return "Choose a Front Left and a Front Right speaker first." }
        }
        channelTest = ChannelTest(steps: steps)
        applyRouting()
        if fallback != nil { channelTest = nil; return fallback?.message }
        testTimer?.invalidate()
        testTimer = Timer.scheduledTimer(withTimeInterval: Self.channelTestStepSeconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.advanceChannelTest() }
        }
        return nil
    }

    /// The next step of the test (the timer calls this; tests call it directly).
    public func advanceChannelTest() {
        guard var t = channelTest else { return }
        t.index += 1
        if t.index >= t.steps.count { stopChannelTest(); return }
        channelTest = t
        applyRouting()
    }

    public func stopChannelTest() {
        testTimer?.invalidate(); testTimer = nil
        guard channelTest != nil else { return }
        channelTest = nil
        applyRouting()
    }

    // MARK: B-24 fallback

    /// The output (if any) whose format the engine can't take (e.g. Bluetooth call mode at 16 kHz).
    func unsupportedOutput(_ active: [String]) -> String? {
        active.first { uid in device(uid).map { !Self.engineRates.contains($0.sampleRate) } ?? false }
    }

    /// Outputs and their rates, to notice when something changes after a fallback.
    func outputSignature() -> String {
        outputs.map { "\($0.uid)@\(Int($0.sampleRate))" }.sorted().joined(separator: ",")
    }

    /// Stops processing and plays the normal way; settings are kept for when processing comes back.
    func fallBack(_ f: ProcessingFallback) {
        engine.apply(nil)
        testTimer?.invalidate(); testTimer = nil
        channelTest = nil
        fallback = f
        fallbackSignature = outputSignature()
        problem = f.message
    }

    /// "Retry": tries processing again now.
    public func retryProcessing() {
        fallback = nil
        problem = nil
        engine.apply(nil)
        applyRouting()
    }

    /// Checks the running engine; falls back when it stopped or gets no sound (the health timer calls this).
    public func checkEngineHealth() {
        guard mode == .engine, engine.isRunning else { return }
        switch engine.health() {
        case .ok: return
        case .stopped(let why): fallBack(.stopped(why))
        case .noAudio: fallBack(.noAudio)
        }
        applyRouting()
    }

    func updateHealthTimer() {
        if engine.isRunning {
            guard healthTimer == nil else { return }
            healthTimer = Timer.scheduledTimer(withTimeInterval: Self.healthCheckSeconds, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkEngineHealth() }
            }
        } else {
            healthTimer?.invalidate(); healthTimer = nil
        }
    }

    /// Shown while processing waits (B-24).
    public var waitingForSupportedAudio: Bool { fallback != nil }

    // MARK: B-25 automatic alignment

    /// Delays that line up the group's speakers by their reported latency, or why that is off.
    public func alignment(_ active: [String]) -> Alignment {
        guard settings.autoAlign, active.count > 1 else { return Alignment() }
        let devs = active.compactMap(device)
        if let unknown = devs.first(where: { !$0.latencyKnown }) {
            return Alignment(note: "Automatic compensation is off: \(name(unknown.uid)) doesn't report its delay. Set delays by hand.")
        }
        guard let slow = devs.max(by: { $0.outputLatencySeconds < $1.outputLatencySeconds }),
              let fast = devs.min(by: { $0.outputLatencySeconds < $1.outputLatencySeconds }) else { return Alignment() }
        let gap = slow.outputLatencySeconds - fast.outputLatencySeconds
        let limit = slow.transport == .airPlay ? Self.airPlayAlignmentLimitSeconds : Self.alignmentLimitSeconds
        if gap > limit {
            return Alignment(note: "Automatic compensation is off: \(name(slow.uid)) plays more than \(limit == 1 ? "1 second" : String(format: "%.1f seconds", limit)) after the others. Set delays by hand.")
        }
        var a = Alignment()
        for d in devs { a.delays[d.uid] = (slow.outputLatencySeconds - d.outputLatencySeconds) * 1000 }
        return a
    }

    /// The automatic delay a speaker gets now, in ms (0 when not lined up).
    public func autoDelay(_ uid: String) -> Double {
        guard mode == .engine else { return 0 }
        return alignment(activeGroup).delays[uid] ?? 0
    }

    /// Why automatic compensation is off for the current group (nil when it works or isn't used).
    public var alignmentNote: String? {
        guard canProcess else { return nil }
        return alignment(activeGroup).note
    }
}

extension ProcessingFallback {
    /// The message the panel shows (B-24).
    @MainActor public func text(_ model: SoundModel) -> String {
        switch self {
        case .stopped(let why): return "Audio processing stopped: \(why) Playback went back to normal; your settings are kept."
        case .couldNotStart(let why): return "Audio processing couldn't start: \(why) Playback stays normal; your settings are kept."
        case .noAudio: return "Audio processing got no sound from apps, so playback went back to normal. Your settings are kept."
        case .unsupported(let uid):
            let rate = model.lastSampleRate(uid).map { String(format: "%g kHz", $0 / 1000) } ?? "this format"
            return "\(model.name(uid)) plays at \(rate), which audio processing can't use. Use a stereo output at 44.1 or 48 kHz. Playback stays normal meanwhile."
        }
    }

    /// Plain message without names (for logs and `problem`).
    public var message: String {
        switch self {
        case .stopped(let why): return "Audio processing stopped: \(why)"
        case .couldNotStart(let why): return "Audio processing couldn't start: \(why)"
        case .noAudio: return "Audio processing got no sound from apps."
        case .unsupported: return "An output uses a format audio processing can't use (it needs 44.1 kHz or more)."
        }
    }
}
