import Foundation
import LucidCore
import LucidDesign
import LucidInsight

// The data side of "Holographic vitals": what the real Snapshot says, mapped to the numbers the scene uses.
// Pure Swift (no Metal, no AppKit) so the mapping is testable. Every encoding comes from a real field:
//   lane beat height      <- that app's CPU cores (the beat SHAPE is the design; the HEIGHT is the data)
//   lane trace, last 9 s  <- GroupRecord.cpuHistory (one value per second), replayed into the sweep when the picture opens
//   lane label / tooltip  <- cores, share of the Mac, memory footprint, process count, 60 s range, busiest process
//   neuron firing speed   <- the lane's CPU cores
//   vital rings + cards   <- cpuCoresUsed / total, SystemMemory.used / total (+ pressure level), swap MiB, summed net bytes/s
//   sparklines            <- VitalsHistory: one value per sample, the last 60 s (kept by the model on every sample)
//   cooling strip         <- the busiest fan: ring = effort (idle speed to top speed), rotor = real rpm, trace = share of top speed, 60 s
//   cascade               <- a CPU jump of 0.3 cores or more (SampleDiffer), from the lane of that process to the vitals
// Nothing is invented: a value that could not be read (nil) is shown as a dash and drawn as zero.

public struct VProc: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let pid: Int32
    public let footprint: UInt64?
    public let cpuCores: Double?
    public init(id: String, name: String, pid: Int32, footprint: UInt64?, cpuCores: Double?) {
        self.id = id; self.name = name; self.pid = pid; self.footprint = footprint; self.cpuCores = cpuCores
    }
}

public struct VLane: Equatable, Sendable, Identifiable {
    /// Group id, or "other".
    public let id: String
    /// The app this lane can select (nil for the "Other processes" lane).
    public let appID: String?
    public let name: String
    public let cores: Double
    public let footprint: UInt64?
    public let processCount: Int
    /// CPU cores, one value per second, oldest first (GroupRecord.cpuHistory; summed for Other).
    public let history: [Float]
    /// Busiest first, at most `VitalsMapping.procsKept`.
    public let procs: [VProc]
    public init(id: String, appID: String?, name: String, cores: Double, footprint: UInt64?, processCount: Int, history: [Float], procs: [VProc]) {
        self.id = id; self.appID = appID; self.name = name; self.cores = cores; self.footprint = footprint
        self.processCount = processCount; self.history = history; self.procs = procs
    }
}

/// Keeps the lanes steady: an app keeps its lane while it stays among the busiest eight, so lanes do not swap places every sample.
public struct VitalsLaneKeeper: Sendable {
    public private(set) var slots: [String] = []
    public init() {}

    public mutating func choose(_ groups: [GroupRecord], named: Int = VitalsMapping.namedLanes) -> [String] {
        let ranked = groups.filter { $0.kind != .other }.sorted { ($0.cpuCores ?? 0) > ($1.cpuCores ?? 0) }
        let top = Set(ranked.prefix(named + 3).map(\.id))
        let alive = Set(ranked.map(\.id))
        var next = slots.filter { alive.contains($0) && top.contains($0) }
        for g in ranked where next.count < named && !next.contains(g.id) { next.append(g.id) }
        slots = Array(next.prefix(named))
        return slots
    }
}

/// The last minute of the four vitals, one value per sample (about every 2 s). NaN = could not be read.
public struct VitalsHistory: Equatable, Sendable {
    public static let capacity = 30
    public private(set) var cpu: [Double] = []     // fraction of all cores busy, 0...1
    public private(set) var memory: [Double] = []  // fraction of RAM used, 0...1
    public private(set) var gpu: [Double] = []     // GPU busy share, 0...1
    public private(set) var net: [Double] = []     // bytes/s, in + out
    public private(set) var fan: [Double] = []     // busiest fan's speed as a share of its top speed, 0...1 (empty without fans)
    public init() {}

    public mutating func push(_ s: Snapshot) {
        func put(_ h: inout [Double], _ v: Double?) { h.append(v ?? .nan); if h.count > Self.capacity { h.removeFirst(h.count - Self.capacity) } }
        let total = s.system.cpuCoresTotal > 0 ? s.system.cpuCoresTotal : ProcessInfo.processInfo.activeProcessorCount
        put(&cpu, s.system.cpuCoresUsed.map { clampD($0 / Double(total), 0, 1) })
        put(&memory, s.memory.total > 0 ? Double(s.memory.used) / Double(s.memory.total) : nil)
        put(&gpu, s.system.gpuUtilization.map { clampD($0 / 100, 0, 1) })
        put(&net, VitalsMapping.netTotal(s))
        if s.system.fans.isEmpty { fan = [] } else { put(&fan, s.system.fans.map(\.ratioOfMax).max()) }
    }
    public func series(_ i: Int) -> [Double] { [cpu, memory, gpu, net, fan][i] }
}

