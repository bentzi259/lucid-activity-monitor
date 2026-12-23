import Foundation
import LucidCore
import LucidDesign
import LucidInsight

// The data side of the Neural cosmos: what the real Snapshot says, mapped to the numbers the scene uses.
// Pure Swift (no Metal, no AppKit) so the mapping is testable. Every encoding comes from a real field:
//   distance from the well      <- app memory footprint (relative to the largest app shown)
//   well depth and body size    <- memory footprint (body also pulls a small dent of its own)
//   orbit speed, trail, glow    <- app CPU cores over the last sample
//   horizon colour              <- kern.memorystatus_vm_pressure_level (1 normal, 2 warning, 4 critical)
//   well strength               <- system memory used / total
//   violet filaments            <- apps whose per-second CPU history rose and fell together (Pearson r), from GroupRecord.cpuHistory
//   light pulse                 <- a CPU jump of 0.3 cores or more (SampleDiffer), runs along the filaments to that app
//   moons (when focused)        <- that app's processes: size = footprint, speed = CPU cores
//   cool-blue airflow           <- the fans: strength and speed follow the busiest fan's effort (idle = almost invisible); the horizon
//                                  colour is cooled a little by the same amount, but it stays the memory-pressure colour
// Nothing is invented: a value that could not be read (nil) is left out and shown as a dash.

public struct CosmosProc: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let pid: Int32
    public let footprint: UInt64?
    public let cpuCores: Double?
    public init(id: String, name: String, pid: Int32, footprint: UInt64?, cpuCores: Double?) {
        self.id = id; self.name = name; self.pid = pid; self.footprint = footprint; self.cpuCores = cpuCores
    }
}

public struct CosmosApp: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let isApp: Bool
    public let footprint: UInt64
    public let cpuCores: Double?
    public let processCount: Int
    /// CPU cores, one value per second, oldest first (GroupRecord.cpuHistory).
    public let cpuHistory: [Float]
    /// Largest processes first (only kept for the apps that can be shown).
    public let procs: [CosmosProc]
    public init(id: String, name: String, isApp: Bool, footprint: UInt64, cpuCores: Double?, processCount: Int, cpuHistory: [Float], procs: [CosmosProc]) {
        self.id = id; self.name = name; self.isApp = isApp; self.footprint = footprint; self.cpuCores = cpuCores
        self.processCount = processCount; self.cpuHistory = cpuHistory; self.procs = procs
    }
}

public struct CosmosInput: Equatable, Sendable {
    /// Apps with a readable footprint, largest first.
    public var apps: [CosmosApp] = []
    public var memUsed: UInt64? = nil
    public var memTotal: UInt64 = 0
    public var pressureLevel = 1
    public var coresUsed: Double? = nil
    public var coresTotal = 0
    public var processCount = 0
    /// process id -> app id (to route a CPU-spike pulse, which names a process, to its app).
    public var appOfProcess: [String: String] = [:]
    /// The fans (nil or `hasFans == false`: no airflow). Set by the model from its FanTracker.
    public var cooling: CoolingState? = nil
    /// The GPU (nil or not available: no aurora). Set by the model from its tracker; `init(_ s:)` fills it from the one snapshot.
    public var gpu: GPUState? = nil
    /// The disk (nil = not read: nothing is drawn for it). Set by the model from StorageModel.
    public var storage: StoragePicture? = nil
    public init() {}

    public init(_ s: Snapshot, shown: Int = CosmosMapping.shown) {
        let ranked = s.groups.filter { ($0.footprint ?? 0) > 0 }.sorted { ($0.footprint ?? 0) > ($1.footprint ?? 0) }
        apps = ranked.prefix(shown).map { g in
            let procs = g.processes.sorted { ($0.footprint ?? 0) > ($1.footprint ?? 0) }.prefix(CosmosMapping.maxMoons * 2).map {
                CosmosProc(id: $0.id, name: $0.name, pid: $0.pid, footprint: $0.footprint, cpuCores: $0.cpuCores)
            }
            return CosmosApp(id: g.id, name: g.name, isApp: g.kind == .app, footprint: g.footprint ?? 0, cpuCores: g.cpuCores,
                             processCount: g.processes.count, cpuHistory: g.cpuHistory, procs: Array(procs))
        }
        for g in s.groups { for p in g.processes { appOfProcess[p.id] = g.id } }
        if s.memory.total > 0 { memUsed = s.memory.used; memTotal = s.memory.total } else { memTotal = ProcessInfo.processInfo.physicalMemory }
        pressureLevel = s.memory.total > 0 ? s.memory.pressureLevel : 1
        coresUsed = s.system.cpuCoresUsed
        coresTotal = s.system.cpuCoresTotal > 0 ? s.system.cpuCoresTotal : ProcessInfo.processInfo.activeProcessorCount
        processCount = s.processCount
        gpu = GPUState.instant(s)
    }
}

