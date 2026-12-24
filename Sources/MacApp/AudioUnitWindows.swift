import AppKit
import SwiftUI
import AudioToolbox
import CoreAudioKit
import AppModel
import SoundCore

/// Shows an Audio Unit plug-in's window: its own editor when it has one, or a parameter list with search (D-13),
/// with the plug-in's presets on top. Saves the plug-in's settings back into the effect chain when the window closes.
@MainActor
enum AudioUnitWindows {
    private static var open: [UUID: NSWindow] = [:]

    static func open(slot: UUID, ref: UnitRef, state: AppState, target: SoundModel.EffectTarget) {
        if let w = open[slot] { w.makeKeyAndOrderFront(nil); return }
        guard let engine = state.sound.engine as? TapEngine, let unit = engine.unit(for: slot) else {
            alertUser(SoundModel.pluginNotRunning); return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 360), styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        var title = "\(ref.name) · \(state.sound.targetName(target))"
        if let n = state.sound.unitInstance(target, slot: slot) { title += " (instance \(n.number) of \(n.count))" }
        window.title = title
        window.isReleasedWhenClosed = false
        func finish(_ view: NSView?) {
            let root = UnitWindowView(target: target, slot: slot, ref: ref, pluginView: view).environmentObject(state)
            let host = NSHostingView(rootView: root)
            window.contentView = host
            let size = view.map { $0.frame.size == .zero ? NSSize(width: 460, height: 320) : $0.frame.size } ?? NSSize(width: 460, height: 360)
            window.setContentSize(NSSize(width: max(420, size.width), height: size.height + 44))
            window.contentMinSize = NSSize(width: 420, height: 240)
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        open[slot] = window
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated {
                state.sound.saveUnitState(target, slot: slot)
                open[slot] = nil
            }
        }
        if let v = cocoaView(unit) { finish(v); return }
        if requestViewController(unit, { vc in DispatchQueue.main.async { finish(vc?.view) } }) { return }
        finish(nil)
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

/// The plug-in window's content: presets, a switch between the plug-in's editor and the parameter list.
struct UnitWindowView: View {
    @EnvironmentObject var state: AppState
    let target: SoundModel.EffectTarget
    let slot: UUID
    let ref: UnitRef
    let pluginView: NSView?
    @State private var showParameters = false
    @State private var message: String?

    var current: UnitRef {
        if let s = state.sound.effects(target).slots.first(where: { $0.id == slot }), case .unit(let r) = s.effect { return r }
        return ref
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                UnitPresetMenu(target: target, slot: slot, current: current.preset, message: $message)
                if state.sound.effects(target).unitsBypassed { Text("Bypassed · Editable").font(.caption).foregroundStyle(.orange) }
                Spacer()
                if pluginView != nil {
                    Picker("", selection: $showParameters) {
                        Text("Plug-in Editor").tag(false)
                        Text("Parameters").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }
            .padding(8)
            if let message {
                HStack { Text(message).font(.caption).foregroundStyle(.secondary); Spacer(); Button("OK") { self.message = nil }.controlSize(.small) }
                    .padding(.horizontal, 8).padding(.bottom, 6)
            }
            Divider()
            if let v = pluginView, !showParameters {
                PluginViewHost(view: v)
            } else {
                ParameterList(slot: slot)
            }
        }
    }
}

struct PluginViewHost: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView {
        let box = NSView(frame: view.frame)
        view.autoresizingMask = [.width, .height]
        view.frame = box.bounds
        box.addSubview(view)
        return box
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// Every parameter of the plug-in as a slider, with search (D-13). Some plug-ins have none.
struct ParameterList: View {
    @EnvironmentObject var state: AppState
    let slot: UUID
    @State private var search = ""
    @State private var params: [UnitParameter] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search parameters", text: $search).textFieldStyle(.roundedBorder)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    let shown = params.matching(search)
                    if params.isEmpty { Text("This plug-in has no adjustable settings.").foregroundStyle(.secondary) }
                    else if shown.isEmpty { Text("No parameters match “\(search)”.").foregroundStyle(.secondary) }
                    ForEach(shown) { p in
                        HStack {
                            Text(p.name).frame(width: 150, alignment: .leading).lineLimit(1).help(p.name)
                            Slider(value: Binding(get: { p.value }, set: { v in
                                state.sound.setUnitParameter(slot: slot, p.id, v)
                                if let i = params.firstIndex(where: { $0.id == p.id }) { params[i].value = v }
                            }), in: p.min...max(p.max, p.min + 0.0001))
                            Text(String(format: "%.2f", p.value) + (p.unit.isEmpty ? "" : " \(p.unit)"))
                                .monospacedDigit().frame(width: 76, alignment: .trailing)
                        }
                    }
                }
            }
        }
        .padding()
        .frame(minWidth: 400, minHeight: 200)
        .onAppear { params = state.sound.unitParameters(slot: slot) }
        // A preset changes the values: read them again when the chain (where the preset is saved) changes.
        .onReceive(state.sound.objectWillChange) { _ in DispatchQueue.main.async { params = state.sound.unitParameters(slot: slot) } }
    }
}
