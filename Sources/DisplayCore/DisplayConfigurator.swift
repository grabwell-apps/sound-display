// Adapted from Crisp (https://github.com/didriksg/crisp, MIT licence, © 2026 Didrik Galteland; portions from FreeDisplay, MIT). See ThirdPartyNotices.
//
// Changes that go through a display-configuration transaction (CGBeginDisplayConfiguration →
// configure → CGCompleteDisplayConfiguration): switching modes (public and hidden HiDPI ones), choosing
// the main display, and switching a display off and on without unplugging it.

import Foundation
import CoreGraphics
import CPrivate

enum DisplayConfigurator {
    /// Runs one transaction; cancels it if any step fails.
    private static func transaction(_ scope: CGConfigureOption, _ body: (CGDisplayConfigRef) -> CGError) -> Bool {
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let cfg = config else { return false }
        guard body(cfg) == .success else { CGCancelDisplayConfiguration(cfg); return false }
        return CGCompleteDisplayConfiguration(cfg, scope) == .success
    }

    /// Public modes go through CGConfigureDisplayWithDisplayMode; a mode the public list hides (a GPU-scaled
    /// HiDPI variant), or one the public call refuses, goes through CGSConfigureDisplayMode with the same
    /// number. A user's choice on a real display is kept across logins; a virtual display's only for now.
    static func setMode(_ id: CGDirectDisplayID, modeID: Int32, permanent: Bool) -> Bool {
        let scope: CGConfigureOption = permanent ? .permanently : .forSession
        if let mode = DisplayReaders.cgModes(id).first(where: { $0.ioDisplayModeID == modeID }),
           transaction(scope, { CGConfigureDisplayWithDisplayMode($0, id, mode, nil) }) {
            return true
        }
        return transaction(scope) { gsd_configure_display_mode($0, id, modeID) }
    }

    /// Makes `target` the main display by moving it to (0, 0) and shifting every other display by the same
    /// amount, so the arrangement keeps its shape. Mirror targets follow their source and are left alone.
    static func setMain(_ target: CGDirectDisplayID, among displays: [CGDirectDisplayID]) -> Bool {
        let origin = CGDisplayBounds(target).origin
        let movable = displays.filter { CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
        guard movable.contains(target) else { return false }
        return transaction(.permanently) { cfg in
            for id in movable {
                let o = CGDisplayBounds(id).origin
                let err = CGConfigureDisplayOrigin(cfg, id, Int32(o.x - origin.x), Int32(o.y - origin.y))
                if err != .success { return err }
            }
            return .success
        }
    }

    /// Moves one display in the arrangement; macOS fixes up overlaps and gaps itself when it commits.
    static func setOrigin(_ id: CGDirectDisplayID, x: Int32, y: Int32) -> Bool {
        transaction(.permanently) { CGConfigureDisplayOrigin($0, id, x, y) }
    }

    /// Switches a display off or on with SLSConfigureDisplayEnabled, committed permanently (what makes a
    /// disconnect stick). The caller must make sure DDC is idle first.
    static func setEnabled(_ id: CGDirectDisplayID, _ enabled: Bool) -> Bool {
        transaction(.permanently) { gsd_configure_display_enabled($0, id, enabled) }
    }
}