public struct CosmosLink: Equatable, Sendable {
    public let a: String, b: String, r: Double
}

public enum CosmosMapping {
    public static let shown = 10
    public static let maxMoons = 14

    /// Palette for the app bodies (stable per app id for the session; the last one is for System and Other).
    public static let palette: [(r: Double, g: Double, b: Double)] = [
        (0.604, 0.525, 1.0), (0.310, 0.878, 1.0), (1.0, 0.373, 0.769), (1.0, 0.690, 0.290), (0.239, 0.949, 0.698),
        (0.435, 0.608, 1.0), (0.769, 0.941, 0.376), (1.0, 0.478, 0.349), (0.878, 0.545, 1.0), (0.353, 0.824, 1.0), (1.0, 0.847, 0.420),
    ]
    public static let neutral: (r: Double, g: Double, b: Double) = (0.624, 0.690, 0.847)

    /// Horizon heat 0 (cyan, normal) ... 1 (red, critical) from kern.memorystatus_vm_pressure_level.
    public static func pressureHeat(_ level: Int) -> Double { level >= 4 ? 1 : (level >= 2 ? 0.62 : 0) }
    public static func pressureName(_ level: Int) -> String { level >= 4 ? "critical" : (level >= 2 ? "warning" : "normal") }

    /// Memory used 0...1 (nil = not read; the well rests at a neutral depth and the answer line says so).
    public static func usedFraction(_ i: CosmosInput) -> Double? {
        guard let u = i.memUsed, i.memTotal > 0 else { return nil }
        return clamp(Double(u) / Double(i.memTotal), 0, 1)
    }

    /// Orbit radius: the largest app sits closest to the well, the smallest at the rim.
    public static func orbitRadius(footprint: Double, largest: Double) -> Double {
        1.62 + 2.55 * (1 - sqrt(clamp(footprint / max(largest, 1), 0, 1)))
    }
    /// The dent a body makes in the fabric (fraction of all memory, square-rooted so small apps still show).
    public static func bodyMass(footprint: Double, total: Double) -> Double { 0.95 * sqrt(clamp(footprint / max(total, 1), 0, 1)) }
    public static func bodyRadius(footprint: Double, largest: Double) -> Double { 0.04 + 0.07 * cbrt(clamp(footprint / max(largest, 1), 0, 1)) }
    /// Glow / trail activity 0...1 (1.4 cores or more = fully lit).
    public static func activity(cores: Double) -> Double { clamp(cores / 1.4, 0, 1) }
    /// Angular speed (rad/s): faster with more CPU, a little slower far out.
    public static func orbitRate(cores: Double, radius: Double) -> Double { 0.055 + 0.5 * sqrt(max(0, cores)) / (0.35 + 0.35 * radius) }
    public static func trailLength(rate: Double) -> Double { 0.22 + 1.05 * clamp(rate / 0.75, 0, 1) }
    /// A CPU spike packet's strength 0.35...1 from the size of the jump (cores).
    public static func spikeStrength(jump: Double) -> Double { clamp(jump / 1.2, 0.35, 1) }
    public static func moonRadius(footprint: Double, largest: Double) -> Double { 0.018 + 0.042 * cbrt(clamp(footprint / max(largest, 1), 0, 1)) }

    /// Airflow strength 0...1 from the busiest fan's effort: 0 without fans, 0.05 with idle fans (a hint at most), 1 at 85% effort or more.
    public static func fanStrength(_ c: CoolingState?) -> Double {
        guard let c, c.hasFans else { return 0 }
        let t = clamp((c.effort - 0.08) / 0.77, 0, 1)
        return 0.16 + 0.84 * t * t * (3 - 2 * t)
    }
    /// How fast the airflow pattern moves outwards (rad/s of its phase): slow with idle fans, about five times faster at full effort.
    public static func fanFlowRate(_ c: CoolingState?) -> Double {
        guard let c, c.hasFans else { return 0 }
        return 0.35 + 1.65 * clamp(c.effort, 0, 1)
    }
    /// Heat 0...1 for the shimmer on the core's glow and the warm light the streamlines carry outwards: 0 until the fans work (effort 35%), 1 at the top.
    /// (Replaces the old blue cooling of the glow: the core keeps its memory-pressure colour.)
    public static func fanHeat(_ c: CoolingState?) -> Double {
        guard let c, c.hasFans else { return 0 }
        let t = clamp((c.effort - 0.35) / 0.65, 0, 1)
        return t * t * (3 - 2 * t)
    }

    /// Aurora strength 0...1 from the GPU's busy share: 0 when it cannot be read, a faint hint when idle (a ring that says "the GPU is here").
    public static func gpuStrength(_ g: GPUState?) -> Double {
        guard let g, g.available else { return 0 }
        return 0.10 + 0.90 * clamp(g.ratio, 0, 1)
    }
    /// How fast the aurora's bright arc travels round the core (rad/s): slow when idle, about four times faster at full load.
    public static func gpuRate(_ g: GPUState?) -> Double {
        guard let g, g.available else { return 0 }
        return 0.25 + 0.95 * clamp(g.ratio, 0, 1)
    }

