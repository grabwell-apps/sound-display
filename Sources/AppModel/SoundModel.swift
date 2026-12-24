import Foundation
import Combine
import SoundCore

/// One app in the per-app list.
public struct AppAudio: Identifiable, Equatable {
    public var id: String { bundleID }
    public var bundleID: String
    public var name: String
    public var pids: [Int32]
    public var isPlaying: Bool
    public var settings: AppSettings
}

/// Sound state and commands, shared by the panel, keys, presets, the command line and automation.
@MainActor
public final class SoundModel: ObservableObject {
    public enum Mode: String, Equatable { case direct, multiOutput, engine }

    public let system: AudioSystem
    public let engine: SoundEngine
    /// The running engine's plug-ins (D-11…D-13); a fake in tests.
    public let units: AudioUnitHost?
    let resolver: AppResolver
    let store: SettingsStore<SoundSettings>
    let permission: () -> AudioCapturePermission.State
    let ownBundleID: String

    @Published public private(set) var devices: [AudioDevice] = []
    @Published public private(set) var apps: [AppAudio] = []
    @Published public private(set) var ignoredApps: [AppAudio] = []
    @Published public private(set) var mode: Mode = .direct
    @Published public internal(set) var problem: String?
    /// A short message after Device Guard puts something back (the panel shows it, then clears it).
    @Published public var notice: String?
    @Published public var settings: SoundSettings { didSet { if settings != oldValue { store.save(settings) } } }

    /// Called after any change the user didn't make here (for presets' "current" mark, HUD, etc.).
    public var onUpdate: (() -> Void)?

    /// Processing went back to normal playback (B-24); nil while it's fine or not needed.
    @Published public internal(set) var fallback: ProcessingFallback?
    /// The channel test running now (B-23).
    @Published public internal(set) var channelTest: ChannelTest?
    /// macOS's alert volume as last read (B-20).
    @Published public internal(set) var alertVolume: Float?
    /// The alert output this app last set (B-20), to tell its own changes from someone else's.
    var expectedAlert: String?
    /// Output rates when processing fell back; a change triggers a new try (B-24).
    var fallbackSignature = ""
    var healthTimer: Timer?
    var testTimer: Timer?

    /// macOS's AirPlay output when it was chosen outside the app (L-10); see `airPlaySuggestion`.
    var systemAirPlay: String?
    /// The AirPlay suggestion was dismissed for this output (until the app quits).
    var airPlaySuggestionDismissed: String?
    private var expectedOutput: String?
    private var expectedInput: String?
    private var expectedVolumes: [String: Float] = [:]
    private var multiMembers: [String] = []
    private var applying = false
    public let multiUID = ourDevicePrefix + "multi"

    public init(system: AudioSystem, engine: SoundEngine, resolver: AppResolver, defaults: UserDefaults = .standard,
                permission: @escaping () -> AudioCapturePermission.State = { AudioCapturePermission.state },
                ownBundleID: String = Bundle.main.bundleIdentifier ?? "", units: AudioUnitHost? = nil) {
        self.system = system
        self.engine = engine
        self.units = units ?? (engine as? AudioUnitHost)
        self.resolver = resolver
        self.store = SettingsStore(defaults: defaults, key: "Sound", keepUnreadable: true)
        self.permission = permission
        self.ownBundleID = ownBundleID
        self.settings = store.load(SoundSettings())
        // A crash can leave our group devices behind; remove them (the Mac's default goes back to a real speaker).
        for uid in system.ourLeftoverDevices() { system.destroyDevice(uid: uid) }
        devices = system.devices().filter { !$0.isOurs }
        rememberDevices()
        alertVolume = system.alertVolume()
        if settings.group.filter(isConnected).isEmpty, let d = system.defaultDevice(.output), isConnected(d) { settings.group = [d] }
        expectedInput = system.defaultDevice(.input)
        for d in devices { if let v = d.volume { expectedVolumes[d.uid] = v } }
        system.onChange = { [weak self] in self?.refresh() }
        refreshApps()
        applyRouting()
    }

