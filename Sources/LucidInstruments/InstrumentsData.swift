import Foundation
import LucidCore
import LucidCosmos
import LucidDesign
import LucidInsight

// The data side of "Glass instruments": what the real Snapshot says, mapped to the numbers the picture uses. Pure Swift (no Metal,
// no AppKit), so the mapping is testable. Every encoding comes from a real field:
//   CPU dial      needle <- cpuCoresUsed / cores;  rim ticks <- coreLoads (one per logical CPU);  sub-dial <- hottest core
//   Memory dial   needle <- used / total;  track split <- each app's footprint;  thin arc <- app / wired / compressed;
//                 sub-dial <- cached files;  rim gem <- kern.memorystatus_vm_pressure_level
//   Swap dial     needle <- swap used / swap total;  sub-dial <- compressed memory (the page-out rate is not measured)
//   Network dial  needle <- in + out (summed over apps) / a scale that follows the recent peak;  thin arc <- in, out
//   Fibres        one per (app chip, dial); width and light <- that app's share of the dial's total
//   Background    the neural web is decoration. It fires more often as total CPU busy rises. The legend says so.
// A value that could not be read (nil) is left out and shown as a dash. Nothing is invented.

public struct InstrumentsApp: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let isOther: Bool
    public let footprint: UInt64?
    public let cpuCores: Double?
    public let netIn: Double?
    public let netOut: Double?
    /// Share of the GPU's time (percent of the whole GPU); nil = not read.
    public let gpuPercent: Double?
    public let processCount: Int
    public var net: Double? { netIn == nil && netOut == nil ? nil : (netIn ?? 0) + (netOut ?? 0) }
    public init(id: String, name: String, isOther: Bool = false, footprint: UInt64?, cpuCores: Double?, netIn: Double? = nil, netOut: Double? = nil, gpuPercent: Double? = nil, processCount: Int = 1) {
        self.id = id; self.name = name; self.isOther = isOther; self.footprint = footprint; self.cpuCores = cpuCores
        self.netIn = netIn; self.netOut = netOut; self.gpuPercent = gpuPercent; self.processCount = processCount
    }
}

public struct InstrumentsInput: Equatable, Sendable {
    public var apps: [InstrumentsApp] = []
    public var coresUsed: Double? = nil
    public var coresTotal = 0
    public var coreLoads: [Double] = []
    public var memTotal: UInt64 = 0
    public var memRead = false
    public var memApp: UInt64 = 0, memWired: UInt64 = 0, memCompressed: UInt64 = 0, memCached: UInt64 = 0
    public var swapUsedMiB: Double = 0, swapTotalMiB: Double = 0
    public var pressureLevel = 1
    /// Summed over the apps that report traffic; nil when none does.
    public var netIn: Double? = nil, netOut: Double? = nil
    /// process id -> app id (routes a CPU-jump pulse, which names a process, to its app).
    public var appOfProcess: [String: String] = [:]
    /// The fans (nil or `hasFans == false`: no fan dial is drawn). Set by the model from its FanTracker.
    public var cooling: CoolingState? = nil
    /// The GPU (nil or `available == false`: its dial reads "not read").
    public var gpu: GPUState? = nil
    /// The disk (nil = not read: nothing is drawn for it). Set by the model from StorageModel.
    public var storage: StoragePicture? = nil
    public init() {}

