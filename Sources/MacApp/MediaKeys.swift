import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Combine
import IOKit
import IOKit.hid
import IOKit.hidsystem
import AppModel
import SoundCore

/// The keyboard's volume and brightness keys (J-14): they change the whole speaker group (and every chosen display),
/// with our HUD. Two ways to take them (Settings › Shortcuts › Takeover mode); the rules for when they're taken and
/// handed back live in `KeyTakeover` (AppModel, tested with fakes). A key the app can't act on right now stays with
/// macOS.
@MainActor
final class MediaKeys {
    let state: AppState
    let hud: HUDController
    let takeover: KeyTakeover
    let tapKeys = EventTapKeys()
    private let hidSystem = IOHIDKeyboards()
    private let hidKeys: HIDRemapBackend
    private let watcher = KeyboardWatcher()
    private let center: CommandCenter
    private var bag: Set<AnyCancellable> = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init(state: AppState, hud: HUDController) {
        self.state = state
        self.hud = hud
        center = CommandCenter(state: state)
        // F-keys the user's own shortcuts use on their own are never picked.
        hidKeys = HIDRemapBackend(system: hidSystem, hotKeys: CarbonFunctionKeys(reserved: {
            Set(state.automation.shortcuts.filter { $0.combo.modifiers == 0 }.compactMap { b in
                CarbonFunctionKeys.codes.first { $0.value == Int(b.combo.keyCode) }?.key
            })
        }))
        takeover = KeyTakeover(backends: [.fullCompatibility: tapKeys, .noPermission: hidKeys])
        takeover.repeatDelay = max(0.15, NSEvent.keyRepeatDelay)
        takeover.repeatInterval = max(0.03, NSEvent.keyRepeatInterval)
        takeover.canHandle = { [weak self] k in self?.center.canHandle(k) ?? false }
        takeover.perform = { [weak self] k, fine in
            guard let self else { return }
            switch self.center.press(k, fine: fine) {
            case "volume": self.hud.showVolume()
            case "brightness": self.hud.showBrightness()
            default: break
            }
        }
    }

    static var trusted: Bool { EventTapKeys.trusted }
    static func requestAccess() { EventTapKeys.requestAccess() }

    func start() {
        // A crash (with its watchdog gone too) can leave our key mappings behind: take them out first.
        HIDRemapBackend.removeLeftovers(hidSystem)
        watcher.onChange = { [weak self] removed in
            guard let self else { return }
            if removed { self.takeover.keyboardsChanged() }
            // A new keyboard gets macOS's own mapping when it connects; map it after that.
            else { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.takeover.keyboardsChanged() } }
        }
        watcher.start()
        let dnc = DistributedNotificationCenter.default()
        observe(dnc, "com.apple.screenIsLocked") { $0.setHandBack(.screenLocked, true) }
        observe(dnc, "com.apple.screenIsUnlocked") { $0.setHandBack(.screenLocked, false) }
        let ws = NSWorkspace.shared.notificationCenter
        observe(ws, NSWorkspace.willSleepNotification.rawValue) { $0.setHandBack(.asleep, true) }
        observe(ws, NSWorkspace.didWakeNotification.rawValue) { $0.setHandBack(.asleep, false) }
        observe(ws, NSWorkspace.sessionDidResignActiveNotification.rawValue) { $0.setHandBack(.otherUser, true) }
        observe(ws, NSWorkspace.sessionDidBecomeActiveNotification.rawValue) { $0.setHandBack(.otherUser, false) }
        // Settings and what can be adjusted (a speaker without volume, no adjustable display) decide which keys to take.
        state.objectWillChange.debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] in self?.applySettings() }.store(in: &bag)
        applySettings()
    }

    func applySettings() {
        takeover.apply(state.automation.keys, available: center.availableMediaKeys)
    }

    /// The user's shortcuts are about to be registered again: free the F-keys first, then take the keys again
    /// around them.
    func shortcutsWillChange() { takeover.releaseAll() }
    func shortcutsDidChange() { takeover.refresh(force: true) }

    /// While a shortcut is being recorded the keys belong to macOS (Q-23).
    func recordingShortcut(_ on: Bool) { takeover.setHandBack(.recordingShortcut, on) }

    func stop() {
        takeover.releaseAll()
        for (c, o) in observers { c.removeObserver(o) }
        observers = []
    }

    private func observe(_ c: NotificationCenter, _ name: String, _ run: @escaping (KeyTakeover) -> Void) {
        let o = c.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let t = self?.takeover { run(t) } }
        }
        observers.append((c, o))
    }
}