    /// Stops the engine and leaves the Mac on one real speaker (on quit).
    public func shutdown() {
        testTimer?.invalidate(); healthTimer?.invalidate()
        channelTest = nil
        engine.apply(nil)
        let target = activeGroup.first(where: { $0 != multiUID })
        if let target { system.setDefaultDevice(.output, uid: target); if settings.alertsFollowOutput { system.setDefaultDevice(.systemOutput, uid: target) } }
        system.destroyDevice(uid: multiUID)
    }

    // MARK: Lists

    public func device(_ uid: String) -> AudioDevice? { devices.first { $0.uid == uid } }
    public func isConnected(_ uid: String) -> Bool { devices.contains { $0.uid == uid } }
    public var outputs: [AudioDevice] { devices.filter(\.hasOutput) }
    public var inputs: [AudioDevice] { devices.filter(\.hasInput) }
    /// Hidden outputs still show while an app plays on them on its own (L-11).
    public var visibleOutputs: [AudioDevice] { ordered(outputs.filter { !(settings.devices[$0.uid]?.hidden ?? false) || carriesAppAudio($0.uid) }) }
    public var visibleInputs: [AudioDevice] { ordered(inputs.filter { !(settings.devices[$0.uid]?.hidden ?? false) }) }

    func ordered(_ list: [AudioDevice]) -> [AudioDevice] {
        list.sorted { a, b in
            let ia = settings.order.firstIndex(of: a.uid) ?? .max, ib = settings.order.firstIndex(of: b.uid) ?? .max
            return ia != ib ? ia < ib : name(a.uid).localizedCaseInsensitiveCompare(name(b.uid)) == .orderedAscending
        }
    }

    public enum Move { case top, up, down }
    /// Moves a device in its list (outputs and inputs keep separate orders through the shared list).
    public func move(_ uid: String, _ where: Move, among list: [AudioDevice]) {
        var ids = list.map(\.uid)
        guard let i = ids.firstIndex(of: uid) else { return }
        ids.remove(at: i)
        switch `where` {
        case .top: ids.insert(uid, at: 0)
        case .up: ids.insert(uid, at: max(0, i - 1))
        case .down: ids.insert(uid, at: min(ids.count, i + 1))
        }
        settings.order = ids + settings.order.filter { !ids.contains($0) }
    }
    public var hiddenDevices: [AudioDevice] { devices.filter { (settings.devices[$0.uid]?.hidden ?? false) && !carriesAppAudio($0.uid) } }
    /// Group members that are connected now, in order.
    public var activeGroup: [String] { settings.group.filter(isConnected) }
    public var defaultInput: String? { system.defaultDevice(.input) }

    public func name(_ uid: String) -> String {
        if let n = settings.devices[uid]?.name { return n }
        // macOS's AirPlay device is named "AirPlay"; the receiver it plays to says more.
        if let d = device(uid), d.transport == .airPlay, let src = d.dataSource, !src.isEmpty { return src }
        return device(uid)?.name ?? settings.knownNames[uid] ?? settings.knownDevices[uid]?.name ?? uid
    }

    // MARK: Sources (AirPlay receivers, L-01…L-05)

    public func sources(_ uid: String) -> [DataSource] { system.dataSources(uid: uid) }

    /// Plays to another source of the device (another AirPlay receiver). macOS asks for an Apple TV's code itself.
    public func selectSource(_ uid: String, _ id: UInt32) {
        guard system.setDataSource(uid: uid, id: id) else { notice = "\(name(uid)) couldn't switch."; return }
        applyRouting()
    }

    public func deviceSettings(_ uid: String) -> DeviceSettings { settings.devices[uid] ?? DeviceSettings() }
    public func edit(_ uid: String, _ change: (inout DeviceSettings) -> Void) {
        var d = deviceSettings(uid); change(&d); settings.devices[uid] = d
        applyRouting()
    }
    public func editApp(_ bundleID: String, _ change: (inout AppSettings) -> Void) {
        var a = settings.apps[bundleID] ?? AppSettings(); change(&a); settings.apps[bundleID] = a
        refreshApps(); applyRouting()
    }

    // MARK: Choosing speakers

    public func isSelected(_ uid: String) -> Bool { activeGroup.contains(uid) }

    /// Adds or removes a speaker from the group. At least one stays selected.
    public func toggle(_ uid: String) {
        guard isConnected(uid) else { return }
        if isSelected(uid) {
            guard activeGroup.count > 1 else { return }
            settings.group.removeAll { $0 == uid }
        } else {
            settings.group.append(uid)
        }
        applyRouting()
    }