public struct VitalsInput: Equatable, Sendable {
    /// Up to 5 named lanes, then "Other processes".
    public var lanes: [VLane] = []
    public var memUsed: UInt64? = nil
    public var memTotal: UInt64 = 0
    public var pressureLevel = 1
    public var coresUsed: Double? = nil
    public var coresTotal = 0
    public var swapUsedMiB: Double? = nil
    public var swapTotalMiB: Double = 0
    public var netIn: Double? = nil
    public var netOut: Double? = nil
    public var processCount = 0
    /// The GPU (nil or not available: its card reads "not readable"). Set by the model from its tracker; `init` fills it from the one snapshot.
    public var gpu: GPUState? = nil
    /// The disk (nil = not read: no storage line). Set by the model from StorageModel.
    public var storage: StoragePicture? = nil
    /// process id -> lane index (to route a CPU-spike pulse, which names a process, to its lane).
    public var laneOfProcess: [String: Int] = [:]
    public var history = VitalsHistory()
    /// The fans (nil or `hasFans == false`: no cooling strip). Set by the model from its FanTracker.
    public var cooling: CoolingState? = nil
    public init() {}

    public init(_ s: Snapshot, keeper: inout VitalsLaneKeeper, history: VitalsHistory) {
        self.history = history
        let ids = keeper.choose(s.groups)
        var byID: [String: GroupRecord] = [:]
        for g in s.groups { byID[g.id] = g }
        func procs(_ ps: [ProcessRecord]) -> [VProc] {
            ps.sorted { ($0.cpuCores ?? 0) > ($1.cpuCores ?? 0) }.prefix(VitalsMapping.procsKept).map {
                VProc(id: $0.id, name: $0.name, pid: $0.pid, footprint: $0.footprint, cpuCores: $0.cpuCores)
            }
        }
        for (i, id) in ids.enumerated() {
            guard let g = byID[id] else { continue }
            lanes.append(VLane(id: g.id, appID: g.id, name: g.name, cores: g.cpuCores ?? 0, footprint: g.footprint, processCount: g.processes.count,
                               history: g.cpuHistory, procs: procs(g.processes)))
            for p in g.processes { laneOfProcess[p.id] = i }
        }
        let rest = s.groups.filter { !ids.contains($0.id) }
        let oi = lanes.count
        var hist: [Float] = []
        var fp: UInt64?, cores = 0.0, n = 0
        var all: [ProcessRecord] = []
        for g in rest {
            cores += g.cpuCores ?? 0; n += g.processes.count
            if let f = g.footprint { fp = (fp ?? 0) + f }
            all += g.processes
            for p in g.processes { laneOfProcess[p.id] = oi }
            hist = VitalsMapping.addAligned(hist, g.cpuHistory)
        }
        lanes.append(VLane(id: "other", appID: nil, name: "Other processes", cores: cores, footprint: fp, processCount: n, history: hist, procs: procs(all)))

        if s.memory.total > 0 { memUsed = s.memory.used; memTotal = s.memory.total; swapUsedMiB = s.memory.swapUsedMiB; swapTotalMiB = s.memory.swapTotalMiB }
        else { memTotal = ProcessInfo.processInfo.physicalMemory }
        pressureLevel = s.memory.total > 0 ? s.memory.pressureLevel : 1
        coresUsed = s.system.cpuCoresUsed
        coresTotal = s.system.cpuCoresTotal > 0 ? s.system.cpuCoresTotal : ProcessInfo.processInfo.activeProcessorCount
        netIn = VitalsMapping.sum(s) { $0.netInBytesPerSec }; netOut = VitalsMapping.sum(s) { $0.netOutBytesPerSec }
        processCount = s.processCount
        gpu = GPUState.instant(s)
    }
}

@inline(__always) func clampD(_ x: Double, _ a: Double, _ b: Double) -> Double { min(b, max(a, x)) }

public enum VitalsMapping {
    public static let namedLanes = 5
    public static let procsKept = 8