// MARK: Full Compatibility: the system's media-key events, through Accessibility

/// An event tap on media-key events. Taken keys don't reach macOS; others pass through. macOS repeats held keys.
@MainActor
final class EventTapKeys: KeyTakeoverBackend {
    var onKey: ((MediaKey, Bool, Bool) -> Bool)?
    var onReady: (() -> Void)?
    let repeatsKeys = true
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var retry: Timer?
    private var keys: Set<MediaKey> = []

    static var trusted: Bool { AXIsProcessTrusted() }

    static func requestAccess() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func engage(_ keys: Set<MediaKey>) -> KeyEngagement {
        var r = KeyEngagement()
        guard Self.trusted, makeTap() else {
            self.keys = []
            if let t = tap { CGEvent.tapEnable(tap: t, enable: false) }
            waitForPermission()
            r.needsPermission = true
            return r
        }
        self.keys = keys
        if let t = tap { CGEvent.tapEnable(tap: t, enable: !keys.isEmpty) }
        r.active = keys
        return r
    }

    func release() {
        keys = []
        retry?.invalidate(); retry = nil
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false) }
    }

    /// Checks quietly every few seconds, so allowing Accessibility in System Settings works without a restart.
    private func waitForPermission() {
        guard retry == nil else { return }
        retry = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, Self.trusted else { return }
                self.retry?.invalidate(); self.retry = nil
                self.onReady?()
            }
        }
    }

    private func makeTap() -> Bool {
        if tap != nil { return true }
        let mask = CGEventMask(1 << 14) // NX_SYSDEFINED
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: { _, type, event, ref in
            guard let ref else { return Unmanaged.passUnretained(event) }
            let keys = Unmanaged<EventTapKeys>.fromOpaque(ref).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                MainActor.assumeIsolated { if let t = keys.tap, !keys.keys.isEmpty { CGEvent.tapEnable(tap: t, enable: true) } }
                return Unmanaged.passUnretained(event)
            }
            return MainActor.assumeIsolated { keys.handle(event) } ? nil : Unmanaged.passUnretained(event)
        }, userInfo: me) else { return false }
        tap = t
        source = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        return true
    }

    /// True when the key was used here (macOS then doesn't see it).
    private func handle(_ event: CGEvent) -> Bool {
        guard !keys.isEmpty, let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else { return false }
        let code = (ns.data1 & 0xFFFF0000) >> 16
        let down = ((ns.data1 & 0xFF00) >> 8) == 0xA
        let fine = ns.modifierFlags.contains([.shift, .option])
        let key: MediaKey
        switch code {
        case 0: key = .volumeUp
        case 1: key = .volumeDown
        case 7: key = .mute
        case 2: key = .brightnessUp
        case 3: key = .brightnessDown
        default: return false
        }
        guard keys.contains(key) else { return false }
        return onKey?(key, down, fine) ?? false
    }
}

// MARK: No Permission Needed: each keyboard's key mapping