    /// Plays only on this speaker.
    public func selectOnly(_ uid: String) {
        guard isConnected(uid) else { return }
        settings.group = [uid]
        applyRouting()
    }

    public func setGroup(_ uids: [String]) {
        let connected = uids.filter(isConnected)
        guard !connected.isEmpty else { return }
        settings.group = uids
        applyRouting()
    }

    // MARK: Volume

    /// 0…1, or nil when the speaker's volume can't be changed (no control of its own and no engine).
    public func volume(_ uid: String) -> Float? {
        guard let d = device(uid) else { return nil }
        if let v = d.volume { return v }
        return canUseEngine ? deviceSettings(uid).softVolume : nil
    }

    public func isMuted(_ uid: String) -> Bool {
        guard let d = device(uid) else { return false }
        if let m = d.muted { return m }
        return deviceSettings(uid).softMuted
    }

    public func setVolume(_ uid: String, _ value: Float) {
        let v = max(0, min(1, value))
        guard let d = device(uid) else { return }
        if d.volume != nil {
            expectedVolumes[uid] = v
            system.setVolume(uid: uid, scope: .output, v)
            if v > 0, d.muted == true { system.setMute(uid: uid, scope: .output, false) }
            if let i = devices.firstIndex(where: { $0.uid == uid }) { devices[i].volume = v; if v > 0 { devices[i].muted = devices[i].muted.map { _ in false } } }
        } else if canUseEngine {
            edit(uid) { $0.softVolume = v; if v > 0 { $0.softMuted = false } }
        }
        settings.devices[uid, default: DeviceSettings()].lastVolume = v
    }

    public func setMuted(_ uid: String, _ muted: Bool) {
        guard let d = device(uid) else { return }
        if d.muted != nil {
            system.setMute(uid: uid, scope: .output, muted)
            if let i = devices.firstIndex(where: { $0.uid == uid }) { devices[i].muted = muted }
        } else if canUseEngine { edit(uid) { $0.softMuted = muted } }
    }

    /// The group's volume: the average of its members.
    public var masterVolume: Float {
        let vs = activeGroup.compactMap(volume)
        return vs.isEmpty ? 0 : vs.reduce(0, +) / Float(vs.count)
    }

    /// Moves every member by the same amount, keeping their differences.
    public func setMasterVolume(_ value: Float) {
        let target = max(0, min(1, value))
        let delta = target - masterVolume
        let members = activeGroup.filter { volume($0) != nil }
        for uid in members {
            let v = volume(uid) ?? 0
            setVolume(uid, target == 0 ? 0 : target == 1 ? 1 : v + delta)
        }
        if target > 0, masterMuted { setMasterMuted(false) }
    }

    public func step(_ uid: String? = nil) -> Float {
        Float(uid.flatMap { deviceSettings($0).step } ?? settings.step)
    }

    public func nudgeMaster(up: Bool, fine: Bool = false) {
        let s = step() / (fine ? 4 : 1)
        setMasterVolume(masterVolume + (up ? s : -s))
    }

    public var masterMuted: Bool { let g = activeGroup; return !g.isEmpty && g.allSatisfy(isMuted) }

    public func setMasterMuted(_ muted: Bool) {
        for uid in activeGroup { setMuted(uid, muted) }
        settings.masterMuted = muted
    }

    // MARK: Effects

    public enum EffectTarget: Hashable, Sendable { case output(String), app(String) }

    public func effects(_ t: EffectTarget) -> EffectChain {
        switch t {
        case .output(let uid): return deviceSettings(uid).effects
        case .app(let id): return settings.apps[id]?.effects ?? EffectChain()
        }
    }

    public func setEffects(_ t: EffectTarget, _ chain: EffectChain) {
        switch t {
        case .output(let uid): edit(uid) { $0.effects = chain }
        case .app(let id): editApp(id) { $0.effects = chain }
        }
    }

    public func targetName(_ t: EffectTarget) -> String {
        switch t {
        case .output(let uid): return name(uid)
        case .app(let id): return apps.first { $0.bundleID == id }?.name ?? id
        }
    }

    // MARK: Apps