    /// Lane colours (cyan, violet, amber, pink, mint, then Other) and the tissue behind the vitals.
    public static let laneColors: [SIMD3<Float>] = [[0.31, 0.84, 1.0], [0.56, 0.48, 1.0], [1.0, 0.69, 0.27], [1.0, 0.43, 0.82], [0.24, 0.9, 0.74], [0.60, 0.70, 0.95]]
    public static let tissueColor = SIMD3<Float>(0.45, 0.70, 1.0)
    /// CPU, Memory (replaced by the pressure colour), GPU, Network. (Swap is a line of the Memory card.)
    public static let ringColors: [SIMD3<Float>] = [[0.31, 0.84, 1], [0.30, 0.92, 0.62], [1.0, 0.42, 0.74], [0.62, 0.55, 1]]
    public static func pressureColor(_ level: Int) -> SIMD3<Float> { level >= 4 ? [1, 0.36, 0.42] : (level >= 2 ? [1, 0.72, 0.30] : [0.30, 0.92, 0.62]) }
    public static func pressureName(_ level: Int) -> String { level >= 4 ? "critical" : (level >= 2 ? "warning" : "normal") }

    /// Beat height 0...1.2 from a lane's CPU cores (2.2 cores = a full beat).
    public static func amplitude(cores: Double) -> Double { pow(clampD(cores / 2.2, 0, 1.2), 0.5) }
    /// How often the lane's neurons fire (per second).
    public static func fireRate(cores: Double) -> Double { 0.1 + 1.35 * max(0, cores).squareRoot() }
    public static func share(cores: Double, of total: Int) -> Double { total > 0 ? cores / Double(total) * 100 : 0 }
    public static func percentText(_ p: Double) -> String { p < 0.5 ? "<1" : "\(Int(p.rounded()))" }

    public static func sum(_ s: Snapshot, _ f: (GroupRecord) -> Double?) -> Double? {
        var t: Double?
        for g in s.groups { if let v = f(g) { t = (t ?? 0) + v } }
        return t
    }
    public static func netTotal(_ s: Snapshot) -> Double? {
        let i = sum(s) { $0.netInBytesPerSec }, o = sum(s) { $0.netOutBytesPerSec }
        if i == nil && o == nil { return nil }
        return (i ?? 0) + (o ?? 0)
    }

    /// Adds two per-second histories, aligned at the newest end.
    public static func addAligned(_ a: [Float], _ b: [Float]) -> [Float] {
        let n = max(a.count, b.count)
        guard n > 0 else { return [] }
        var out = [Float](repeating: 0, count: n)
        for (i, v) in a.enumerated() { out[n - a.count + i] += v }
        for (i, v) in b.enumerated() { out[n - b.count + i] += v }
        return out
    }

    /// The value `secondsAgo` before the newest of a per-second history (linear between seconds; the oldest value before that).
    public static func value(_ h: [Float], secondsAgo: Double) -> Float? {
        guard !h.isEmpty else { return nil }
        let x = Double(h.count - 1) - max(0, secondsAgo)
        if x <= 0 { return h[0] }
        let i = Int(x), f = Float(x - Double(i))
        return i + 1 < h.count ? h[i] * (1 - f) + h[i + 1] * f : h[h.count - 1]
    }

    /// Min and max of the readable values (nil when none).
    public static func range(_ v: [Double]) -> (lo: Double, hi: Double)? {
        let ok = v.filter { !$0.isNaN }
        guard let lo = ok.min(), let hi = ok.max() else { return nil }
        return (lo, hi)
    }

    /// The four ring values 0...1 (nil = not read): CPU busy, memory used, GPU busy, network against the 60 s peak.
    public static func ringValues(_ i: VitalsInput) -> [Double?] {
        let cpu = i.coresUsed.flatMap { c in i.coresTotal > 0 ? clampD(c / Double(i.coresTotal), 0, 1) : nil }
        let mem = i.memUsed.flatMap { u in i.memTotal > 0 ? clampD(Double(u) / Double(i.memTotal), 0, 1) : nil }
        let gpu = i.gpu.flatMap { $0.available ? clampD($0.ratio, 0, 1) : nil }
        var net: Double?
        if i.netIn != nil || i.netOut != nil {
            let now = (i.netIn ?? 0) + (i.netOut ?? 0)
            let peak = max(now, range(i.history.net)?.hi ?? 0)
            net = peak > 0 ? clampD(now / peak, 0, 1) : 0
        }
        return [cpu, mem, gpu, net]
    }

    // MARK: the cooling strip

