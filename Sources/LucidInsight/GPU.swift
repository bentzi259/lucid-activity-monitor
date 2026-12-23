import Foundation
import LucidCore

// The GPU as one thing the pages and the three pictures share: how busy it is (words and number), who uses it, what it costs,
// and what the numbers mean. Pure logic: no UI, no clock. Every number is a reading (nil stays nil); the words come from the numbers.
//   idle   busy below 8%       light  8% ... 30%       busy  30% ... 70%       heavy  70% and above
// A level changes only when the median of the last 3 samples crosses a limit by 3 points (hysteresis), so one odd sample does not flip the words.

public enum GPULevel: Int, Comparable, Sendable {
    case idle = 0, light, busy, heavy
    public static func < (a: GPULevel, b: GPULevel) -> Bool { a.rawValue < b.rawValue }
}

/// One user of the GPU: an app (all its processes), or a single system process (WindowServer).
public struct GPUApp: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let bundlePath: String?
    /// Share of the GPU's time this one used in the last interval (percent of the whole GPU).
    public let percent: Double
    /// One plain sentence from the knowledge base, nil when none is curated.
    public let why: String?
    /// This app's own process (the app admits that it uses the GPU).
    public let isSelf: Bool
    public init(id: String, name: String, bundlePath: String? = nil, percent: Double, why: String? = nil, isSelf: Bool = false) {
        self.id = id; self.name = name; self.bundlePath = bundlePath; self.percent = percent; self.why = why; self.isSelf = isSelf
    }
    public var percentText: String { GPUText.percent(percent) }
}

/// One process in the compact "All processes using the GPU" list.
public struct GPUProc: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    /// The app it belongs to when that differs from its own name; nil for system processes.
    public let appName: String?
    public let percent: Double
    public init(id: String, name: String, appName: String?, percent: Double) { self.id = id; self.name = name; self.appName = appName; self.percent = percent }
}

public struct GPUState: Equatable, Sendable {
    /// False when the accelerator could not be read at all.
    public var available = false
    /// Device utilization, 0...100.
    public var busy = 0.0
    public var level: GPULevel = .idle
    public var cores: Int? = nil
    public var watts: Double? = nil
    public var freqMHz: Double? = nil
    public var maxFreqMHz: Double? = nil
    public var memInUse: UInt64? = nil
    public var memTotal: UInt64? = nil
    public var resets: Int? = nil
    /// The reset counter went up since the previous sample.
    public var resetNow = false
    public var thermalState = 0
    /// Users of the GPU, biggest first (at most 6, each at least 0.5%).
    public var apps: [GPUApp] = []
    public init() {}

    public static let none = GPUState()

    public var ratio: Double { min(1, max(0, busy / 100)) }
    public var top: GPUApp? { apps.first }
    public var throttling: Bool { thermalState >= 2 }

    /// "32% busy".
    public var busyText: String { "\(Int(busy.rounded()))% busy" }

    /// "GPU mostly idle", "GPU busy: Chrome is using most of it" ... from the numbers only. Never says what an app is doing (that is not measured).
    public var verdict: String {
        guard available else { return "The GPU can\u{2019}t be read on this Mac" }
        var s: String
        let t = top
        switch level {
        case .idle: s = "GPU mostly idle"
        case .light: s = t.map { "GPU lightly used, mostly by \($0.name)" } ?? "GPU lightly used"
        case .busy:
            if let t { s = "GPU busy: \(t.name) is \(t.percent >= busy * 0.5 ? "using most of it" : "the biggest user")" } else { s = "GPU busy" }
        case .heavy:
            if let t { s = "GPU working hard: \(t.name) is \(t.percent >= busy * 0.5 ? "using most of it" : "the biggest user")" } else { s = "GPU working hard" }
        }
        if throttling { s += " \u{00B7} macOS is slowing the chip to cool it" }
        if resetNow { s += " \u{00B7} the GPU was just reset" }
        return s
    }

    /// For the answer lines of the pictures: "GPU 70% busy \u{00B7} Chrome" only when the GPU matters (busy or heavy); nil otherwise.
    public var shortLine: String? {
        guard available, level >= .busy else { return nil }
        let n = Int(busy.rounded())
        if let t = top { return "GPU \(n)% busy \u{00B7} \(t.name)" }
        return "GPU \(n)% busy"
    }

    /// "1.6 GB of unified memory used by graphics" (nil when the memory could not be read).
    public var memoryText: String? { memInUse.map { "\(GPUText.bytes($0)) of unified memory used by graphics" } }

    /// "32 cores \u{00B7} 1,620 MHz" style line for the page footer.
    public var chipText: String {
        var p: [String] = []
        if let c = cores { p.append("\(c) cores") }
        if let f = freqMHz { p.append("\(GPUText.mhz(f)) now") }
        if let m = maxFreqMHz { p.append("top \(GPUText.mhz(m))") }
        return p.joined(separator: " \u{00B7} ")
    }
}