    public func setAppVolume(_ id: String, _ v: Float) { editApp(id) { $0.volume = max(0, min(1, v)); if v > 0 { $0.muted = false } } }
    public func setAppBoost(_ id: String, _ on: Bool) { editApp(id) { $0.boost = on } }
    public func setAppMuted(_ id: String, _ m: Bool) { editApp(id) { $0.muted = m } }
    /// nil = follow the group.
    public func setAppRoute(_ id: String, _ uid: String?) { editApp(id) { $0.route = uid } }
    public func setIgnored(_ id: String, _ ignored: Bool) { editApp(id) { $0.ignored = ignored } }
    /// Puts an app back to normal (100%, no boost, follows the group, no effects).
    public func resetApp(_ id: String) { editApp(id) { let ign = $0.ignored; $0 = AppSettings(); $0.ignored = ign } }
    public func resetAllApps() { for k in settings.apps.keys { resetApp(k) } }

    /// The app making sound most recently (first playing one in the list).
    public var playingApp: AppAudio? { apps.first(where: \.isPlaying) }

    private func refreshApps() {
        var byApp: [String: AppAudio] = [:]
        for p in system.audioProcesses() where p.pid != getpid() {
            guard let app = resolver.app(for: p), app.bundleID != ownBundleID else { continue }
            var a = byApp[app.bundleID] ?? AppAudio(bundleID: app.bundleID, name: app.name, pids: [], isPlaying: false,
                                                     settings: settings.apps[app.bundleID] ?? AppSettings())
            a.pids.append(p.pid)
            a.isPlaying = a.isPlaying || p.isPlaying
            byApp[app.bundleID] = a
        }
        let all = byApp.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let shown = all.filter { $0.isPlaying || $0.settings.isCustom || settings.keepIdleApps }
        let newApps = shown.filter { !$0.settings.ignored }
        let newIgnored = all.filter(\.settings.ignored)
        if newApps != apps { apps = newApps }
        if newIgnored != ignoredApps { ignoredApps = newIgnored }
    }

    // MARK: Inputs

    public func selectInput(_ uid: String) {
        expectedInput = uid
        chosenInput = uid
        system.setDefaultDevice(.input, uid: uid)
    }

    /// The microphone last chosen in this app (panel, menu, keys, presets, command line).
    public private(set) var chosenInput: String?

    /// "Next input device" / "Previous input device" (E-08): steps macOS's input through the inputs listed in the
    /// panel (hidden ones and the app's own virtual inputs left out), wrapping around. With "Keep headphones in high
    /// quality" on, Bluetooth microphones are skipped (that setting would switch straight back). Returns the new input.
    @discardableResult public func stepInput(forward: Bool) -> String? {
        guard let next = peekStepInput(forward: forward) else { return nil }
        selectInput(next)
        return next
    }

    /// Where `stepInput` would go, without switching.
    public func peekStepInput(forward: Bool) -> String? {
        let list = visibleInputs.filter { !(settings.keepHeadphonesHQ && $0.transport == .bluetooth) }.map(\.uid)
        guard !list.isEmpty else { return nil }
        if let cur = defaultInput, let i = list.firstIndex(of: cur) {
            return list[((i + (forward ? 1 : -1)) % list.count + list.count) % list.count]
        }
        return forward ? list[0] : list[list.count - 1]
    }

    /// The microphone Audio Guard keeps while "Lock microphone" is on (G-03): the first connected one in the
    /// microphone priority list, else the one last chosen here.
    public var lockedInput: String? {
        let g = settings.guardSettings
        guard g.lockInput else { return nil }
        if let best = g.inputPriority.first(where: isConnected) { return best }
        return chosenInput ?? expectedInput
    }

    /// G-06: the locked microphone is a Bluetooth headset's, and "Keep headphones in high quality" (I-04) switches
    /// away from it. Returns that microphone; nil when there's no conflict.
    public var bluetoothLockConflict: String? {
        guard settings.keepHeadphonesHQ, let uid = lockedInput,
              (device(uid)?.transport ?? settings.knownDevices[uid]?.transport) == .bluetooth else { return nil }
        return uid
    }

    /// Ends the G-06 conflict by turning "Keep headphones in high quality" off and going back to the locked microphone.
    public func resolveBluetoothLockConflict() {
        let uid = bluetoothLockConflict
        settings.keepHeadphonesHQ = false
        if let uid, isConnected(uid) { selectInput(uid) }
    }

