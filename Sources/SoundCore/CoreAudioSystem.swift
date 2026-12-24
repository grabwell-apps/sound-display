import CoreAudio
import AudioToolbox
import Foundation

/// The Mac's real sound system.
public final class CoreAudioSystem: AudioSystem {
    public var onChange: (() -> Void)?
    private var systemListeners: [PropertyListener] = []
    private var deviceListeners: [AudioObjectID: [PropertyListener]] = [:]
    private var processListeners: [AudioObjectID: [PropertyListener]] = [:]
    private var pending = false
    private var playingTimer: Timer?
    private var lastPlaying: Set<String> = []

    public init() {
        let sys = CA.system
        for sel in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice,
                    kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice] {
            systemListeners.append(PropertyListener(sys, CA.addr(sel)) { [weak self] in
                if sel == kAudioHardwarePropertyDevices { self?.watchDevices() }
                self?.changed()
            })
        }
        systemListeners.append(PropertyListener(sys, CA.addr(kAudioHardwarePropertyProcessObjectList)) { [weak self] in
            self?.watchProcesses(); self?.changed()
        })
        watchDevices()
        watchProcesses()
        // macOS 27 doesn't report when an app starts or stops playing (the "is running" listeners never fire; seen
        // 20 Dec 2026), so check once a second and announce a change only when the set of playing apps differs.
        lastPlaying = playingSignature()
        playingTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = self.playingSignature()
            if now != self.lastPlaying { self.lastPlaying = now; self.changed() }
        }
    }

    deinit { playingTimer?.invalidate() }

    private func playingSignature() -> Set<String> {
        Set(CA.array(CA.system, CA.addr(kAudioHardwarePropertyProcessObjectList), AudioObjectID.self).compactMap { obj in
            let out = CA.get(obj, CA.addr(kAudioProcessPropertyIsRunningOutput), UInt32(0)) != 0
            let inp = CA.get(obj, CA.addr(kAudioProcessPropertyIsRunningInput), UInt32(0)) != 0
            return out || inp ? "\(obj):\(out):\(inp)" : nil
        })
    }

    /// Apps starting or stopping sound change the per-app list.
    private func watchProcesses() {
        let ids = Set(CA.array(CA.system, CA.addr(kAudioHardwarePropertyProcessObjectList), AudioObjectID.self))
        for gone in processListeners.keys where !ids.contains(gone) { processListeners[gone] = nil }
        for id in ids where processListeners[id] == nil {
            processListeners[id] = [kAudioProcessPropertyIsRunningOutput, kAudioProcessPropertyIsRunningInput].map {
                PropertyListener(id, CA.addr($0)) { [weak self] in self?.changed() }
            }
        }
    }

    private func changed() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            self?.pending = false
            self?.onChange?()
        }
    }

    private func watchDevices() {
        let ids = Set(CA.array(CA.system, CA.addr(kAudioHardwarePropertyDevices), AudioObjectID.self))
        for gone in deviceListeners.keys where !ids.contains(gone) { deviceListeners[gone] = nil }
        for id in ids where deviceListeners[id] == nil {
            var ls: [PropertyListener] = []
            for scope in [kAudioObjectPropertyScopeOutput, kAudioObjectPropertyScopeInput] {
                for el: UInt32 in [kAudioObjectPropertyElementMain, 1, 2] {
                    for sel in [kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyMute] {
                        let a = CA.addr(sel, scope, el)
                        if CA.has(id, a) { ls.append(PropertyListener(id, a) { [weak self] in self?.changed() }) }
                    }
                }
                for sel in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyDataSource] {
                    let a = CA.addr(sel, scope)
                    if CA.has(id, a) { ls.append(PropertyListener(id, a) { [weak self] in self?.changed() }) }
                }
            }
            ls.append(PropertyListener(id, CA.addr(kAudioDevicePropertyDeviceIsAlive)) { [weak self] in self?.changed() })
            // A changed rate matters for call mode (B-12) and for formats the engine can't use (B-24).
            ls.append(PropertyListener(id, CA.addr(kAudioDevicePropertyNominalSampleRate)) { [weak self] in self?.changed() })
            deviceListeners[id] = ls
        }
    }

    // MARK: Reading

    public func devices() -> [AudioDevice] {
        CA.array(CA.system, CA.addr(kAudioHardwarePropertyDevices), AudioObjectID.self).compactMap(device)
    }

    func device(_ id: AudioObjectID) -> AudioDevice? {
        guard let uid = CA.string(id, CA.addr(kAudioDevicePropertyDeviceUID)) else { return nil }
        let outs = CA.channelCount(id, output: true), ins = CA.channelCount(id, output: false)
        guard outs + ins > 0 else { return nil }
        let name = CA.string(id, CA.addr(kAudioObjectPropertyName)) ?? uid
        let transportCode: UInt32 = CA.get(id, CA.addr(kAudioDevicePropertyTransportType), 0)
        var d = AudioDevice(uid: uid, name: name, objectID: id, transport: Self.transport(transportCode),
                            manufacturer: CA.string(id, CA.addr(kAudioObjectPropertyManufacturer)) ?? "",
                            outputChannels: outs, inputChannels: ins,
                            volume: outs > 0 ? volume(id, .output) : nil, muted: outs > 0 ? mute(id, .output) : nil,
                            inputVolume: ins > 0 ? volume(id, .input) : nil, inputMuted: ins > 0 ? mute(id, .input) : nil,
                            isOurs: uid.hasPrefix(ourDevicePrefix) || uid.hasPrefix("CATap") ,
                            dataSource: dataSourceName(id, output: outs > 0),
                            sampleRate: CA.get(id, CA.addr(kAudioDevicePropertyNominalSampleRate), Float64(48_000)),
                            outputLatencyFrames: outs > 0 ? latency(id) : 0,
                            latencyKnown: outs == 0 || (CA.has(id, CA.addr(kAudioDevicePropertyLatency, kAudioObjectPropertyScopeOutput)) && latency(id) > 0))
        if transportCode == kAudioDeviceTransportTypeAggregate, d.isOurs == false, name.hasPrefix("CADefaultDeviceAggregate") { d.isOurs = true }
        return d
    }

    static func transport(_ t: UInt32) -> Transport {
        switch t {
        case kAudioDeviceTransportTypeBuiltIn: return .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return .bluetooth
        case kAudioDeviceTransportTypeUSB: return .usb
        case kAudioDeviceTransportTypeHDMI: return .hdmi
        case kAudioDeviceTransportTypeDisplayPort: return .displayPort
        case kAudioDeviceTransportTypeThunderbolt: return .thunderbolt
        case kAudioDeviceTransportTypeAirPlay: return .airPlay
        case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate: return .aggregate
        case kAudioDeviceTransportTypeVirtual: return .virtual
        case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless: return .continuity
        default: return .other
        }
    }

    private func scopeValue(_ s: Scope) -> AudioObjectPropertyScope { s == .output ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeInput }

    /// Where a device keeps its volume: one main control, Apple's "virtual main" control, or per channel.
    private enum VolumeControl { case main, virtualMain, channels([UInt32]) }

    private func volumeControl(_ id: AudioObjectID, _ s: Scope) -> VolumeControl? {
        let sc = scopeValue(s)
        if CA.settable(id, CA.addr(kAudioDevicePropertyVolumeScalar, sc)) { return .main }
        if CA.settable(id, CA.addr(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, sc)) { return .virtualMain }
        let chans = (1...UInt32(max(1, min(2, CA.channelCount(id, output: s == .output))))).filter {
            CA.settable(id, CA.addr(kAudioDevicePropertyVolumeScalar, sc, $0))
        }
        return chans.isEmpty ? nil : .channels(chans)
    }

    private func volume(_ id: AudioObjectID, _ s: Scope) -> Float? {
        let sc = scopeValue(s)
        switch volumeControl(id, s) {
        case .main: return CA.get(id, CA.addr(kAudioDevicePropertyVolumeScalar, sc), Float32(0))
        case .virtualMain: return CA.get(id, CA.addr(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, sc), Float32(0))
        case .channels(let cs):
            let v = cs.map { CA.get(id, CA.addr(kAudioDevicePropertyVolumeScalar, sc, $0), Float32(0)) }
            return v.reduce(0, +) / Float(v.count)
        case nil: return nil
        }
    }

    private func mute(_ id: AudioObjectID, _ s: Scope) -> Bool? {
        let a = CA.addr(kAudioDevicePropertyMute, scopeValue(s))
        if CA.has(id, a) { return CA.get(id, a, UInt32(0)) != 0 }
        let a1 = CA.addr(kAudioDevicePropertyMute, scopeValue(s), 1)
        if CA.has(id, a1) { return CA.get(id, a1, UInt32(0)) != 0 }
        return nil
    }

    private func latency(_ id: AudioObjectID) -> Int {
        let sc = kAudioObjectPropertyScopeOutput
        var total = Int(CA.get(id, CA.addr(kAudioDevicePropertyLatency, sc), UInt32(0)))
        total += Int(CA.get(id, CA.addr(kAudioDevicePropertySafetyOffset, sc), UInt32(0)))
        total += Int(CA.get(id, CA.addr(kAudioDevicePropertyBufferFrameSize, sc), UInt32(0)))
        if let stream = CA.array(id, CA.addr(kAudioDevicePropertyStreams, sc), AudioObjectID.self).first {
            total += Int(CA.get(stream, CA.addr(kAudioStreamPropertyLatency), UInt32(0)))
        }
        return total
    }

    private func dataSourceName(_ id: AudioObjectID, output: Bool) -> String? {
        let sc = output ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeInput
        let a = CA.addr(kAudioDevicePropertyDataSource, sc)
        guard CA.has(id, a) else { return nil }
        var source: UInt32 = CA.get(id, a, UInt32(0))
        var name: Unmanaged<CFString>?
        var translation = withUnsafeMutablePointer(to: &source) { src in
            withUnsafeMutablePointer(to: &name) { dst in
                AudioValueTranslation(mInputData: src, mInputDataSize: UInt32(MemoryLayout<UInt32>.size),
                                      mOutputData: dst, mOutputDataSize: UInt32(MemoryLayout<CFString?>.size))
            }
        }
        var na = CA.addr(kAudioDevicePropertyDataSourceNameForIDCFString, sc)
        var size = UInt32(MemoryLayout<AudioValueTranslation>.size)
        guard AudioObjectGetPropertyData(id, &na, 0, nil, &size, &translation) == noErr, let n = name else { return nil }
        return n.takeRetainedValue() as String
    }

    public func dataSources(uid: String) -> [DataSource] {
        let id = CA.device(forUID: uid)
        guard id != kAudioObjectUnknown else { return [] }
        let sc = kAudioObjectPropertyScopeOutput
        let ids = CA.array(id, CA.addr(kAudioDevicePropertyDataSources, sc), UInt32.self)
        let current: UInt32 = CA.get(id, CA.addr(kAudioDevicePropertyDataSource, sc), UInt32(0))
        return ids.map { DataSource(id: $0, name: sourceName(id, $0, scope: sc) ?? "Source \($0)", selected: $0 == current) }
    }

    public func setDataSource(uid: String, id source: UInt32) -> Bool {
        let id = CA.device(forUID: uid)
        guard id != kAudioObjectUnknown else { return false }
        var a = CA.addr(kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput)
        guard CA.settable(id, a) else { return false }
        var v = source
        return AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v) == noErr
    }

    private func sourceName(_ id: AudioObjectID, _ source: UInt32, scope sc: AudioObjectPropertyScope) -> String? {
        var source = source
        var name: Unmanaged<CFString>?
        var translation = withUnsafeMutablePointer(to: &source) { src in
            withUnsafeMutablePointer(to: &name) { dst in
                AudioValueTranslation(mInputData: src, mInputDataSize: UInt32(MemoryLayout<UInt32>.size),
                                      mOutputData: dst, mOutputDataSize: UInt32(MemoryLayout<CFString?>.size))
            }
        }
        var na = CA.addr(kAudioDevicePropertyDataSourceNameForIDCFString, sc)
        var size = UInt32(MemoryLayout<AudioValueTranslation>.size)
        guard AudioObjectGetPropertyData(id, &na, 0, nil, &size, &translation) == noErr, let n = name else { return nil }
        return n.takeRetainedValue() as String
    }

    public func defaultDevice(_ role: DefaultRole) -> String? {
        let id: AudioObjectID = CA.get(CA.system, CA.addr(Self.selector(role)), AudioObjectID(kAudioObjectUnknown))
        return id == kAudioObjectUnknown ? nil : CA.string(id, CA.addr(kAudioDevicePropertyDeviceUID))
    }

    static func selector(_ role: DefaultRole) -> AudioObjectPropertySelector {
        switch role {
        case .output: return kAudioHardwarePropertyDefaultOutputDevice
        case .input: return kAudioHardwarePropertyDefaultInputDevice
        case .systemOutput: return kAudioHardwarePropertyDefaultSystemOutputDevice
        }
    }

    // MARK: Changing

    public func setDefaultDevice(_ role: DefaultRole, uid: String) -> Bool {
        let id = CA.device(forUID: uid)
        guard id != kAudioObjectUnknown else { return false }
        return CA.set(CA.system, CA.addr(Self.selector(role)), id) == noErr
    }

    public func setVolume(uid: String, scope: Scope, _ value: Float) {
        let id = CA.device(forUID: uid)
        guard id != kAudioObjectUnknown else { return }
        let v = Float32(max(0, min(1, value))), sc = scopeValue(scope)
        switch volumeControl(id, scope) {
        case .main: CA.set(id, CA.addr(kAudioDevicePropertyVolumeScalar, sc), v)
        case .virtualMain: CA.set(id, CA.addr(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, sc), v)
        case .channels(let cs): for c in cs { CA.set(id, CA.addr(kAudioDevicePropertyVolumeScalar, sc, c), v) }
        case nil: break
        }
    }

    public func setMute(uid: String, scope: Scope, _ muted: Bool) {
        let id = CA.device(forUID: uid)
        guard id != kAudioObjectUnknown else { return }
        let sc = scopeValue(scope), v = UInt32(muted ? 1 : 0)
        if CA.settable(id, CA.addr(kAudioDevicePropertyMute, sc)) { CA.set(id, CA.addr(kAudioDevicePropertyMute, sc), v); return }
        for c: UInt32 in [1, 2] where CA.settable(id, CA.addr(kAudioDevicePropertyMute, sc, c)) {
            CA.set(id, CA.addr(kAudioDevicePropertyMute, sc, c), v)
        }
    }

    public func createMultiOutput(name: String, uid: String, members: [String], clock: String) -> Bool {
        destroyDevice(uid: uid)
        let subs: [[String: Any]] = members.map {
            [kAudioSubDeviceUIDKey: $0, kAudioSubDeviceDriftCompensationKey: $0 == clock ? 0 : 1]
        }
        let desc: [String: Any] = [
            kAudioAggregateDeviceNameKey: name,
            kAudioAggregateDeviceUIDKey: uid,
            kAudioAggregateDeviceIsPrivateKey: 0,
            kAudioAggregateDeviceIsStackedKey: 1,
            kAudioAggregateDeviceMainSubDeviceKey: clock,
            kAudioAggregateDeviceClockDeviceKey: clock,
            kAudioAggregateDeviceSubDeviceListKey: subs,
        ]
        var id = AudioObjectID(kAudioObjectUnknown)
        return AudioHardwareCreateAggregateDevice(desc as CFDictionary, &id) == noErr
    }

    public func destroyDevice(uid: String) {
        let id = CA.device(forUID: uid)
        if id != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(id) }
    }

    public func ourLeftoverDevices() -> [String] {
        CA.array(CA.system, CA.addr(kAudioHardwarePropertyDevices), AudioObjectID.self)
            .compactMap { CA.string($0, CA.addr(kAudioDevicePropertyDeviceUID)) }
            .filter { $0.hasPrefix(ourDevicePrefix) }
    }

    // MARK: Alert volume (B-20)

    // macOS keeps the alert volume outside Core Audio. AppleScript's Standard Additions read and set it inside this
    // process (no other app is asked, so no Automation permission is needed). Main thread only.

    public func alertVolume() -> Float? {
        var err: NSDictionary?
        guard let r = NSAppleScript(source: "alert volume of (get volume settings)")?.executeAndReturnError(&err), err == nil else { return nil }
        let v = r.int32Value
        return (0...100).contains(v) ? Float(v) / 100 : nil
    }

    public func setAlertVolume(_ value: Float) {
        let n = Int((max(0, min(1, value)) * 100).rounded())
        var err: NSDictionary?
        _ = NSAppleScript(source: "set volume alert volume \(n)")?.executeAndReturnError(&err)
    }

    public func audioProcesses() -> [AudioProcess] {
        CA.array(CA.system, CA.addr(kAudioHardwarePropertyProcessObjectList), AudioObjectID.self).compactMap { obj in
            let pid: pid_t = CA.get(obj, CA.addr(kAudioProcessPropertyPID), -1)
            guard pid > 0 else { return nil }
            return AudioProcess(pid: pid, objectID: obj,
                                bundleID: CA.string(obj, CA.addr(kAudioProcessPropertyBundleID)) ?? "",
                                isPlaying: CA.get(obj, CA.addr(kAudioProcessPropertyIsRunningOutput), UInt32(0)) != 0,
                                isRecording: CA.get(obj, CA.addr(kAudioProcessPropertyIsRunningInput), UInt32(0)) != 0)
        }
    }
}