public enum GPUText {
    /// Whole percent, "<1%" under one.
    public static func percent(_ v: Double) -> String { v < 1 ? (v <= 0 ? "0%" : "<1%") : "\(Int(v.rounded()))%" }
    /// 1620 -> "1,620 MHz".
    public static func mhz(_ v: Double) -> String {
        let n = Int(v.rounded())
        return (n >= 1000 ? "\(n / 1000),\(String(format: "%03d", n % 1000))" : "\(n)") + " MHz"
    }
    /// 1.6 GB / 640 MB (decimal GB as macOS shows memory sizes).
    public static func bytes(_ b: UInt64) -> String {
        let gb = Double(b) / 1e9
        if gb >= 10 { return String(format: "%.0f GB", gb) }
        if gb >= 1 { return String(format: "%.1f GB", gb) }
        return String(format: "%.0f MB", Double(b) / 1e6)
    }
    /// What this app says about itself when it is a user of the GPU.
    public static let selfWhy = "This app\u{2019}s own animations and pictures. It is honest about using the GPU."
}

/// Builds `GPUState` from each sample. One per Overview model.
public struct GPUTracker: Sendable {
    public static let lightMin = 8.0, busyMin = 30.0, heavyMin = 70.0, margin = 3.0
    public let selfPid: Int32
    private var recent: [Double] = []
    private var level: GPULevel = .idle
    private var lastResets: Int?
    private var resetUntil = 0
    private var tick = 0
    public init(selfPid: Int32 = getpid()) { self.selfPid = selfPid }

    static func median3(_ v: [Double]) -> Double { let t = v.suffix(3).sorted(); return t.isEmpty ? 0 : t[t.count / 2] }

    public static func level(busy b: Double, current: GPULevel) -> GPULevel {
        let m = margin
        if b >= heavyMin || (current == .heavy && b >= heavyMin - m) { return .heavy }
        if b >= busyMin || (current >= .busy && b >= busyMin - m) { return .busy }
        if b >= lightMin || (current >= .light && b >= lightMin - m) { return .light }
        return .idle
    }

    /// Users of the GPU in a snapshot: app groups as one row, other groups (System, Other) by process, so WindowServer shows by name.
    public static func users(_ s: Snapshot, selfPid: Int32, limit: Int = 6) -> [GPUApp] {
        var out: [GPUApp] = []
        for g in s.groups {
            if g.kind == .app {
                guard let p = g.gpuPercent, p >= 0.5 else { continue }
                let me = g.processes.contains { $0.pid == selfPid }
                out.append(GPUApp(id: g.id, name: g.name, bundlePath: g.bundlePath, percent: min(100, p),
                                  why: me ? GPUText.selfWhy : KB.entry(for: g)?.oneLiner, isSelf: me))
            } else {
                for p in g.processes {
                    guard let v = p.gpuPercent, v >= 0.5 else { continue }
                    out.append(GPUApp(id: p.id, name: p.name, percent: min(100, v), why: KB.entry(for: p)?.oneLiner, isSelf: p.pid == selfPid))
                }
            }
        }
        out.sort { $0.percent != $1.percent ? $0.percent > $1.percent : $0.name < $1.name }
        return Array(out.prefix(limit))
    }

    /// The groups the ranking works on: each app as its group, every other group (System, Other) split into its processes
    /// that use the GPU, so "WindowServer" is ranked by name and not hidden in "System".
    public static func rankable(_ s: Snapshot) -> [GroupRecord] {
        var out: [GroupRecord] = []
        for g in s.groups {
            if g.kind == .app { out.append(g); continue }
            for p in g.processes where (p.gpuPercent ?? 0) > 0 {
                var r = GroupRecord(id: p.id, name: p.name, kind: g.kind, processes: [p])
                r.gpuPercent = p.gpuPercent
                out.append(r)
            }
        }
        return out
    }

    /// Every process using the GPU, biggest first (the compact table of the GPU page).
    public static func processes(_ s: Snapshot, limit: Int = 12) -> [GPUProc] {
        var out: [GPUProc] = []
        for g in s.groups {
            for p in g.processes {
                guard let v = p.gpuPercent, v >= 0.1 else { continue }
                out.append(GPUProc(id: p.id, name: p.name, appName: g.kind == .app ? g.name : nil, percent: min(100, v)))
            }
        }
        out.sort { $0.percent != $1.percent ? $0.percent > $1.percent : $0.name < $1.name }
        return Array(out.prefix(limit))
    }

    /// The explanation line of each user, by id (the ids `rankable` produces).
    public static func whyByID(_ s: Snapshot, selfPid: Int32) -> [String: String] {
        var out: [String: String] = [:]
        for a in users(s, selfPid: selfPid, limit: 50) { if let w = a.why { out[a.id] = w } }
        return out
    }

    /// max(device utilization, sum of the users' shares), 0...100 (the users are the same rows the page lists).
    public static func busyShare(device util: Double, snapshot s: Snapshot, selfPid: Int32) -> Double {
        let sum = users(s, selfPid: selfPid, limit: 1000).reduce(0.0) { $0 + $1.percent }
        return min(100, max(0, util, sum))
    }

