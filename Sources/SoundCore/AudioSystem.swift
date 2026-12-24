import Foundation

public enum Transport: String, Codable, Sendable {
    case builtIn, bluetooth, usb, hdmi, displayPort, thunderbolt, airPlay, aggregate, virtual, continuity, other
}

public enum Scope: String, Codable, Sendable { case output, input }

public enum DefaultRole: Sendable { case output, input, systemOutput }

/// One sound device as the panel shows it.
public struct AudioDevice: Identifiable, Equatable, Sendable {
    public var id: String { uid }
    public var uid: String
    public var name: String
    public var objectID: UInt32
    public var transport: Transport
    public var manufacturer: String
    public var outputChannels: Int
    public var inputChannels: Int
    /// 0…1, nil when the device has no volume control of its own.
    public var volume: Float?
    public var muted: Bool?
    public var inputVolume: Float?
    public var inputMuted: Bool?
    /// Devices this app made (its group devices and virtual mics): hidden from the lists.
    public var isOurs: Bool
    /// The selected source on devices that offer several (e.g. which AirPlay receiver).
    public var dataSource: String?
    public var sampleRate: Double
    /// Total output latency in frames (device + safety offset + stream), for lining up speakers.
    public var outputLatencyFrames: Int
    /// False when the device doesn't report its latency (automatic line-up is then off, B-25).
    public var latencyKnown: Bool

    public var hasOutput: Bool { outputChannels > 0 }
    public var hasInput: Bool { inputChannels > 0 }
    public var outputLatencySeconds: Double { sampleRate > 0 ? Double(outputLatencyFrames) / sampleRate : 0 }

    public init(uid: String, name: String, objectID: UInt32 = 0, transport: Transport = .other, manufacturer: String = "",
                outputChannels: Int = 2, inputChannels: Int = 0, volume: Float? = 0.5, muted: Bool? = false,
                inputVolume: Float? = nil, inputMuted: Bool? = nil, isOurs: Bool = false, dataSource: String? = nil,
                sampleRate: Double = 48_000, outputLatencyFrames: Int = 0, latencyKnown: Bool = true) {
        self.uid = uid; self.name = name; self.objectID = objectID; self.transport = transport
        self.manufacturer = manufacturer; self.outputChannels = outputChannels; self.inputChannels = inputChannels
        self.volume = volume; self.muted = muted; self.inputVolume = inputVolume; self.inputMuted = inputMuted
        self.isOurs = isOurs; self.dataSource = dataSource; self.sampleRate = sampleRate
        self.outputLatencyFrames = outputLatencyFrames; self.latencyKnown = latencyKnown
    }
}

/// A running program that has opened a sound connection.
public struct AudioProcess: Identifiable, Equatable, Sendable {
    public var id: Int32 { pid }
    public var pid: Int32
    public var objectID: UInt32
    public var bundleID: String
    /// True while it is sending sound to an output.
    public var isPlaying: Bool
    public var isRecording: Bool
    public init(pid: Int32, objectID: UInt32 = 0, bundleID: String, isPlaying: Bool, isRecording: Bool = false) {
        self.pid = pid; self.objectID = objectID; self.bundleID = bundleID; self.isPlaying = isPlaying; self.isRecording = isRecording
    }
}

/// Everything the app needs from the Mac's sound system. `CoreAudioSystem` is the real one; tests use
/// `FakeAudioSystem`, so no test ever changes the Mac's own speakers or volume.
public protocol AudioSystem: AnyObject {
    func devices() -> [AudioDevice]
    func defaultDevice(_ role: DefaultRole) -> String?
    @discardableResult func setDefaultDevice(_ role: DefaultRole, uid: String) -> Bool
    func setVolume(uid: String, scope: Scope, _ value: Float)
    func setMute(uid: String, scope: Scope, _ muted: Bool)
    /// Called on the main queue after devices, defaults, volumes or mutes change (from any source).
    var onChange: (() -> Void)? { get set }