    /// Pearson correlation of two series (nil when either is flat or they are shorter than 2).
    public static func pearson(_ x: [Float], _ y: [Float]) -> Double? {
        let n = min(x.count, y.count)
        guard n >= 2 else { return nil }
        let xs = x.suffix(n), ys = y.suffix(n)
        let mx = xs.reduce(0.0) { $0 + Double($1) } / Double(n), my = ys.reduce(0.0) { $0 + Double($1) } / Double(n)
        var sx = 0.0, sy = 0.0, c = 0.0
        for (a, b) in zip(xs, ys) { let da = Double(a) - mx, db = Double(b) - my; sx += da * da; sy += db * db; c += da * db }
        guard sx > 1e-9, sy > 1e-9 else { return nil }
        return c / (sx * sy).squareRoot()
    }

    /// Apps whose CPU rose and fell together over the last minute (r >= 0.3), strongest first, at most 10.
    /// Only apps that used CPU (mean >= 0.03 cores) are candidates; at least 10 seconds of history are needed.
    public static func links(_ apps: [CosmosApp], minHistory: Int = 10, minR: Double = 0.3) -> [CosmosLink] {
        let cand = apps.filter { $0.cpuHistory.count >= minHistory }
            .map { a in (a, a.cpuHistory.reduce(0.0) { $0 + Double($1) } / Double(a.cpuHistory.count)) }
            .filter { $0.1 > 0.03 }.sorted { $0.1 > $1.1 }.prefix(14)
        var out: [CosmosLink] = []
        let c = Array(cand)
        for i in 0..<c.count { for j in (i + 1)..<max(c.count, i + 1) {
            if let r = pearson(c[i].0.cpuHistory, c[j].0.cpuHistory), r >= minR { out.append(CosmosLink(a: c[i].0.id, b: c[j].0.id, r: r)) }
        } }
        return out.sorted { $0.r > $1.r }.prefix(10).map { $0 }
    }

    /// Moons of a focused app: its processes with a readable footprint, largest first.
    public static func moons(_ app: CosmosApp) -> [CosmosProc] {
        Array(app.procs.filter { ($0.footprint ?? 0) > 0 }.prefix(maxMoons))
    }

    public static func share(cores: Double, of total: Int) -> Double { total > 0 ? cores / Double(total) * 100 : 0 }
    public static func percentText(_ p: Double) -> String { p < 0.5 ? "<1" : "\(Int(p.rounded()))" }

    /// The two answer lines, in words, from real values only.
    public struct Answer: Equatable, Sendable {
        public var memory: String
        public var pressure: String
        public var pressureLevel: Int
        public var cpu: String
        public var topApp: String?
        public var topShare: String?
        /// "fans working hard" etc.; nil on a Mac without fans.
        public var fans: String? = nil
        public var fansStrong = false
        /// "GPU 70% busy" and its top user, only when the GPU matters (busy or heavy); nil otherwise.
        public var gpuPercent: Int? = nil
        public var gpuApp: String? = nil
        public var gpuAppShare: String? = nil
        /// The GPU is busier than the CPU: it leads the answer.
        public var gpuLeads = false
    }
    public static func answer(_ i: CosmosInput) -> Answer {
        let mem: String
        if let u = usedFraction(i) { mem = "Memory \(Int((u * 100).rounded()))% used" } else { mem = "Memory not readable" }
        var cpu = "CPU not readable"
        if let c = i.coresUsed, i.coresTotal > 0 { cpu = "CPU \(Int(clamp(c / Double(i.coresTotal) * 100, 0, 100).rounded()))% busy" }
        let top = i.apps.filter { $0.isApp && ($0.cpuCores ?? 0) > 0.005 }.max { ($0.cpuCores ?? 0) < ($1.cpuCores ?? 0) }
        var a = Answer(memory: mem, pressure: pressureName(i.pressureLevel), pressureLevel: i.pressureLevel, cpu: cpu,
                      topApp: top?.name, topShare: top.map { percentText(share(cores: $0.cpuCores ?? 0, of: i.coresTotal)) },
                      fans: i.cooling?.shortLine, fansStrong: (i.cooling?.level ?? .idle) >= .hard)
        if let g = i.gpu, g.available, g.level >= .busy {
            a.gpuPercent = Int(g.busy.rounded())
            a.gpuApp = g.top?.name; a.gpuAppShare = g.top.map { GPUText.percent($0.percent) }
            let cpuPct = (i.coresUsed != nil && i.coresTotal > 0) ? clamp((i.coresUsed ?? 0) / Double(i.coresTotal) * 100, 0, 100) : -1
            a.gpuLeads = g.busy > cpuPct
        }
        return a
    }
}
