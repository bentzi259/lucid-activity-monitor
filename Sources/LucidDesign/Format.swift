import Foundation

/// Number formatting. Plain functions, no formatter objects, so a 1 Hz refresh stays cheap.
public enum Fmt {
    public static let unavailable = "\u{2014}"
    public static let unavailableTip = "needs the root helper"

    public static func bytes(_ b: UInt64) -> String {
        let d = Double(b)
        if d >= 1_073_741_824 { return String(format: d >= 10_737_418_240 ? "%.0f GB" : "%.1f GB", d / 1_073_741_824) }
        if d >= 1_048_576 { return String(format: d >= 104_857_600 ? "%.0f MB" : "%.1f MB", d / 1_048_576) }
        if d >= 1024 { return String(format: "%.0f KB", d / 1024) }
        return "\(b) B"
    }

    public static func cores(_ c: Double) -> String {
        if c < 0.005 { return "idle" }
        if c < 1 { return String(format: "%.2f cores", c) }
        return String(format: "%.1f cores", c)
    }

    public static func watts(_ w: Double) -> String {
        // 0.01 W steps: finer values flicker every second and only add noise
        if w < 0.005 { return "0 W" }
        return String(format: w >= 10 ? "%.1f W" : "%.2f W", w)
    }

    public static func age(since startSec: Int, now: Int) -> String {
        guard startSec > 0 else { return unavailable }
        let s = max(0, now - startSec)
        if s >= 86_400 { return "\(s / 86_400) d \((s % 86_400) / 3600) h" }
        if s >= 3600 { return "\(s / 3600) h \((s % 3600) / 60) m" }
        if s >= 60 { return "\(s / 60) m \(s % 60) s" }
        return "\(s) s"
    }

    public static func mib(_ v: Double) -> String {
        v >= 1024 ? String(format: "%.1f GB", v / 1024) : String(format: "%.0f MB", v)
    }

    /// Bytes per second in decimal units (1 MB/s = 1,000,000 B/s), the way macOS and network gear show transfer rates. The one
    /// rate format for every page; sizes (`bytes`) stay binary like Activity Monitor's memory columns.
    public static func rate(_ bps: Double) -> String {
        if bps < 1 { return "0 B/s" }
        if bps >= 1e6 { return String(format: bps >= 1e8 ? "%.0f MB/s" : "%.1f MB/s", bps / 1e6) }
        if bps >= 1e3 { return String(format: "%.0f KB/s", bps / 1e3) }
        return String(format: "%.0f B/s", bps)
    }

    public static func percent(_ p: Double) -> String {
        if p < 0.05 { return "0%" }
        return String(format: p >= 10 ? "%.0f%%" : "%.1f%%", p)
    }

    // MARK: shown values, for sorting
    // Each maps a value to the number its formatter above shows: two values with the same text get the same
    // number. A table sorted on these keeps rows that show the same number in a stable (name) order, instead of
    // swapping them on noise below the last digit (without it, 140-210 of ~700 rows changed place on each
    // 2 s re-sort of the Processes view by CPU). Keep them in step with the formatters.

    /// `v / scale` rounded to `decimals` like printf does it (ties to even: whole bytes hit ties often), times `scale`.
    @inline(__always) private static func step(_ v: Double, _ scale: Double, _ decimals: Int) -> Double {
        let p = decimals == 0 ? 1.0 : (decimals == 1 ? 10.0 : 100.0)
        return (v / scale * p).rounded(.toNearestOrEven) / p * scale
    }

    public static func shownCores(_ c: Double) -> Double { c < 0.005 ? 0 : (c < 1 ? step(c, 1, 2) : step(c, 1, 1)) }
    public static func shownWatts(_ w: Double) -> Double { w < 0.005 ? 0 : (w >= 10 ? step(w, 1, 1) : step(w, 1, 2)) }
    public static func shownPercent(_ p: Double) -> Double { p < 0.05 ? 0 : (p >= 10 ? step(p, 1, 0) : step(p, 1, 1)) }
    public static func shownBytes(_ b: UInt64) -> Double {
        let d = Double(b)
        if d >= 1_073_741_824 { return step(d, 1_073_741_824, d >= 10_737_418_240 ? 0 : 1) }
        if d >= 1_048_576 { return step(d, 1_048_576, d >= 104_857_600 ? 0 : 1) }
        if d >= 1024 { return step(d, 1024, 0) }
        return d
    }
    public static func shownRate(_ bps: Double) -> Double {
        if bps < 1 { return 0 }
        if bps >= 1e6 { return step(bps, 1e6, bps >= 1e8 ? 0 : 1) }
        if bps >= 1e3 { return step(bps, 1e3, 0) }
        return step(bps, 1, 0)
    }

    /// Tooltip for a value that could not be read, by metric.
    public static let unavailableTipGeneric = "not available for this process"
}