    /// A public "play on all of these" device (a stacked aggregate), so every app's sound reaches every member.
    @discardableResult func createMultiOutput(name: String, uid: String, members: [String], clock: String) -> Bool
    func destroyDevice(uid: String)
    /// UIDs of devices this app made in an earlier run that are still around (e.g. after a crash).
    func ourLeftoverDevices() -> [String]

    func audioProcesses() -> [AudioProcess]

    /// The sources a device can switch between (e.g. which AirPlay receivers macOS's AirPlay device can play to).
    func dataSources(uid: String) -> [DataSource]
    @discardableResult func setDataSource(uid: String, id: UInt32) -> Bool

    /// macOS's alert volume, 0…1 (B-20); nil when it can't be read.
    func alertVolume() -> Float?
    func setAlertVolume(_ value: Float)
}

public struct DataSource: Hashable, Sendable, Identifiable {
    public var id: UInt32
    public var name: String
    public var selected: Bool
    public init(id: UInt32, name: String, selected: Bool) { self.id = id; self.name = name; self.selected = selected }
}

/// Prefix of every device UID this app creates, so leftovers can be found and removed at launch.
public let ourDevicePrefix = "app.grabwell.sound-display."

/// In-memory sound system for tests and previews.
public final class FakeAudioSystem: AudioSystem {
    public var deviceList: [AudioDevice]
    public var defaults: [String: String] = [:]
    public var processes: [AudioProcess] = []
    public var onChange: (() -> Void)?
    public private(set) var log: [String] = []

    public init(devices: [AudioDevice] = FakeAudioSystem.sample) {
        deviceList = devices
        if let out = devices.first(where: { $0.hasOutput }) { defaults["output"] = out.uid; defaults["systemOutput"] = out.uid }
        if let inp = devices.first(where: { $0.hasInput }) { defaults["input"] = inp.uid }
    }

    public static let sample: [AudioDevice] = [
        AudioDevice(uid: "BuiltInSpeakers", name: "MacBook Pro Speakers", transport: .builtIn, volume: 0.5),
        AudioDevice(uid: "BuiltInHeadphones", name: "External Headphones", transport: .builtIn, volume: 0.4),
        AudioDevice(uid: "BT-Speaker", name: "Kitchen Speaker", transport: .bluetooth, volume: 0.7, outputLatencyFrames: 9_600),
        AudioDevice(uid: "HDMI-Monitor", name: "Studio Monitor", transport: .hdmi, volume: nil, muted: nil),
        AudioDevice(uid: "BuiltInMic", name: "MacBook Pro Microphone", transport: .builtIn, outputChannels: 0, inputChannels: 1,
                    volume: nil, muted: nil, inputVolume: 0.6, inputMuted: false),
        AudioDevice(uid: "USB-Mic", name: "USB Microphone", transport: .usb, outputChannels: 0, inputChannels: 2,
                    volume: nil, muted: nil, inputVolume: 0.8, inputMuted: false),
    ]

    private func key(_ r: DefaultRole) -> String { r == .output ? "output" : r == .input ? "input" : "systemOutput" }
    private func changed() { onChange?() }