    public init(_ s: Snapshot) {
        apps = s.groups.map { g in
            InstrumentsApp(id: g.id, name: g.name, isOther: g.kind == .other, footprint: g.footprint, cpuCores: g.cpuCores,
                           netIn: g.netInBytesPerSec, netOut: g.netOutBytesPerSec, gpuPercent: g.gpuPercent, processCount: g.processes.count)
        }
        for g in s.groups { for p in g.processes { appOfProcess[p.id] = g.id } }
        coresUsed = s.system.cpuCoresUsed
        coresTotal = s.system.cpuCoresTotal > 0 ? s.system.cpuCoresTotal : ProcessInfo.processInfo.activeProcessorCount
        coreLoads = s.system.coreLoads
        let m = s.memory
        memRead = m.total > 0
        memTotal = m.total > 0 ? m.total : ProcessInfo.processInfo.physicalMemory
        if memRead { memApp = m.app; memWired = m.wired; memCompressed = m.compressed; memCached = m.cached; swapUsedMiB = m.swapUsedMiB; swapTotalMiB = m.swapTotalMiB }
        pressureLevel = memRead ? m.pressureLevel : 1
        let ins = s.groups.compactMap(\.netInBytesPerSec), outs = s.groups.compactMap(\.netOutBytesPerSec)
        netIn = ins.isEmpty ? nil : ins.reduce(0, +); netOut = outs.isEmpty ? nil : outs.reduce(0, +)
        gpu = GPUState.instant(s)
    }
    public var memUsed: UInt64? { memRead ? memApp + memWired + memCompressed : nil }
    public var netTotal: Double? { netIn == nil && netOut == nil ? nil : (netIn ?? 0) + (netOut ?? 0) }
}

public enum InstrumentsMapping {
    public static let maxChips = 5
    public static let slotCount = 6
    public static let palette: [(r: Double, g: Double, b: Double)] = [
        (0.37, 0.88, 1.0), (1.0, 0.62, 0.37), (0.71, 0.55, 1.0), (0.43, 1.0, 0.62), (1.0, 0.44, 0.62),
        (1.0, 0.88, 0.4), (0.3, 0.64, 1.0), (1.0, 0.48, 0.35), (0.55, 0.94, 0.82), (0.85, 0.55, 1.0),
    ]
    public static let elseColor: (r: Double, g: Double, b: Double) = (0.40, 0.48, 0.72)

    public struct Totals: Equatable, Sendable { public var cpu = 0.0, mem = 0.0, net = 0.0, gpu = 0.0 }
    public static func totals(_ apps: [InstrumentsApp]) -> Totals {
        var t = Totals()
        for a in apps { t.cpu += max(0, a.cpuCores ?? 0); t.mem += Double(a.footprint ?? 0); t.net += max(0, a.net ?? 0); t.gpu += max(0, a.gpuPercent ?? 0) }
        return t
    }

    /// The apps that get a chip: the five with the largest combined share of the CPU, memory and network totals (never "Other").
    public static func pickChips(_ apps: [InstrumentsApp], count: Int = maxChips) -> [String] {
        let t = totals(apps)
        func score(_ a: InstrumentsApp) -> Double {
            let c = max(0, a.cpuCores ?? 0) / max(t.cpu, 1e-9)
            let m = Double(a.footprint ?? 0) / max(t.mem, 1)
            let n = max(0, a.net ?? 0) / max(t.net, 1e-9)
            let g = max(0, a.gpuPercent ?? 0) / max(t.gpu, 1e-9)
            return c + m + n + g
        }
        let cand: [(app: InstrumentsApp, score: Double)] = apps.filter { !$0.isOther }.map { (app: $0, score: score($0)) }
        let ranked = cand.sorted { (x: (app: InstrumentsApp, score: Double), y: (app: InstrumentsApp, score: Double)) -> Bool in
            x.score != y.score ? x.score > y.score : x.app.name < y.app.name
        }
        return ranked.prefix(count).map { $0.app.id }
    }

    /// A chip's share of one dial's total (0...1); nil total or zero total gives 0.
    public static func share(_ v: Double, of total: Double) -> Double { total > 1e-9 ? min(1, max(0, v / total)) : 0 }

    /// Chips pass each other on separate lanes: one moving right rides up, one moving left dips down (design px).
    public static func laneOffset(velocity: Double) -> Double { min(26, max(-26, -velocity * 0.062)) }
    public static func slotX(rank: Int, spacing: Double = 196.8) -> Double { 148 + Double(rank) * spacing }

    /// Slot (colour port on the dials) for a new chip: the lowest free one; nil when all six are taken.
    public static func freeSlot(used: Set<Int>) -> Int? { (0..<slotCount).first { !used.contains($0) } }