    /// The conflict message was shown for this microphone (shown once per conflict).
    private var conflictNoticeFor: String?

    static let conflictText = "Lock microphone can't keep a Bluetooth headset microphone while “Keep headphones in high quality” is on. Turn that off in Settings › Sound to keep it."
    public func inputVolume(_ uid: String) -> Float? { device(uid)?.inputVolume }
    public func setInputVolume(_ uid: String, _ v: Float) { system.setVolume(uid: uid, scope: .input, v) }
    public func inputMuted(_ uid: String) -> Bool { device(uid)?.inputMuted ?? false }
    public func setInputMuted(_ uid: String, _ m: Bool) { system.setMute(uid: uid, scope: .input, m) }

    // MARK: Bluetooth

    /// Bluetooth speakers in the group that dropped to call quality (mono, 16 kHz or less) because their microphone is in use.
    public var callModeOutputs: [String] {
        activeGroup.filter { uid in device(uid).map { $0.transport == .bluetooth && $0.sampleRate > 0 && $0.sampleRate <= 16_000 } ?? false }
    }

    /// Switches the microphone once to a non-Bluetooth one, which brings the headphones back to stereo.
    /// Returns false when there is no other microphone.
    @discardableResult public func fixCallMode() -> Bool {
        guard let other = inputs.first(where: { $0.transport != .bluetooth }) else { return false }
        selectInput(other.uid)
        return true
    }

    /// Rebuilds the engine (Bluetooth timing can drift after pauses, reconnects or long playback).
    public func resync() {
        engine.apply(nil)
        applyRouting()
    }

    // MARK: Following changes

    private var canUseEngine: Bool { permission() == .granted }
    /// True when the System Audio Recording permission is granted (per-app sound, effects, delays…).
    public var canProcess: Bool { canUseEngine }

    func refresh() {
        guard !applying else { return }
        let before = Set(devices.map(\.uid))
        devices = system.devices().filter { !$0.isOurs }
        for d in devices where settings.knownNames[d.uid] != d.name { settings.knownNames[d.uid] = d.name }
        rememberDevices()
        let now = Set(devices.map(\.uid))
        let arrived = now.subtracting(before)
        refreshApps()
        var reroute = false

        // Processing fell back (B-24): try again once the outputs or their formats change.
        if fallback != nil, outputSignature() != fallbackSignature {
            fallback = nil
            reroute = true
        }
        // …and fall back when a playing output changes to a format the engine can't use.
        if mode == .engine, unsupportedOutput(activeGroup) != nil { reroute = true }
        // An output in the running engine went away (a member, or a prepared output outside the group, D-10).
        if mode == .engine, !before.subtracting(now).isEmpty { reroute = true }
        followAlertOutput(arrived: arrived)

        // Device Guard: a higher-priority speaker arrived.
        let g = settings.guardSettings
        if g.lockOutput, let best = g.priority.first(where: isConnected),
           !activeGroup.contains(best), let bestRank = g.priority.firstIndex(of: best),
           activeGroup.allSatisfy({ (g.priority.firstIndex(of: $0) ?? .max) > bestRank }), arrived.contains(best) || activeGroup.isEmpty {
            settings.group = [best]; reroute = true
            say("Switched to \(name(best)) (Device Guard)")
        }

        // The whole group went away (e.g. headphones disconnected): go back to the group before them.
        if activeGroup.isEmpty {
            if !settings.previousGroup.filter(isConnected).isEmpty {
                settings.group = settings.previousGroup; settings.previousGroup = []
            } else if g.lockOutput, let best = g.priority.first(where: isConnected) {
                settings.group = [best]
            } else if let d = system.defaultDevice(.output), isConnected(d), d != multiUID {
                settings.group = [d]
                if device(d)?.transport == .airPlay { systemAirPlay = d }   // L-10
            }
            reroute = true
        } else if arrived.contains(where: { settings.group.contains($0) }) {
            reroute = true   // a member came back: it rejoins
        }

        // The default speaker changed outside this app (Control Center, System Settings, a newly connected headset).
        if !reroute, let current = system.defaultDevice(.output), current != expectedOutput, current != multiUID, isConnected(current) {
            if g.lockOutput {
                reroute = true
                say("Kept sound on \(name(activeGroup.first ?? current)) (Device Guard)")
            } else if settings.group.contains(current) {
                reroute = true
            } else {
                settings.previousGroup = settings.group
                settings.group = [current]
                reroute = true
                // L-10: macOS itself now plays to AirPlay (picked in Control Center): suggest the app's group instead.
                if device(current)?.transport == .airPlay { systemAirPlay = current }
            }
        }

        // Keep Bluetooth headphones in stereo: a Bluetooth microphone would drop them to call quality.
        if settings.keepHeadphonesHQ, let current = system.defaultDevice(.input), device(current)?.transport == .bluetooth,
           let builtIn = inputs.first(where: { $0.transport != .bluetooth && $0.transport != .continuity }) {
            expectedInput = builtIn.uid
            system.setDefaultDevice(.input, uid: builtIn.uid)
            // G-06: this works against Lock microphone on that Bluetooth mic; say so once.
            if let c = bluetoothLockConflict, c == current, conflictNoticeFor != c {
                conflictNoticeFor = c
                notice = Self.conflictText
            }
        }
        if bluetoothLockConflict == nil { conflictNoticeFor = nil }

        // Microphone.
        if let current = system.defaultDevice(.input), current != expectedInput {
            if g.lockInput, let want = expectedInput, isConnected(want) {
                system.setDefaultDevice(.input, uid: want)
                say("Kept the microphone on \(name(want)) (Device Guard)")
            } else if g.lockInput, let best = g.inputPriority.first(where: isConnected), best != current {
                expectedInput = best
                system.setDefaultDevice(.input, uid: best)
            } else {
                expectedInput = current
            }
        }

        // Volume changed by another app.
        for d in devices {
            guard let v = d.volume else { continue }
            if let want = expectedVolumes[d.uid], abs(want - v) > 0.01, g.lockVolume, activeGroup.contains(d.uid) {
                system.setVolume(uid: d.uid, scope: .output, want)
                say("Kept the volume of \(name(d.uid)) (Device Guard)")
            } else {
                expectedVolumes[d.uid] = v
                if activeGroup.contains(d.uid) { settings.devices[d.uid, default: DeviceSettings()].lastVolume = v }
            }
        }
        if reroute || appsNeedReroute() { applyRouting() }
        onUpdate?()
    }

