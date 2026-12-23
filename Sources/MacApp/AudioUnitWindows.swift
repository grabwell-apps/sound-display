import AppKit
import SwiftUI
import AudioToolbox
import CoreAudioKit
import AppModel
import SoundCore

/// Shows an Audio Unit plug-in's own window (or plain sliders for its parameters when it has none), and saves the
/// plug-in's settings back into the effect chain when the window closes.
@MainActor
enum AudioUnitWindows {
    private static var open: [UUID: NSWindow] = [:]

    static func open(slot: UUID, ref: UnitRef, state: AppState, target: SoundModel.EffectTarget) {
        if let w = open[slot] { w.makeKeyAndOrderFront(nil); return }
        guard let engine = state.sound.engine as? TapEngine, let unit = engine.unit(for: slot) else {
            alertUser("The plug-in isn't running. It starts with the sound engine."); return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 300), styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = ref.name
        window.isReleasedWhenClosed = false
        func finish(_ view: NSView?) {
            window.contentView = view ?? NSHostingView(rootView: GenericUnitView(unit: unit))
            if let v = view { window.setContentSize(v.frame.size == .zero ? NSSize(width: 420, height: 300) : v.frame.size) }
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        open[slot] = window
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated {
                saveState(unit: unit, slot: slot, state: state, target: target)
                open[slot] = nil
            }
        }
        if let v = cocoaView(unit) { finish(v); return }
        if requestViewController(unit, { vc in DispatchQueue.main.async { finish(vc?.view) } }) { return }
        finish(nil)
    }

    private static func saveState(unit: AudioUnit, slot: UUID, state: AppState, target: SoundModel.EffectTarget) {
        var plist: Unmanaged<CFPropertyList>?
        var size = UInt32(MemoryLayout<CFPropertyList>.size)
        guard AudioUnitGetProperty(unit, kAudioUnitProperty_ClassInfo, kAudioUnitScope_Global, 0, &plist, &size) == noErr,
              let value = plist?.takeRetainedValue(),
              let data = try? PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0) else { return }
        var chain = state.sound.effects(target)
        guard let i = chain.slots.firstIndex(where: { $0.id == slot }), case .unit(var ref) = chain.slots[i].effect else { return }
        ref.state = data
        chain.slots[i].effect = .unit(ref)
        state.sound.setEffects(target, chain)
    }

    /// Version 2 plug-ins describe their window with a Cocoa view factory.
    private static func cocoaView(_ unit: AudioUnit) -> NSView? {
        var size: UInt32 = 0
        var writable: DarwinBoolean = false
        guard AudioUnitGetPropertyInfo(unit, kAudioUnitProperty_CocoaUI, kAudioUnitScope_Global, 0, &size, &writable) == noErr, size > 0 else { return nil }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
        defer { raw.deallocate() }
        guard AudioUnitGetProperty(unit, kAudioUnitProperty_CocoaUI, kAudioUnitScope_Global, 0, raw, &size) == noErr else { return nil }
        let info = raw.assumingMemoryBound(to: AudioUnitCocoaViewInfo.self).pointee
        let url = info.mCocoaAUViewBundleLocation.takeUnretainedValue() as URL
        let className = info.mCocoaAUViewClass.takeUnretainedValue() as String
        guard let bundle = Bundle(url: url), bundle.load(), let cls = bundle.classNamed(className) as? NSObject.Type else { return nil }
        let factory = cls.init()
        let sel = NSSelectorFromString("uiViewForAudioUnit:withSize:")
        guard factory.responds(to: sel) else { return nil }
        typealias Fn = @convention(c) (AnyObject, Selector, AudioUnit, NSSize) -> Unmanaged<NSView>?
        let imp = factory.method(for: sel)
        return unsafeBitCast(imp, to: Fn.self)(factory, sel, unit, NSSize(width: 400, height: 300))?.takeUnretainedValue()
    }

    /// Version 3 plug-ins hand over a view controller on request.
    private static func requestViewController(_ unit: AudioUnit, _ done: @escaping (NSViewController?) -> Void) -> Bool {
        var size: UInt32 = 0
        var writable: DarwinBoolean = false
        guard AudioUnitGetPropertyInfo(unit, kAudioUnitProperty_RequestViewController, kAudioUnitScope_Global, 0, &size, &writable) == noErr else { return false }
        typealias Block = @convention(block) (AnyObject?) -> Void
        var block: Block = { vc in done(vc as? NSViewController) }
        let st = withUnsafeMutablePointer(to: &block) {
            AudioUnitSetProperty(unit, kAudioUnitProperty_RequestViewController, kAudioUnitScope_Global, 0, $0, UInt32(MemoryLayout<Block>.size))
        }
        return st == noErr
    }
}

/// Plain sliders for every parameter, for plug-ins without a window of their own.
struct GenericUnitView: View {
    let unit: AudioUnit
    struct Param: Identifiable { let id: AudioUnitParameterID; let name: String; let min: Float; let max: Float }
    @State private var values: [AudioUnitParameterID: Float] = [:]

    var params: [Param] {
        var size: UInt32 = 0
        var w: DarwinBoolean = false
        guard AudioUnitGetPropertyInfo(unit, kAudioUnitProperty_ParameterList, kAudioUnitScope_Global, 0, &size, &w) == noErr, size > 0 else { return [] }
        var ids = [AudioUnitParameterID](repeating: 0, count: Int(size) / 4)
        AudioUnitGetProperty(unit, kAudioUnitProperty_ParameterList, kAudioUnitScope_Global, 0, &ids, &size)
        return ids.compactMap { id in
            var info = AudioUnitParameterInfo()
            var s = UInt32(MemoryLayout<AudioUnitParameterInfo>.size)
            guard AudioUnitGetProperty(unit, kAudioUnitProperty_ParameterInfo, kAudioUnitScope_Global, id, &info, &s) == noErr else { return nil }
            let name = info.cfNameString.map { $0.takeUnretainedValue() as String } ?? withUnsafeBytes(of: info.name) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            return Param(id: id, name: name, min: info.minValue, max: info.maxValue)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if params.isEmpty { Text("This plug-in has no adjustable settings.").foregroundStyle(.secondary) }
                ForEach(params) { p in
                    HStack {
                        Text(p.name).frame(width: 140, alignment: .leading)
                        Slider(value: Binding(get: { values[p.id] ?? current(p.id) }, set: { v in
                            values[p.id] = v
                            AudioUnitSetParameter(unit, p.id, kAudioUnitScope_Global, 0, v, 0)
                        }), in: p.min...max(p.max, p.min + 0.0001))
                        Text(String(format: "%.2f", values[p.id] ?? current(p.id))).monospacedDigit().frame(width: 60, alignment: .trailing)
                    }
                }
            }.padding()
        }.frame(minWidth: 380, minHeight: 200)
    }

    func current(_ id: AudioUnitParameterID) -> Float {
        var v: Float = 0
        AudioUnitGetParameter(unit, id, kAudioUnitScope_Global, 0, &v)
        return v
    }
}
