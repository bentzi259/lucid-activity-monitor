import Foundation

/// How often the app samples and repaints. Default: every 2 s (measured, see docs/ENGINE.md; the tables
/// and the Overview already repainted every 2 s, and the sampler costs half as much at 2 s as at 1 s).
/// LUCID_TICK_S overrides it, for measurements only (for example LUCID_TICK_S=1).
enum Cadence {
    static let tickSeconds: Double = {
        if let s = ProcessInfo.processInfo.environment["LUCID_TICK_S"], let v = Double(s), v >= 0.5, v <= 10 { return v }
        return 2
    }()

    /// Ticks between two events that should happen about every `seconds` (at least 1).
    static func ticks(every seconds: Double) -> Int { max(1, Int((seconds / tickSeconds).rounded())) }
}