    public func devices() -> [AudioDevice] { deviceList }
    public func defaultDevice(_ role: DefaultRole) -> String? { defaults[key(role)] }
    public func setDefaultDevice(_ role: DefaultRole, uid: String) -> Bool {
        guard deviceList.contains(where: { $0.uid == uid }) else { return false }
        defaults[key(role)] = uid; log.append("default \(key(role)) \(uid)"); changed(); return true
    }
    public func setVolume(uid: String, scope: Scope, _ value: Float) {
        guard let i = deviceList.firstIndex(where: { $0.uid == uid }) else { return }
        if scope == .output, deviceList[i].volume != nil { deviceList[i].volume = max(0, min(1, value)) }
        if scope == .input, deviceList[i].inputVolume != nil { deviceList[i].inputVolume = max(0, min(1, value)) }
        log.append("volume \(uid) \(scope.rawValue) \(String(format: "%.2f", value))"); changed()
    }
    public func setMute(uid: String, scope: Scope, _ muted: Bool) {
        guard let i = deviceList.firstIndex(where: { $0.uid == uid }) else { return }
        if scope == .output, deviceList[i].muted != nil { deviceList[i].muted = muted }
        if scope == .input, deviceList[i].inputMuted != nil { deviceList[i].inputMuted = muted }
        log.append("mute \(uid) \(scope.rawValue) \(muted)"); changed()
    }
    public func createMultiOutput(name: String, uid: String, members: [String], clock: String) -> Bool {
        deviceList.append(AudioDevice(uid: uid, name: name, transport: .aggregate, volume: nil, muted: nil, isOurs: true))
        log.append("multi \(members.joined(separator: ",")) clock \(clock)"); changed(); return true
    }
    public func destroyDevice(uid: String) {
        deviceList.removeAll { $0.uid == uid }; log.append("destroy \(uid)"); changed()
    }
    public func ourLeftoverDevices() -> [String] { deviceList.filter { $0.uid.hasPrefix(ourDevicePrefix) }.map(\.uid) }
    public func audioProcesses() -> [AudioProcess] { processes }
    public var sources: [String: [DataSource]] = [:]
    public func dataSources(uid: String) -> [DataSource] { sources[uid] ?? [] }
    public func setDataSource(uid: String, id: UInt32) -> Bool {
        guard var list = sources[uid], list.contains(where: { $0.id == id }) else { return false }
        for i in list.indices { list[i].selected = list[i].id == id }
        sources[uid] = list
        if let d = deviceList.firstIndex(where: { $0.uid == uid }) { deviceList[d].dataSource = list.first { $0.selected }?.name }
        log.append("source \(uid) \(id)"); changed(); return true
    }
    /// A sample AirPlay device with two receivers (2 s of latency, like real AirPlay).
    public static let airPlay = AudioDevice(uid: "AirPlay-Device", name: "AirPlay", transport: .airPlay, volume: 0.6,
                                            dataSource: "Living Room", outputLatencyFrames: 88200)
    public func addAirPlay() {
        sources["AirPlay-Device"] = [DataSource(id: 1, name: "Living Room", selected: true), DataSource(id: 2, name: "Bedroom TV", selected: false)]
        plug(Self.airPlay)
    }

    public var alertLevel: Float? = 0.75
    public func alertVolume() -> Float? { alertLevel }
    public func setAlertVolume(_ value: Float) {
        alertLevel = max(0, min(1, value)); log.append("alert volume \(String(format: "%.2f", alertLevel ?? 0))")
    }
    /// Test helper: a device changes its sample rate (e.g. Bluetooth headphones drop to call quality).
    public func setSampleRate(_ uid: String, _ rate: Double) {
        if let i = deviceList.firstIndex(where: { $0.uid == uid }) { deviceList[i].sampleRate = rate; changed() }
    }

    /// Test helpers: plug and unplug.
    public func plug(_ d: AudioDevice) { deviceList.append(d); changed() }
    /// Test helper: apps start or stop making sound.
    public func setProcesses(_ list: [AudioProcess]) { processes = list; changed() }
    public func unplug(_ uid: String) {
        deviceList.removeAll { $0.uid == uid }
        for (k, v) in defaults where v == uid { defaults[k] = deviceList.first(where: { k == "input" ? $0.hasInput : $0.hasOutput })?.uid }
        changed()
    }
    /// Test helper: something outside the app changed the default (another app, System Settings).
    public func externalDefault(_ role: DefaultRole, _ uid: String) { defaults[key(role)] = uid; changed() }
    public func externalVolume(_ uid: String, _ v: Float) {
        if let i = deviceList.firstIndex(where: { $0.uid == uid }) { deviceList[i].volume = v; changed() }
    }
}
