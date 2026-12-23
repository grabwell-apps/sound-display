import CoreAudio
import AudioToolbox
import Foundation

/// Small typed helpers over the Core Audio property API.
public enum CA {
    public static let system = AudioObjectID(kAudioObjectSystemObject)

    public static func addr(_ selector: AudioObjectPropertySelector,
                            _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                            _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    public static func has(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress) -> Bool {
        var a = a
        return AudioObjectHasProperty(obj, &a)
    }

    public static func settable(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress) -> Bool {
        var a = a
        var s: DarwinBoolean = false
        guard AudioObjectHasProperty(obj, &a), AudioObjectIsPropertySettable(obj, &a, &s) == noErr else { return false }
        return s.boolValue
    }

    public static func get<T>(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress, _ fallback: T) -> T {
        var a = a
        guard AudioObjectHasProperty(obj, &a) else { return fallback }
        var size = UInt32(MemoryLayout<T>.size)
        var value = fallback
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(obj, &a, 0, nil, &size, $0) }
        return status == noErr ? value : fallback
    }

    @discardableResult
    public static func set<T>(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress, _ value: T) -> OSStatus {
        var a = a
        var value = value
        return withUnsafePointer(to: &value) {
            AudioObjectSetPropertyData(obj, &a, 0, nil, UInt32(MemoryLayout<T>.size), $0)
        }
    }

    public static func array<T>(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress, _ type: T.Type) -> [T] {
        var a = a
        var size: UInt32 = 0
        guard AudioObjectHasProperty(obj, &a), AudioObjectGetPropertyDataSize(obj, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<T>.stride
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<T>.alignment)
        defer { buffer.deallocate() }
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &size, buffer) == noErr else { return [] }
        let typed = buffer.bindMemory(to: T.self, capacity: count)
        return Array(UnsafeBufferPointer(start: typed, count: Int(size) / MemoryLayout<T>.stride))
    }

    public static func string(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress) -> String? {
        var a = a
        guard AudioObjectHasProperty(obj, &a) else { return nil }
        var size = UInt32(MemoryLayout<CFString?>.size)
        var value: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(obj, &a, 0, nil, &size, $0) }
        guard status == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    /// Object id for a device or tap UID (kAudioObjectUnknown when absent).
    public static func device(forUID uid: String) -> AudioObjectID {
        var a = addr(kAudioHardwarePropertyTranslateUIDToDevice)
        var cf = uid as CFString
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &cf) { q in
            AudioObjectGetPropertyData(system, &a, UInt32(MemoryLayout<CFString>.size), q, &size, &id)
        }
        return status == noErr ? id : AudioObjectID(kAudioObjectUnknown)
    }

    /// Object id of the process with this pid (kAudioObjectUnknown when it has never touched audio).
    public static func process(forPID pid: pid_t) -> AudioObjectID {
        var a = addr(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var p = pid
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(system, &a, UInt32(MemoryLayout<pid_t>.size), &p, &size, &id)
        return status == noErr ? id : AudioObjectID(kAudioObjectUnknown)
    }

    public static func channelCount(_ device: AudioObjectID, output: Bool) -> Int {
        var a = addr(kAudioDevicePropertyStreamConfiguration, output ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectHasProperty(device, &a), AudioObjectGetPropertyDataSize(device, &a, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &a, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

/// Runs a block whenever a property changes. Keep the returned token alive; dropping it removes the listener.
public final class PropertyListener {
    private let object: AudioObjectID
    private var address: AudioObjectPropertyAddress
    private let block: AudioObjectPropertyListenerBlock
    private let queue: DispatchQueue

    public init(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, queue: DispatchQueue = .main, _ handler: @escaping () -> Void) {
        self.object = object
        self.address = address
        self.queue = queue
        self.block = { _, _ in handler() }
        AudioObjectAddPropertyListenerBlock(object, &self.address, queue, block)
    }

    deinit { AudioObjectRemovePropertyListenerBlock(object, &address, queue, block) }
}
