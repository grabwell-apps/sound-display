import AppKit
import AppModel
import SoundCore

/// Menu items with their own views, so the quick menu stays open while the user changes things.
@MainActor
enum MenuViews {
    static func volumeItem(state: AppState) -> NSMenuItem {
        let item = NSMenuItem()
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 30))
        let mute = ClosureButton(frame: NSRect(x: 14, y: 5, width: 20, height: 20)) {
            state.sound.setMasterMuted(!state.sound.masterMuted)
        }
        mute.isBordered = false
        mute.image = NSImage(systemSymbolName: state.sound.masterMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", accessibilityDescription: "Mute")
        let slider = ClosureSlider(frame: NSRect(x: 40, y: 5, width: 186, height: 20)) { s in
            state.sound.setMasterVolume(Float(s.doubleValue))
            mute.image = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: "Mute")
        }
        slider.minValue = 0; slider.maxValue = 1
        slider.doubleValue = Double(state.sound.masterVolume)
        slider.isContinuous = true
        slider.setAccessibilityLabel("Group volume")
        v.addSubview(mute); v.addSubview(slider)
        item.view = v
        return item
    }

    static func outputToggle(state: AppState, uid: String) -> NSMenuItem {
        let item = NSMenuItem()
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        let box = ClosureButton(checkboxWithTitle: state.sound.name(uid)) { b in
            state.sound.toggle(uid)
            b.state = state.sound.isSelected(uid) ? .on : .off
        }
        box.frame = NSRect(x: 14, y: 2, width: 220, height: 20)
        box.state = state.sound.isSelected(uid) ? .on : .off
        v.addSubview(box)
        item.view = v
        return item
    }
}

final class ClosureButton: NSButton {
    private var handler: (NSButton) -> Void = { _ in }
    convenience init(frame: NSRect, _ handler: @escaping () -> Void) {
        self.init(frame: frame)
        self.handler = { _ in handler() }
        target = self; action = #selector(fire)
    }
    convenience init(checkboxWithTitle title: String, _ handler: @escaping (NSButton) -> Void) {
        self.init(checkboxWithTitle: title, target: nil, action: nil)
        self.handler = handler
        target = self; action = #selector(fire)
    }
    @objc private func fire() { handler(self) }
}

final class ClosureSlider: NSSlider {
    private var handler: (NSSlider) -> Void = { _ in }
    convenience init(frame: NSRect, _ handler: @escaping (NSSlider) -> Void) {
        self.init(frame: frame)
        self.handler = handler
        target = self; action = #selector(fire)
    }
    @objc private func fire() { handler(self) }
}
