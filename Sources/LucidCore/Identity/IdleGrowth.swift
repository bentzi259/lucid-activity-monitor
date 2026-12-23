import Foundation

/// "Idle but heavy": a process that holds a lot of memory and has done nothing for a long time.
public struct IdleInfo: Sendable, Equatable {
    public var since: Date
    public var bytes: UInt64
    public var waiting: Bool
    /// "idle 120 h" / "waiting 45 min"
    public func headline(now: Date) -> String { "\(waiting ? "waiting" : "idle") \(IdentityFormat.duration(now.timeIntervalSince(since)))" }
}

public enum IdleRule {
    public static let minBytes: UInt64 = 150 << 20
    public static let minIdle: TimeInterval = 30 * 60

    /// Claude Code: the status file says idle or waiting since `claudeSince`. Others: no CPU time used since
    /// `quietSince` (what the app has tracked). Busy Claude sessions are never idle, whatever the CPU says.
    public static func evaluate(footprint: UInt64, claudeStatus: String?, claudeSince: Date?, quietSince: Date?, now: Date) -> IdleInfo? {
        guard footprint >= minBytes else { return nil }
        if let st = claudeStatus {
            guard st != "busy", let since = claudeSince, now.timeIntervalSince(since) >= minIdle else { return nil }
            return IdleInfo(since: since, bytes: footprint, waiting: st == "waiting")
        }
        guard let q = quietSince, now.timeIntervalSince(q) >= minIdle else { return nil }
        return IdleInfo(since: q, bytes: footprint, waiting: false)
    }

    /// Only the user's own command-line style processes: never macOS itself, never a helper inside an app
    /// (a browser renderer is quiet by nature) unless a provider named it (Claude, VS Code).
    public static func eligible(path: String, uid: UInt32, ownUID: UInt32, named: Bool) -> Bool {
        guard uid == ownUID else { return false }
        for p in ["/System/", "/usr/", "/bin/", "/sbin/", "/Library/Apple/", "/private/var/db/"] where path.hasPrefix(p) { return false }
        if !named, path.contains(".app/") || path.contains(".app.bundle/") { return false }
        return true
    }
}

public struct Growth: Sendable, Equatable {
    public var mbPerMin: Double
    public var totalMB: Double
    public var minutes: Double
    public var text: String {
        String(format: "growing about %.0f MB/min (+%.0f MB in %.0f min)", max(1, mbPerMin.rounded()), totalMB, minutes)
    }
}

public enum GrowthRule {
    public static let minSamples = 20            // 10 minutes of 30 s samples
    public static let minSlopeMBPerMin = 1.0
    public static let minRiseMB = 40.0

    /// Theil-Sen slope (the median of all pairwise slopes: one jump or one dip does not move it) over the ring.
    /// Flagged only when the slope is clear, the total rise is real and most pairs agree it went up.
    public static func evaluate(_ samples: [(t: TimeInterval, bytes: UInt64)]) -> Growth? {
        guard samples.count >= minSamples, let first = samples.first, let last = samples.last, last.t - first.t >= 600 else { return nil }
        var slopes: [Double] = []
        slopes.reserveCapacity(samples.count * (samples.count - 1) / 2)
        var up = 0
        for i in 0..<samples.count {
            for j in (i + 1)..<samples.count where samples[j].t > samples[i].t {
                let s = (Double(samples[j].bytes) - Double(samples[i].bytes)) / 1_048_576 / ((samples[j].t - samples[i].t) / 60)
                slopes.append(s)
                if s > 0 { up += 1 }
            }
        }
        guard !slopes.isEmpty else { return nil }
        slopes.sort()
        let med = slopes[slopes.count / 2]
        func avg(_ a: ArraySlice<(t: TimeInterval, bytes: UInt64)>) -> Double { a.reduce(0.0) { $0 + Double($1.bytes) } / Double(a.count) }
        let rise = (avg(samples.suffix(3)) - avg(samples.prefix(3))) / 1_048_576
        guard med >= minSlopeMBPerMin, rise >= minRiseMB, Double(up) / Double(slopes.count) >= 0.7 else { return nil }
        return Growth(mbPerMin: med, totalMB: rise, minutes: (last.t - first.t) / 60)
    }
}

/// Per-process memory ring (every 30 s for 30 min) and quiet-time tracking. Array writes only.
public final class InsightTracker: @unchecked Sendable {
    public static let ringCapacity = 60
    private struct Track {
        var startSec: Int
        var ring: [(t: TimeInterval, bytes: UInt64)] = []
        var lastCPUns: UInt64?
        var quietSince: Date
    }
    private var tracks: [Int32: Track] = [:]
    /// CPU time used in one 30 s step below this counts as quiet (0.3% of one core).
    static let activeCPUns: UInt64 = 100_000_000

    public init() {}

    public struct PidInsight: Sendable {
        public var quietSince: Date
        public var growth: Growth?
    }

    /// One pass over the sample. Returns, per tracked pid, since when it has been quiet and whether it grows.
    public func update(_ procs: [ProcessRecord], now: Date) -> [Int32: PidInsight] {
        let t = now.timeIntervalSince1970
        var out: [Int32: PidInsight] = [:]
        var seen = Set<Int32>()
        for p in procs {
            guard let fp = p.footprint, fp >= 50 << 20 else { continue }
            seen.insert(p.pid)
            var tr = tracks[p.pid]
            if tr == nil || tr!.startSec != p.startSec { tr = Track(startSec: p.startSec, quietSince: now) }
            if let c = p.cumCPUns {
                if let prev = tr!.lastCPUns, c &- prev > Self.activeCPUns { tr!.quietSince = now }
                tr!.lastCPUns = c
            }
            tr!.ring.append((t, fp))
            if tr!.ring.count > Self.ringCapacity { tr!.ring.removeFirst(tr!.ring.count - Self.ringCapacity) }
            tracks[p.pid] = tr
            out[p.pid] = PidInsight(quietSince: tr!.quietSince, growth: GrowthRule.evaluate(tr!.ring))
        }
        for k in tracks.keys where !seen.contains(k) { tracks[k] = nil }
        return out
    }
}