    /// Network dial scale: the smallest of 4, 8, 16 ... 1024 MB/s that holds the recent peak plus 25% (quarters are whole MB/s).
    public static func netScale(peak: Double) -> Double {
        let need = max(peak, 0) * 1.25
        var s = 4e6
        while s < need && s < 1.024e9 { s *= 2 }
        return s
    }

    /// Scale labels for a dial: five numbers from 0 to the full scale.
    public static func scaleLabels(max m: Double, decimals: Int? = nil) -> [String] {
        (0..<5).map { i in
            let v = m * Double(i) / 4
            if let d = decimals { return String(format: "%.\(d)f", v) }
            if v == v.rounded() { return String(Int(v)) }
            return String(format: v < 1 ? "%.2f" : "%.1f", v).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
        }
    }
    /// Short numerals for the small dials: at most 4 characters each (whole numbers from 10 up, one decimal below, "1.2k" from 1000).
    public static func shortScale(max m: Double) -> [String] {
        func one(_ v: Double) -> String {
            if v >= 1000 { return String(format: "%.1fk", v / 1000).replacingOccurrences(of: ".0k", with: "k") }
            if v >= 10 || v == v.rounded() { return String(Int(v.rounded())) }
            if v >= 1 { return String(format: "%.1f", v) }
            return v < 0.05 ? "0" : String(format: "%.1f", v)
        }
        return (0..<5).map { one(m * Double($0) / 4) }
    }
    /// A swap size that stays short on a dial: MB below 1 GB, GB (one decimal below 100), TB from 1024 GB.
    public static func swapSize(_ mib: Double) -> String {
        if mib < 1024 { return "\(Int(mib.rounded())) MB" }
        let g = mib / 1024
        if g >= 1024 { return String(format: "%.1f TB", g / 1024) }
        return g >= 100 ? String(format: "%.0f GB", g) : String(format: "%.1f GB", g)
    }
    public static func gb(_ bytes: UInt64) -> Double { Double(bytes) / 1_073_741_824 }
    public static func rate(_ bps: Double) -> String { Fmt.rate(bps) }

    // MARK: the disk instrument (a tilted crystal platter, the Storage page's disc in miniature)

    /// Platter centre and radius (design space): the empty top-right corner, clear of the picker, the fan capsule and every dial.
    public static let diskCentre = (x: 1144.0, y: 98.0), diskR = 66.0
    /// The picture's footprint (platter, its reflection and the words under it), design space: x0, y0, x1, y1.
    public static var diskBox: (x0: Double, y0: Double, x1: Double, y1: Double) {
        (diskCentre.x - diskR * 1.12, diskCentre.y - diskR * 0.45, diskCentre.x + diskR * 1.12, diskCentre.y + diskR * 0.9)
    }
    /// One sector per kind (`SegmentKind.allCases` order, free last): start and end angle in radians, clockwise from the top; a kind without bytes is empty.
    /// A real but thin kind is drawn at least 1.6 degrees wide, paid for by the biggest sector. The sweeps add up to a full turn (nothing measured: all empty).
    public static func diskSectors(_ segments: [StorageSegment]) -> [(start: Double, end: Double)] {
        let kinds = SegmentKind.allCases
        var bytes = [Double](repeating: 0, count: kinds.count)
        for s in segments { if let i = kinds.firstIndex(of: s.kind) { bytes[i] += Double(s.bytes) } }
        let sum = bytes.reduce(0, +)
        guard sum > 0 else { return kinds.map { _ in (0, 0) } }
        var sweep = bytes.map { 2 * Double.pi * $0 / sum }
        let minSweep = 1.6 * Double.pi / 180
        var owed = 0.0
        for i in sweep.indices where sweep[i] > 0 && sweep[i] < minSweep { owed += minSweep - sweep[i]; sweep[i] = minSweep }
        if owed > 0, let big = sweep.indices.max(by: { sweep[$0] < sweep[$1] }) { sweep[big] = max(minSweep, sweep[big] - owed) }
        var out: [(Double, Double)] = []; var a = 0.0
        for w in sweep { out.append((a, a + w)); a += w }
        return out
    }
    /// The sector colours (the Storage page's dark palette), `SegmentKind.allCases` order.
    public static let diskColours: [SIMD3<Float>] = [
        [0x8F, 0x9B, 0xCB], [0x2E, 0x93, 0xFC], [0x03, 0xC2, 0xE4], [0xE0, 0xAC, 0x4C], [0xDB, 0x7F, 0x54], [0xA6, 0x8B, 0xFF], [0x47, 0xF4, 0x99], [0xFF, 0xFF, 0xFF],
    ].map { $0 / 255 }
    public static let diskReadRGB = SIMD3<Float>(0x03, 0xC2, 0xE4) / 255, diskWriteRGB = SIMD3<Float>(0xDB, 0x7F, 0x54) / 255
    /// Particle density 0...1 from bytes per second: nothing under 50 KB/s, full at 1 GB/s, log scale between (as on the Storage page).
    public static func diskDensity(_ bytesPerSec: Double?) -> Double {
        let mbps = (bytesPerSec ?? 0) / 1e6
        guard mbps > 0.05 else { return 0 }
        return min(1, log10(mbps / 0.05) / log10(1000 / 0.05))
    }