    /// Strength of the whole strip, 0...1: 0 without fans, about 0.3 with idle fans, 1 when they work hard.
    public static func fanGain(_ c: CoolingState?) -> Double {
        guard let c, c.hasFans else { return 0 }
        let t = clampD((c.effort - 0.05) / 0.65, 0, 1)
        return 0.3 + 0.7 * t * t * (3 - 2 * t)
    }
    /// Rotors drawn: one per fan, at most two.
    public static func fanCount(_ c: CoolingState?) -> Int { guard let c, c.hasFans else { return 0 }; return min(2, max(1, c.fans.count)) }
    /// Per-fan numbers for rotor `i` (nil without such a fan): rpm, effort (0 at the idle speed, 1 at the top), share of the top speed, target effort and target share of the top speed.
    public static func fanRotor(_ c: CoolingState?, _ i: Int) -> (rpm: Double, effort: Double, ratio: Double, target: Double, targetRatio: Double)? {
        guard let c, c.hasFans else { return nil }
        guard i < c.fans.count else { return i == 0 ? (c.rpm, c.effort, c.ratioOfMax, c.effort, c.ratioOfMax) : nil }
        let f = c.fans[i]
        let t = f.target ?? f.actual
        return (f.actual, f.effort, clampD(f.ratioOfMax, 0, 1), f.max > f.min ? clampD((t - f.min) / (f.max - f.min), 0, 1) : 0, f.max > 0 ? clampD(t / f.max, 0, 1) : 0)
    }
    /// The fan's idle speed as a share of its top speed (the bottom of the band behind the trace).
    public static func fanIdleRatio(_ c: CoolingState?) -> Double {
        guard let f = c?.fans.first, f.max > 0 else { return 0.3 }
        return clampD(f.min / f.max, 0, 1)
    }
    /// The Cooling card's words. Big: the busiest fan's rpm. Sub: "Fans working \u{00B7} 31% of max".
    public static func fanSub(_ c: CoolingState) -> String {
        let h = c.headline.replacingOccurrences(of: " to cool the Mac", with: "").replacingOccurrences(of: " speed", with: "")
        return "\(h) \u{00B7} \(c.percentOfMax)% of max"
    }
    /// The Cooling card's 60 s line, like the other cards: "2.9k\u{2013}6.6k rpm" (rpm = share of the top speed x the top speed; no seconds, the title row is short); "" until there are two samples.
    public static func fanRange(_ series: [Double], top: Double) -> String {
        guard series.count >= 2, let r = range(series), top > 0 else { return "" }
        func k(_ v: Double) -> String { String(format: "%.1fk", v * top / 1000) }
        return k(r.lo) + "\u{2013}" + k(r.hi) + " rpm"
    }
    /// Ring colour: cool blue, turning warm only at the top of the range.
    public static func fanColor(_ c: CoolingState?) -> SIMD3<Float> {
        let w = Float(clampD(((c?.effort ?? 0) - 0.7) / 0.3, 0, 1))
        return SIMD3(0.36 + 0.64 * w, 0.80 - 0.22 * w, 1.0 - 0.64 * w)
    }

    /// The headline: "CPU 33% busy · Code is using 10% of the Mac", and the memory line.
    public struct Answer: Equatable, Sendable {
        public var cpuPercent: Int?
        public var topName: String?
        public var topShare: String?
        public var topLane: Int?
        public var memPercent: Int?
        public var pressure: String
        public var swapText: String?
        public var processes: Int
        /// Only when the GPU matters (busy or heavy): its percent, top user and share; `gpuLeads` = busier than the CPU.
        public var gpuPercent: Int? = nil
        public var gpuApp: String? = nil
        public var gpuShare: String? = nil
        public var gpuLeads = false
    }
    public static func answer(_ i: VitalsInput) -> Answer {
        let cpu = i.coresUsed.flatMap { c in i.coresTotal > 0 ? Int(clampD(c / Double(i.coresTotal) * 100, 0, 100).rounded()) : nil }
        let named = i.lanes.enumerated().filter { $0.element.appID != nil && $0.element.cores > 0.05 }
        let top = named.max { $0.element.cores < $1.element.cores }
        let mem = ringValues(i)[1].map { Int(($0 * 100).rounded()) }
        var swap: String?
        if let u = i.swapUsedMiB { swap = i.swapTotalMiB > 0 ? "swap \(Fmt.mib(u)) of \(Fmt.mib(i.swapTotalMiB))" : "no swap in use" }
        var a = Answer(cpuPercent: cpu, topName: top?.element.name, topShare: top.map { percentText(share(cores: $0.element.cores, of: i.coresTotal)) },
                      topLane: top?.offset, memPercent: mem, pressure: pressureName(i.pressureLevel), swapText: swap, processes: i.processCount)
        if let g = i.gpu, g.available, g.level >= .busy {
            a.gpuPercent = Int(g.busy.rounded()); a.gpuApp = g.top?.name; a.gpuShare = g.top.map { GPUText.percent($0.percent) }
            a.gpuLeads = g.busy > Double(cpu ?? -1)
        }
        return a
    }

    /// "<n> B/s" style rate (same steps as Fmt.bytes).
    public static func rateText(_ bps: Double) -> String { Fmt.rate(bps) }
}