/// The keyboards' key mappings through IOKit's HID event system: the same per-keyboard "UserKeyMapping" property
/// `hidutil` and System Settings' Modifier Keys use. Reading and setting it needs no permission.
@MainActor
final class IOHIDKeyboards: HIDKeyboardSystem {
    private let client: IOHIDEventSystemClient = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
    private var watchdog: Process?
    private var watchdogIn: FileHandle?
    private static let srcKey = "HIDKeyboardModifierMappingSrc", dstKey = "HIDKeyboardModifierMappingDst"

    private func services() -> [IOHIDServiceClient] {
        guard let list = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] else { return [] }
        return list.filter { IOHIDServiceClientConformsTo($0, 0x01, 0x06) != 0 || IOHIDServiceClientConformsTo($0, 0x0C, 0x01) != 0 }
    }

    private static func id(_ s: IOHIDServiceClient) -> UInt64 {
        (IOHIDServiceClientGetRegistryID(s) as? NSNumber)?.uint64Value ?? 0
    }

    private func service(_ id: UInt64) -> IOHIDServiceClient? { services().first { Self.id($0) == id } }

    func keyboards() -> [HIDKeyboardInfo] {
        services().map { s in
            HIDKeyboardInfo(id: Self.id(s), name: IOHIDServiceClientCopyProperty(s, kIOHIDProductKey as CFString) as? String ?? "Keyboard")
        }
    }

    func mapping(_ id: UInt64) -> [HIDKeyMapEntry]? {
        guard let s = service(id) else { return nil }
        guard let raw = IOHIDServiceClientCopyProperty(s, kIOHIDUserKeyUsageMapKey as CFString) as? [[String: Any]] else { return [] }
        return raw.compactMap { d in
            guard let src = (d[Self.srcKey] as? NSNumber)?.uint64Value, let dst = (d[Self.dstKey] as? NSNumber)?.uint64Value else { return nil }
            return HIDKeyMapEntry(src: src, dst: dst)
        }
    }

    func setMapping(_ id: UInt64, _ m: [HIDKeyMapEntry]) -> Bool {
        guard let s = service(id) else { return false }
        let value = m.map { [Self.srcKey: NSNumber(value: $0.src), Self.dstKey: NSNumber(value: $0.dst)] } as NSArray
        return IOHIDServiceClientSetProperty(s, kIOHIDUserKeyUsageMapKey as CFString, value)
    }

    /// A small helper (this app started with `-KeyWatchdog`) waits on a pipe; when the app ends without closing it
    /// (a crash, a force quit), the pipe closes anyway and the helper takes our mappings out (Q-23).
    func guardAgainstCrash(_ on: Bool) {
        if on {
            guard watchdog?.isRunning != true, let exe = Bundle.main.executablePath else { return }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = ["-KeyWatchdog"]
            let pipe = Pipe()
            p.standardInput = pipe
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return }
            watchdog = p
            watchdogIn = pipe.fileHandleForWriting
        } else {
            try? watchdogIn?.close()
            watchdogIn = nil; watchdog = nil
        }
    }
}

/// The `-KeyWatchdog` helper: waits until its input closes (the app ended or released the keys), then takes this
/// app's entries out of every keyboard's mapping and quits.
enum KeyWatchdog {
    static func run() -> Never {
        signal(SIGTERM, SIG_IGN)
        while readLine() != nil {}
        MainActor.assumeIsolated { _ = HIDRemapBackend.removeLeftovers(IOHIDKeyboards()) }
        exit(0)
    }
}

/// F13–F20 as global hotkeys through the system hotkey service (no permission). Each key is registered plain and
/// with Shift-Option (quarter steps); presses and releases are both reported.
@MainActor
final class CarbonFunctionKeys: FunctionKeyHotKeys {
    var onKey: ((Int, Bool, Bool) -> Void)?
    private let reserved: () -> Set<Int>
    init(reserved: @escaping () -> Set<Int>) { self.reserved = reserved }
    static let codes: [Int: Int] = [13: kVK_F13, 14: kVK_F14, 15: kVK_F15, 16: kVK_F16, 17: kVK_F17, 18: kVK_F18, 19: kVK_F19, 20: kVK_F20]
    private static let signature = OSType(0x4753_444B) // 'GSDK'
    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?