    // MARK: the fan module (twin glass rotors between the CPU and memory dials)

    /// Where the fan module sits (design space): the middle of the gap above the CPU/memory dials. `fanR` is one rotor's radius,
    /// `fanSep` the distance of each rotor from the middle when this Mac has two fans, and `fanHousing` the radius of the glass capsule around them.
    public static let fanCentre = (x: 640.0, y: 180.0), fanR = 38.0, fanSep = 44.0
    public static var fanHousing: Double { fanR * 1.16 }

    /// How many rotors are drawn: one per fan, at most two.
    public static func fanCount(_ c: CoolingState?) -> Int { guard let c, c.hasFans else { return 0 }; return min(2, max(1, c.fans.count)) }

    /// How visible the whole module is, 0...1: 0 without fans, 0.42 with idle fans (quiet, but a real part of the picture), 1 from about half effort.
    public static func fanVisibility(_ c: CoolingState?) -> Double {
        guard let c, c.hasFans else { return 0 }
        let t = clampD((c.effort - 0.05) / 0.45, 0, 1)
        return 0.42 + 0.58 * t * t * (3 - 2 * t)
    }
    /// The busiest fan's effort, 0...1 (idle speed to top speed).
    public static func fanNeedle(_ c: CoolingState?) -> Double { c.map { clampD($0.effort, 0, 1) } ?? 0 }
    /// Apparent turns of the drawn rotor per second for the busiest fan (`FanMotion.apparentRevPerSec`).
    public static func fanSpin(_ c: CoolingState?) -> Double {
        guard let c, c.hasFans else { return 0 }
        return FanMotion.apparentRevPerSec(rpm: c.rpm)
    }
    /// Per-fan numbers for rotor `i` (nil when this Mac has no such fan): rpm, effort, share of top speed and target effort (0...1).
    public static func fanRotor(_ c: CoolingState?, _ i: Int) -> (rpm: Double, effort: Double, ratio: Double, target: Double)? {
        guard let c, c.hasFans else { return nil }
        guard i < c.fans.count else { return i == 0 ? (c.rpm, c.effort, c.ratioOfMax, c.effort) : nil }
        let f = c.fans[i]
        let tgt = f.target.map { f.max > f.min ? clampD(($0 - f.min) / (f.max - f.min), 0, 1) : 0 } ?? f.effort
        return (f.actual, f.effort, clampD(f.ratioOfMax, 0, 1), tgt)
    }
    /// Gauge colour: cool cyan, turning warm only at the top of the range.
    public static func fanTint(_ c: CoolingState?) -> SIMD3<Double> {
        let w = clampD(((c?.effort ?? 0) - 0.7) / 0.3, 0, 1)
        return SIMD3(mixD(0.36, 1.0, w), mixD(0.80, 0.58, w), mixD(1.0, 0.36, w))
    }
    /// The words under the module: "FANS" over "6,614 \u{00B7} 6,420 rpm" (one number per fan, at most two).
    public static func fanReadout(_ c: CoolingState?) -> String? {
        guard let c, c.hasFans else { return nil }
        let r = c.fans.isEmpty ? [c.rpm] : c.fans.prefix(2).map(\.actual)
        return "FANS\n" + r.map { CoolingText.rpm($0) }.joined(separator: " \u{00B7} ") + " rpm"
    }
    /// What the pointer shows over the module.
    public static func fanTip(_ c: CoolingState) -> (title: String, rows: [(name: String, value: String)], foot: String) {
        let title = c.headline
        var rows: [(String, String)] = []
        let list = c.fans.isEmpty ? [Fan(index: 0, actual: c.rpm, min: c.rpm, max: c.rpm)] : Array(c.fans.prefix(2))
        for (n, f) in list.enumerated() {
            let name = list.count > 1 ? "Fan \(n + 1)" : "Fan"
            rows.append((name, "\(CoolingText.rpm(f.actual)) rpm \u{00B7} \(Int((f.ratioOfMax * 100).rounded()))% of max"))
        }
        if let t = c.dieTempC { rows.append(("Chip", String(format: "%.0f \u{00B0}C", t))) }
        let foot = "Rotor speed is drawn slower than real (it would flicker); the blur shows the real speed: separate blades when slow, a soft disc near the top. The ring is the fan's range from its idle to its top speed, the notch its target. The airflow thickens as effort rises."
        return (title, rows, foot)
    }