    private func say(_ s: String) { if settings.guardSettings.showNotice { notice = s } }

    private var lastPlanApps: [String: [Int32]] = [:]
    private func appsNeedReroute() -> Bool { customApps().reduce(into: [:]) { $0[$1.bundleID] = $1.pids.sorted() } != lastPlanApps }

    private func customApps() -> [AppAudio] { apps.filter { $0.settings.isCustom } }

    private func needsProcessing(_ uid: String) -> Bool {
        let s = deviceSettings(uid)
        let soft = device(uid)?.volume == nil && (s.softVolume != 1 || s.softMuted)
        return s.delayMs != 0 || s.balance != 0 || s.role != 0 || !s.effects.isEmpty || soft || s.hasChannelChanges
    }

    /// Picks how sound gets to the chosen speakers, and makes it so:
    /// one speaker → the Mac's default output; several → a combined device; anything that needs mixing
    /// (per-app sound, effects, delays, balance, pairs, software volume) → the engine.
    /// Builds the engine again from scratch (after the set of processes it must leave out changed).
    public func rebuildEngine() {
        guard engine.isRunning else { return }
        engine.apply(nil)
        applyRouting()
    }

    public func applyRouting() {
        applying = true
        defer { applying = false }
        let active = activeGroup
        // L-10: the suggestion only stands while macOS's AirPlay choice plays alone.
        if let a = systemAirPlay, active != [a] { systemAirPlay = nil }
        guard !active.isEmpty else { return }
        let custom = customApps()
        lastPlanApps = custom.reduce(into: [:]) { $0[$1.bundleID] = $1.pids.sorted() }
        let needsEngine = canUseEngine && ((active.count > 1 && settings.autoAlign) || !custom.isEmpty
                                           || active.contains(where: needsProcessing) || channelTest != nil
                                           || !preparedOutputs.isEmpty)
        if !needsEngine { fallback = nil }
        // B-24: an output in a format the engine can't use sends playback the normal way until it changes.
        if needsEngine, fallback == nil, let bad = unsupportedOutput(active) { fallBack(.unsupported(bad)) }
        if needsEngine, fallback == nil {
            let plan = makePlan(active: active, apps: custom)
            engine.apply(plan)
            if engine.isRunning {
                if !multiMembers.isEmpty { system.destroyDevice(uid: multiUID); multiMembers = [] }
                setDefaultOutput(plan.clock)
                mode = .engine
                problem = nil
                updateHealthTimer()
                return
            }
            fallBack(.couldNotStart(engine.problem ?? "The sound engine didn't start."))
        } else {
            engine.apply(nil)
            problem = fallback?.message
        }
        updateHealthTimer()
        if active.count == 1 {
            if !multiMembers.isEmpty { system.destroyDevice(uid: multiUID); multiMembers = [] }
            setDefaultOutput(active[0])
            mode = .direct
        } else {
            let clock = clockDevice(active)
            if multiMembers != active {
                system.createMultiOutput(name: "Grabwell Speakers", uid: multiUID, members: active, clock: clock)
                multiMembers = active
            }
            setDefaultOutput(multiUID)
            mode = .multiOutput
        }
    }

