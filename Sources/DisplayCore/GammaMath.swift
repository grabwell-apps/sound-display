// Adapted from Crisp (https://github.com/didriksg/crisp, MIT licence, © 2026 Didrik Galteland; portions from FreeDisplay, MIT). See ThirdPartyNotices.
//
// One combined gamma state per display: software dimming and gamma "upscaling" (brightness above 100% on
// HDR monitors) share the display's transfer table, so they are multiplied into one table rather than
// written separately (each write would wipe the other). Pure math, unit-tested.

import Foundation

struct GammaState: Equatable {
    /// 1 = normal, 0 = black.
    var dim: Double = 1
    /// Brightness above 100% as a light multiplier: 1 = off, 2 = twice the light. Lifts the table past 1.0,
    /// which a display in HDR mode turns into extra brightness (an SDR display just clips it).
    var upscale: Double = 1

    var isNeutral: Bool { abs(dim - 1) < 0.0001 && abs(upscale - 1) < 0.0001 }
    /// What every entry is multiplied by.
    var gain: Double { max(0, min(1, dim)) * GammaMath.tableScale(forLight: upscale) }
    /// Highest value an entry may take: 1.0, or the boosted top while upscaling.
    var ceiling: Double { GammaMath.tableScale(forLight: upscale) }
}

enum GammaMath {
    static let tableSize = 256
    /// Table values are gamma-encoded; light goes as value^2.2, so k× the light needs the table × k^(1/2.2).
    static let displayGamma = 2.2

    /// The table multiplier that gives `factor`× the light (never below 1).
    static func tableScale(forLight factor: Double) -> Double {
        guard factor.isFinite, factor > 1 else { return 1 }
        return pow(factor, 1 / displayGamma)
    }

    /// A straight 0…1 ramp: the table every factory profile uses.
    static func identity(size: Int = tableSize) -> [Float] {
        guard size > 1 else { return [0] }
        return (0..<size).map { Float($0) / Float(size - 1) }
    }

    /// The table to write: the display's own table (its calibration), scaled by the state's gain and
    /// clamped to 0…ceiling.
    static func table(base: [Float], state: GammaState) -> [Float] {
        let gain = state.gain, ceiling = state.ceiling
        return base.map { Float(max(0, min(ceiling, Double($0) * gain))) }
    }
}