    public mutating func update(_ s: Snapshot) -> GPUState {
        tick += 1
        var st = GPUState()
        st.thermalState = s.system.thermalState
        st.watts = s.system.gpuPowerW
        guard let util = s.system.gpuUtilization else { recent = []; level = .idle; return st }
        st.available = true
        // The device counter can read 0 while the per-process GPU time says otherwise: the page must not contradict itself, so the
        // busy share is at least what the processes add up to (capped at 100).
        st.busy = Self.busyShare(device: util, snapshot: s, selfPid: selfPid)
        recent.append(st.busy); if recent.count > 3 { recent.removeFirst(recent.count - 3) }
        level = Self.level(busy: Self.median3(recent), current: level)
        st.level = level
        if let d = s.system.gpu {
            st.cores = d.cores; st.freqMHz = d.freqMHz; st.maxFreqMHz = d.maxFreqMHz
            st.memInUse = d.memInUse
            st.resets = d.recoveryCount
            if let r = d.recoveryCount {
                if let l = lastResets, r > l { resetUntil = tick + 15 }   // shown for about 30 s
                lastResets = r
            }
        }
        st.resetNow = tick <= resetUntil
        st.memTotal = s.memory.total > 0 ? s.memory.total : nil
        st.apps = Self.users(s, selfPid: selfPid)
        return st
    }
}

public extension GPUState {
    /// The state of one snapshot with no smoothing and no history (what a picture shows when nobody gave it the tracked state).
    static func instant(_ s: Snapshot, selfPid: Int32 = getpid()) -> GPUState {
        var t = GPUTracker(selfPid: selfPid)
        return t.update(s)
    }

    /// A settled state for shots, benches and tests: a 32-core GPU (top 1,620 MHz) at the given busy percent.
    static func preview(busy: Double, apps: [GPUApp] = [], watts: Double? = nil, memGB: Double = 1.6, resetNow: Bool = false, thermal: Int = 0) -> GPUState {
        var st = GPUState()
        st.available = true
        st.busy = min(100, max(0, busy))
        st.level = GPUTracker.level(busy: st.busy, current: .idle)
        st.cores = 32
        st.maxFreqMHz = 1620
        st.freqMHz = st.busy < 1 ? nil : 338 + (1620 - 338) * min(1, st.busy / 100)
        st.watts = watts ?? 0.2 + st.busy / 100 * 34
        st.memInUse = UInt64(memGB * 1e9)
        st.memTotal = 128 * (1 << 30)
        st.resets = 0; st.resetNow = resetNow; st.thermalState = thermal
        st.apps = apps
        return st
    }
}

/// Gives a fixture snapshot a believable GPU: the same 32-core fixture (top 1,620 MHz) at a busy share, WindowServer drawing the
/// screen, and the three busiest-by-CPU apps sharing the rest. For shots, benches and tests only.
public enum GPUFixture {
    public static func apply(_ s: inout Snapshot, busy: Double, resetCount: Int = 0) {
        let b = min(100, max(0, busy))
        s.system.gpuUtilization = b
        s.system.gpuPowerW = 0.2 + b / 100 * 34
        var d = GPUDetail()
        d.cores = 32; d.maxFreqMHz = 1620
        d.freqMHz = b < 1 ? nil : 338 + (1620 - 338) * min(1, b / 100)
        d.memInUse = UInt64((0.9 + b / 100 * 5.5) * 1e9); d.memAllocated = d.memInUse.map { $0 * 3 }
        d.recoveryCount = resetCount
        s.system.gpu = d
        // WindowServer in the System group
        var ws = ProcessRecord(id: "406-1", pid: 406, ppid: 1, uid: 88, name: "WindowServer",
                               path: "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer", startSec: 1, groupID: "system", source: .helper)
        ws.gpuPercent = max(1.2, b * 0.22)
        if let i = s.groups.firstIndex(where: { $0.kind == .system }) {
            s.groups[i].processes.removeAll { $0.name == "WindowServer" }
            s.groups[i].processes.append(ws)
        } else {
            s.groups.append(GroupRecord(id: "system", name: "System", kind: .system, processes: [ws]))
        }
        // the busiest apps by CPU share what is left
        let weights = [0.55, 0.22, 0.08]
        let apps = s.groups.indices.filter { s.groups[$0].kind == .app }.sorted { (s.groups[$0].cpuCores ?? 0) > (s.groups[$1].cpuCores ?? 0) }
        for i in s.groups.indices { s.groups[i].gpuPercent = nil }
        for (k, i) in apps.prefix(3).enumerated() {
            let v = b * weights[k]
            s.groups[i].gpuPercent = v >= 0.2 ? v : nil
            if let p = s.groups[i].processes.indices.first { s.groups[i].processes[p].gpuPercent = v >= 0.2 ? v : nil }
        }
        if let i = s.groups.firstIndex(where: { $0.kind == .system }) { s.groups[i].gpuPercent = ws.gpuPercent }
    }
}
