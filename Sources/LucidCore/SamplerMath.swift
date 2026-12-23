import Foundation
import Darwin
import LucidShared

/// Cumulative counters of one process at one moment.
struct CounterSample: Equatable {
    var cpuNs: UInt64
    var energyNJ: UInt64
    var diskBytes: UInt64
    var wakeups: UInt64
    var atNs: UInt64
}

/// Per-second rates between two counter samples. A nil field could not be derived (the counter went backwards).
struct RateSet: Equatable {
    var cpu: Double?       // cores
    var energy: Double?    // watts
    var disk: Double?      // bytes per second
    var wakeups: Double?   // per second
}

/// The Sampler's decisions with no I/O, so they can be tested (see SamplerMathTests).
enum SamplerMath {
    /// Rates from two samples of the same process. nil when time did not advance or CPU time / energy went backwards
    /// (a reused pid, a counter reset): the caller then restarts from the new sample. A disk or wakeup counter that
    /// went backwards only drops that one rate.
    static func rates(from o: CounterSample, to c: CounterSample) -> RateSet? {
        guard c.atNs > o.atNs, c.cpuNs >= o.cpuNs, c.energyNJ >= o.energyNJ else { return nil }
        let dt = Double(c.atNs - o.atNs)
        return RateSet(cpu: Double(c.cpuNs - o.cpuNs) / dt,
                       energy: Double(c.energyNJ - o.energyNJ) / dt,          // nJ per ns = W
                       disk: c.diskBytes >= o.diskBytes ? Double(c.diskBytes - o.diskBytes) * 1e9 / dt : nil,
                       wakeups: c.wakeups >= o.wakeups ? Double(c.wakeups - o.wakeups) * 1e9 / dt : nil)
    }

    /// Helper reading -> counters. nil unless both CPU time and energy are present (a nil field means "could not read",
    /// never 0); disk and wakeup parts that are nil count as 0.
    static func counters(from h: ProcSample, atNs: UInt64) -> CounterSample? {
        guard let cpu = h.cpuTimeNs, let en = h.energyNJ else { return nil }
        return CounterSample(cpuNs: cpu, energyNJ: en,
                             diskBytes: (h.diskBytesRead ?? 0) &+ (h.diskBytesWritten ?? 0),
                             wakeups: (h.idleWakeups ?? 0) &+ (h.interruptWakeups ?? 0), atNs: atNs)
    }

    /// Whole-CPU state after a host_processor_info read. A failed read clears the state: the previous per-core loads
    /// must not stay on screen as if they were live.
    static func hostCPU(read r: (used: Double, loads: [Double])?, previous: (used: Double?, loads: [Double])) -> (used: Double?, loads: [Double]) {
        guard let r else { return (nil, []) }
        return (r.used, r.loads)
    }

    /// What identifies one run of one program: start time (pid reuse), executable UUID (exec), parent (reparent).
    struct Identity: Equatable {
        var startAbsNs: UInt64
        var exec: ExecID
        var ppid: Int32
    }

    enum Change: Equatable { case none, reused, reload }

    /// pid reuse = the start time changed (a different process: drop everything). exec or reparent = same process
    /// with new name/path/parent: reload the static info and keep the counters. A zero start time or UUID means
    /// "not known when cached" and never counts as a change.
    static func change(cached o: Identity, now c: Identity) -> Change {
        if o.startAbsNs != 0, o.startAbsNs != c.startAbsNs { return .reused }
        if (!o.exec.isZero && !c.exec.isZero && o.exec != c.exec) || (c.ppid >= 0 && o.ppid != c.ppid) { return .reload }
        return .none
    }
}

/// The 16-byte Mach-O UUID of the main executable (rusage_info ri_uuid): changes on exec of another binary.
struct ExecID: Equatable {
    var a: UInt64 = 0, b: UInt64 = 0
    var isZero: Bool { a == 0 && b == 0 }
    init() {}
    init(a: UInt64, b: UInt64) { self.a = a; self.b = b }
    init(_ u: uuid_t) {
        var u = u
        (a, b) = withUnsafeBytes(of: &u) { ($0.loadUnaligned(fromByteOffset: 0, as: UInt64.self), $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self)) }
    }
}