    private func setDefaultOutput(_ uid: String) {
        expectedOutput = uid
        if system.defaultDevice(.output) != uid { system.setDefaultDevice(.output, uid: uid) }
        if settings.alertsFollowOutput, system.defaultDevice(.systemOutput) != uid, uid != multiUID {
            system.setDefaultDevice(.systemOutput, uid: uid)
        } else if !settings.alertsFollowOutput, let a = settings.alertOutput, isConnected(a), system.defaultDevice(.systemOutput) != a {
            expectedAlert = a
            system.setDefaultDevice(.systemOutput, uid: a)
        }
    }

    /// The speaker whose clock the others follow: a wired one if possible (Bluetooth clocks wander).
    func clockDevice(_ active: [String]) -> String {
        active.first { device($0)?.transport != .bluetooth && device($0)?.transport != .airPlay } ?? active[0]
    }

    /// Longest delay the engine applies (AirPlay plays about 2 s late; the manual slider stays at 0–500 ms).
    public static let maxDelayMs = 2500.0

    func makePlan(active: [String], apps custom: [AppAudio]) -> EnginePlan {
        var outputs = active
        for a in custom { if let r = a.settings.route, isConnected(r), !outputs.contains(r) { outputs.append(r) } }
        let test = channelTest?.current
        if let t = test, isConnected(t.uid), !outputs.contains(t.uid) { outputs.append(t.uid) }
        // D-10: prepared outputs stay in the engine even outside the group (silent until they join or an app plays there).
        for uid in preparedOutputs where !outputs.contains(uid) { outputs.append(uid) }
        // B-25: speakers that play the same sound (the group) wait for the slowest; manual delay adds on top.
        let auto = alignment(active).delays
        let roles = effectiveRoles
        let planOutputs = outputs.map { uid -> EnginePlan.Output in
            let s = deviceSettings(uid)
            let hw = device(uid)?.volume != nil
            return EnginePlan.Output(uid: uid, gain: hw ? 1 : s.softVolume, muted: hw ? false : s.softMuted,
                                     role: roles[uid]?.rawValue ?? 0, balance: Float(s.balance),
                                     delayMs: max(0, min(Self.maxDelayMs, s.delayMs + (auto[uid] ?? 0))), effects: s.effects,
                                     swap: s.swapChannels, leftChannel: s.leftChannel, rightChannel: s.rightChannel)
        }
        var sources = [EnginePlan.Source(key: "everything", pids: [], routes: active)]
        for a in custom {
            let s = a.settings
            let routes = s.route.flatMap { isConnected($0) ? [$0] : nil } ?? active
            sources.append(EnginePlan.Source(key: a.bundleID, pids: a.pids, gain: s.volume * (s.boost ? 2 : 1), muted: s.muted,
                                             limit: s.boost, routes: routes, effects: s.effects))
        }
        return EnginePlan(sources: sources, outputs: planOutputs, clock: clockDevice(active),
                          testTone: test.map { EnginePlan.TestTone(uid: $0.uid, side: $0.side) })
    }
}
