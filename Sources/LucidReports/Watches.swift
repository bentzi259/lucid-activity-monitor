import Foundation
import LucidCore

/// Notices a sensor that this Mac offers but that stopped answering: absent for `failAfter` samples in a row.
/// Reports each sensor once per launch. Pure, so it is tested without a Mac.
public struct SensorWatch: Sendable {
    public let expected: Set<ProblemReport.Sensor>
    public let failAfter: Int
    private var misses: [ProblemReport.Sensor: Int] = [:]
    private var reported: Set<ProblemReport.Sensor> = []

    public init(expected: Set<ProblemReport.Sensor>, failAfter: Int = 45) { self.expected = expected; self.failAfter = failAfter }

    /// Sensors that the always-read sources must deliver on this Mac (the ones read only on demand are left out: their absence is normal).
    public static func expected(from c: Capabilities) -> Set<ProblemReport.Sensor> {
        var s: Set<ProblemReport.Sensor> = []
        if c.fanCount > 0 { s.insert(.fans) }
        if c.batteryPresent { s.insert(.battery) }
        if c.gpuCores != nil { s.insert(.gpuUtilization) }
        return s
    }

    public static func present(_ s: SystemStats) -> Set<ProblemReport.Sensor> {
        var p: Set<ProblemReport.Sensor> = []
        if !s.fans.isEmpty { p.insert(.fans) }
        if s.battery != nil { p.insert(.battery) }
        if s.gpuUtilization != nil { p.insert(.gpuUtilization) }
        return p
    }

    /// Feed one sample; returns sensors that just crossed the threshold.
    public mutating func observe(present: Set<ProblemReport.Sensor>) -> [ProblemReport.Sensor] {
        var failed: [ProblemReport.Sensor] = []
        for s in expected {
            if present.contains(s) { misses[s] = 0; continue }
            misses[s, default: 0] += 1
            if misses[s]! >= failAfter, !reported.contains(s) { reported.insert(s); failed.append(s) }
        }
        return failed.sorted { $0.rawValue < $1.rawValue }
    }
}

/// The helper is approved but does not answer, continuously for `after` seconds. Reports once per launch.
public struct HelperWatch: Sendable {
    public let after: TimeInterval
    private var since: Date?
    private var reported = false
    public init(after: TimeInterval = 600) { self.after = after }

    public mutating func observe(_ h: HelperHealth, now: Date) -> Bool {
        guard h == .enabledNotAnswering else { since = nil; return false }
        if since == nil { since = now }
        if !reported, now.timeIntervalSince(since!) >= after { reported = true; return true }
        return false
    }
}
