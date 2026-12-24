import Foundation
import SoundCore

/// L-10: macOS itself is sending sound to an AirPlay receiver (chosen in Control Center or System Settings), so the
/// AirPlay output plays alone. The app suggests playing it together with the Mac's other outputs in its own group
/// (M10), lined up, and says what that needs.
public struct AirPlaySuggestion: Equatable, Sendable {
    /// macOS's AirPlay output.
    public var uid: String
    /// The receiver's name ("Living Room").
    public var receiver: String
    /// The outputs it would play with: the group before AirPlay took over, else the first other connected output.
    public var partners: [String]
    /// What's missing before the suggestion can be followed (shown under it).
    public var needs: [String]
    public var canUse: Bool { !partners.isEmpty }

    public var text: String {
        "macOS is playing to “\(receiver)” over AirPlay, on its own. Play it here together with your other speakers instead: they wait for AirPlay so everything stays in time."
    }
}

public extension SoundModel {
    var airPlaySuggestion: AirPlaySuggestion? {
        guard let uid = systemAirPlay, activeGroup == [uid], airPlaySuggestionDismissed != uid,
              device(uid)?.transport == .airPlay else { return nil }
        let local = visibleOutputs.filter { $0.transport != .airPlay && $0.uid != uid }.map(\.uid)
        let before = settings.previousGroup.filter { isConnected($0) && $0 != uid && device($0)?.transport != .airPlay }
        let partners = before.isEmpty ? Array(local.prefix(1)) : before
        var needs: [String] = []
        if partners.isEmpty { needs.append("Connect a speaker or headphones first: AirPlay plays alongside at least one output on this Mac.") }
        if !canProcess { needs.append("Lining the speakers up with AirPlay needs System Audio Recording (Settings › Permissions). Without it they play together, but not in time.") }
        return AirPlaySuggestion(uid: uid, receiver: name(uid), partners: partners, needs: needs)
    }

    /// "Play Together": the AirPlay output joins the outputs it was playing with before (or the first other output).
    @discardableResult func useAirPlayInGroup() -> Bool {
        guard let s = airPlaySuggestion, s.canUse else { return false }
        settings.previousGroup = []
        systemAirPlay = nil
        setGroup(s.partners + [s.uid])
        return true
    }

    /// "Not Now": hides the suggestion for this output until the app quits.
    func dismissAirPlaySuggestion() {
        objectWillChange.send()
        airPlaySuggestionDismissed = systemAirPlay
    }

    // MARK: L-11 apps on output rows

    /// Listed apps sent straight to this output (their own route), shown on its row with their own volume.
    func appsRouted(to uid: String) -> [AppAudio] { apps.filter { $0.settings.route == uid } }

    /// An app (listed now, or remembered with its route) plays on this output on its own.
    func carriesAppAudio(_ uid: String) -> Bool {
        settings.apps.contains { !$0.value.ignored && $0.value.route == uid }
    }

    /// Hides an output from the lists, unless an app plays on it on its own (it would be hidden by accident, L-11).
    /// Returns false, with a notice saying why, when it stays.
    @discardableResult func hideOutput(_ uid: String) -> Bool {
        if carriesAppAudio(uid) {
            let names = settings.apps.filter { !$0.value.ignored && $0.value.route == uid }.keys
                .map { id in apps.first { $0.bundleID == id }?.name ?? id }.sorted()
            notice = "\(name(uid)) stays listed: \(names.joined(separator: ", ")) \(names.count == 1 ? "plays" : "play") on it. Send \(names.count == 1 ? "that app" : "those apps") back to the selected outputs first."
            return false
        }
        edit(uid) { $0.hidden = true }
        return true
    }

    // MARK: O-05 saved effects that can't be read

    /// Effects in the saved sound settings that couldn't be read (skipped, kept as they were).
    var unreadableEffectCount: Int {
        settings.devices.values.reduce(0) { $0 + $1.effects.unreadable.count } + settings.apps.values.reduce(0) { $0 + $1.effects.unreadable.count }
    }
    /// The saved sound settings (outputs, apps and their effects) couldn't be read at all: they're left untouched
    /// and changes aren't saved.
    var settingsBlocked: Bool { store.isBlocked }
    /// The user's choice after `settingsBlocked`: save the current settings over what couldn't be read.
    func startFreshSettings() {
        objectWillChange.send()
        store.startFresh(with: settings)
    }
}