    /// What the dials aim at (0...1 each; nil = not readable, the dial rests at zero and its readout says so).
    public struct DialTargets: Equatable, Sendable {
        public var cpu: Double? = nil
        public var cpuSub: Double? = nil
        public var mem: Double? = nil
        public var memSub: Double? = nil
        public var memApp = 0.0
        public var memWired = 0.0
        public var memCompressed = 0.0
        public var swap: Double? = nil
        public var swapSub: Double? = nil
        public var net: Double? = nil
        public var netSub: Double? = nil
        /// GPU dial: busy share; sub-dial: the clock as a share of the top clock (nil when not read).
        public var gpu: Double? = nil
        public var gpuSub: Double? = nil
        public var netIn = 0.0
        public var netOut = 0.0
    }
    public static func dialTargets(_ i: InstrumentsInput, netMax: Double) -> DialTargets {
        let mt = max(Double(i.memTotal), 1)
        let cpu = i.coresUsed.flatMap { i.coresTotal > 0 ? min(1.02, max(0, $0 / Double(i.coresTotal))) : nil }
        let hot = i.coreLoads.max().map { min(1.02, max(0, $0)) }
        let mem = i.memUsed.map { min(1.02, Double($0) / mt) }
        let swap: Double? = i.memRead && i.swapTotalMiB > 0 ? min(1.02, i.swapUsedMiB / i.swapTotalMiB) : (i.memRead ? 0 : nil)
        let nm = max(netMax, 1)
        return DialTargets(cpu: cpu, cpuSub: hot,
                           mem: mem, memSub: i.memRead ? Double(i.memCached) / mt : nil,
                           memApp: Double(i.memApp) / mt, memWired: Double(i.memWired) / mt, memCompressed: Double(i.memCompressed) / mt,
                           swap: swap, swapSub: i.memRead ? Double(i.memCompressed) / mt : nil,
                           net: i.netTotal.map { min(1.02, $0 / nm) }, netSub: i.netOut.map { min(1.02, $0 / nm) },
                           gpu: i.gpu.flatMap { $0.available ? min(1.02, $0.ratio) : nil }, gpuSub: i.gpu.flatMap { g in g.available ? (g.freqMHz.flatMap { f in g.maxFreqMHz.map { min(1.02, f / $0) } } ?? 0) : nil },
                           netIn: min(1, (i.netIn ?? 0) / nm), netOut: min(1, (i.netOut ?? 0) / nm))
    }