    func isFree(_ f: Int) -> Bool {
        guard let code = Self.codes[f], !reserved().contains(f) else { return false }
        return HotKeys.isAvailable(KeyCombo(keyCode: UInt32(code), modifiers: 0, display: "F\(f)"))
    }

    func register(_ fKeys: [Int]) -> [Int] {
        installHandler()
        var ok: [Int] = []
        for f in fKeys {
            guard let code = Self.codes[f] else { continue }
            var ref: EventHotKeyRef?
            guard RegisterEventHotKey(UInt32(code), 0, EventHotKeyID(signature: Self.signature, id: UInt32(f * 10)),
                                      GetApplicationEventTarget(), 0, &ref) == noErr, let ref else { continue }
            refs.append(ref)
            ok.append(f)
            var fineRef: EventHotKeyRef?
            if RegisterEventHotKey(UInt32(code), UInt32(shiftKey | optionKey), EventHotKeyID(signature: Self.signature, id: UInt32(f * 10 + 1)),
                                   GetApplicationEventTarget(), 0, &fineRef) == noErr, let fineRef { refs.append(fineRef) }
        }
        return ok
    }

    func unregisterAll() {
        for r in refs { UnregisterEventHotKey(r) }
        refs = []
    }

    private func installHandler() {
        guard handler == nil else { return }
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, user in
            guard let event, let user else { return OSStatus(eventNotHandledErr) }
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hk)
            guard hk.signature == CarbonFunctionKeys.signature else { return OSStatus(eventNotHandledErr) }
            let down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let keys = Unmanaged<CarbonFunctionKeys>.fromOpaque(user).takeUnretainedValue()
            let f = Int(hk.id / 10), fine = hk.id % 10 == 1
            DispatchQueue.main.async { MainActor.assumeIsolated { keys.onKey?(f, down, fine) } }
            return noErr
        }, 2, &specs, me, &handler)
    }
}

/// Tells when a keyboard (or a media-key device) connects or disconnects. Reads the I/O registry only: no
/// permission.
final class KeyboardWatcher {
    /// true when one went away.
    var onChange: ((_ removed: Bool) -> Void)?
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []

    func start() {
        guard port == nil, let p = IONotificationPortCreate(kIOMainPortDefault) else { return }
        port = p
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(p).takeUnretainedValue(), .defaultMode)
        let me = Unmanaged.passUnretained(self).toOpaque()
        for (page, usage) in [(0x01, 0x06), (0x0C, 0x01)] {
            for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
                let match = IOServiceMatching(kIOHIDDeviceKey) as NSMutableDictionary
                match[kIOHIDDeviceUsagePageKey] = page
                match[kIOHIDDeviceUsageKey] = usage
                var it: io_iterator_t = 0
                let removed = type == kIOTerminatedNotification
                let callback: IOServiceMatchingCallback = removed
                    ? { ref, it in KeyboardWatcher.fired(ref, it, removed: true) }
                    : { ref, it in KeyboardWatcher.fired(ref, it, removed: false) }
                guard IOServiceAddMatchingNotification(p, type, match, callback, me, &it) == KERN_SUCCESS else { continue }
                Self.drain(it)   // arms the notification; devices already there don't count as changes
                iterators.append(it)
            }
        }
    }

    private static func drain(_ it: io_iterator_t) {
        while case let o = IOIteratorNext(it), o != 0 { IOObjectRelease(o) }
    }

    private static func fired(_ ref: UnsafeMutableRawPointer?, _ it: io_iterator_t, removed: Bool) {
        drain(it)
        guard let ref else { return }
        let w = Unmanaged<KeyboardWatcher>.fromOpaque(ref).takeUnretainedValue()
        DispatchQueue.main.async { w.onChange?(removed) }
    }
}
