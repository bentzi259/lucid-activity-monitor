import Foundation

/// How the three Overview pictures turn real fan speeds into motion. One place, so they agree.
///
/// A real fan turns 2,000 to 8,000 times a minute (40 to 130 turns a second): drawn at that speed it would alias into
/// a standing or backwards-turning wheel at 30 and 60 frames a second. So the picture shows two things:
///   1. an APPARENT turn rate that rises with the real rpm but stays slow enough to read (about 0.8 to 1.9 turns a second), and
///   2. MOTION BLUR that carries the real speed: the faster the fan, the more of the blade pitch one "exposure" sweeps over,
///      from separate blades (below one pitch) to a soft stroboscopic disc (a pitch or more).
/// Both are monotonic in rpm. The rotor angle is the integral of the apparent rate over time (see `advance`), so it never jumps
/// when the rpm changes.
public enum FanMotion {
    /// Top speed the mapping is scaled to when a fan reports no maximum (a neutral fallback, not a measurement).
    public static let referenceMaxRPM = 6000.0

    /// Apparent turns per second drawn for a fan at `rpm`: 0 when stopped, 0.30 + 1.6 * rpm/8000 above (2,300 rpm -> 0.76, 7,800 -> 1.87). Never above 2.4.
    public static func apparentRevPerSec(rpm: Double) -> Double {
        guard rpm > 1 else { return 0 }
        return min(2.4, 0.30 + 1.6 * min(1.5, rpm / 8000))
    }

    /// Motion-blur length in blade pitches for a fan at `ratio` of its top speed (0...1): 0.30 at 30% (blades still readable), 0.79 at 84%, 0.95 at the top (a soft disc).
    public static func blurPitches(ratioOfMax r: Double) -> Double {
        0.10 + 0.85 * pow(min(1.1, max(0, r)), 1.2)
    }

    /// Speed of the airflow drawn leaving the fans, in design units per second: 36 at idle, 150 at the top.
    public static func airSpeed(effort e: Double) -> Double { 36 + 114 * min(1, max(0, e)) }

    /// Advance a rotor angle (radians) by `dt` seconds at the apparent rate of `rpm`. Continuous: only the rate changes, never the angle.
    public static func advance(angle: Double, rpm: Double, dt: Double) -> Double {
        (angle + dt * apparentRevPerSec(rpm: rpm) * 2 * .pi).truncatingRemainder(dividingBy: 2 * .pi)
    }
}