    /// The two answer lines in words, from real values only.
    public static func answer(_ i: InstrumentsInput) -> (line1: [InstrumentsWord], line2: [InstrumentsWord], pressure: String) {
        var l1: [InstrumentsWord] = []
        // The GPU leads the answer only when it matters (busy or heavy) and is busier than the CPU.
        let g = i.gpu, gpuMatters = (g?.available == true) && (g?.level ?? .idle) >= .busy
        let cpuPct = (i.coresUsed != nil && i.coresTotal > 0) ? min(100, max(0, (i.coresUsed ?? 0) / Double(i.coresTotal) * 100)) : -1
        let gpuLeads = gpuMatters && (g?.busy ?? 0) > cpuPct
        if gpuLeads, let g {
            l1 = [.init("GPU "), .init("\(Int(g.busy.rounded()))%", strong: true), .init(" busy")]
            if let t = g.top { l1 += [.init(" \u{00B7} "), .init(t.name, strong: true), .init(" is using "), .init(GPUText.percent(t.percent), strong: true), .init(" of the GPU")] }
        } else if let c = i.coresUsed, i.coresTotal > 0 {
            l1 = [.init("CPU "), .init("\(Int(min(100, max(0, c / Double(i.coresTotal) * 100)).rounded()))%", strong: true), .init(" busy")]
            let top = i.apps.filter { !$0.isOther && ($0.cpuCores ?? 0) > 0.005 }.max { ($0.cpuCores ?? 0) < ($1.cpuCores ?? 0) }
            if let t = top, let cc = t.cpuCores {
                l1 += [.init(" \u{00B7} "), .init(t.name, strong: true), .init(" is using "), .init(CosmosMapping.percentText(CosmosMapping.share(cores: cc, of: i.coresTotal)) + "%", strong: true), .init(" of the Mac")]
            }
        } else { l1 = [.init("CPU not readable")] }
        let pname = CosmosMapping.pressureName(i.pressureLevel)
        var l2: [InstrumentsWord] = []
        if gpuLeads, cpuPct >= 0 { l2 = [.init("CPU "), .init("\(Int(cpuPct.rounded()))%", strong: true), .init(" busy \u{00B7} ")] }
        if let u = i.memUsed {
            l2 += [.init("Memory "), .init("\(Int((Double(u) / Double(max(i.memTotal, 1)) * 100).rounded()))%", strong: true), .init(" used \u{00B7} pressure "), .init(pname, strong: true)]
            if i.swapTotalMiB > 0 { l2 += [.init(" \u{00B7} swap "), .init("\(Fmt.mib(i.swapUsedMiB)) of \(Fmt.mib(i.swapTotalMiB))", strong: true)] }
        } else { l2 += [.init("Memory not readable")] }
        if let n = i.netTotal { l2 += [.init(" \u{00B7} network "), .init(rate(n), strong: true)] }
        if gpuMatters && !gpuLeads, let g { l2 += [.init(" \u{00B7} GPU "), .init("\(Int(g.busy.rounded()))%", strong: true), .init(" busy")] }
        if let f = i.cooling?.shortLine { l2 += [.init(" \u{00B7} "), .init(f, strong: (i.cooling?.level ?? .idle) >= .hard)] }
        return (l1, l2, pname)
    }
}

/// A word of an answer line (strong = emphasised).
public struct InstrumentsWord: Equatable, Sendable {
    public let text: String; public let strong: Bool
    public init(_ t: String, strong: Bool = false) { text = t; self.strong = strong }
}

/// Spring-smoothed peak of the network total over the last `window` samples: the dial scale only moves when the peak does.
public struct NetPeak: Equatable, Sendable {
    private var recent: [Double] = []
    public let window: Int
    public init(window: Int = 60) { self.window = window }
    public mutating func add(_ v: Double?) {
        guard let v else { return }
        recent.append(v); if recent.count > window { recent.removeFirst(recent.count - window) }
    }
    public var peak: Double { recent.max() ?? 0 }
}
