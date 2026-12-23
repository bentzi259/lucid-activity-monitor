import Foundation
import Darwin
import LucidCore
import LucidInsight

setvbuf(stdout, nil, _IOLBF, 0)

func selfCPUms() -> Double {
    var ru = rusage()
    getrusage(RUSAGE_SELF, &ru)
    func ms(_ t: timeval) -> Double { Double(t.tv_sec) * 1000 + Double(t.tv_usec) / 1000 }
    return ms(ru.ru_utime) + ms(ru.ru_stime)
}
func wallMs() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e6 }

func stats(_ v: [Double]) -> String {
    guard !v.isEmpty else { return "n/a" }
    let s = v.sorted()
    let mean = v.reduce(0, +) / Double(v.count)
    return String(format: "mean %.2f  median %.2f  p95 %.2f  min %.2f  max %.2f", mean, s[s.count / 2], s[min(s.count - 1, Int(Double(s.count) * 0.95))], s[0], s[s.count - 1])
}

/// "123M", "45K+", "1G", "12B-" (top's units, 1024-based) -> bytes.
func benchParseTopSize(_ s: String) -> Double? {
    var t = s
    while let l = t.last, l == "+" || l == "-" { t.removeLast() }
    guard let unit = t.last, let v = Double(t.dropLast()) else { return nil }
    switch unit {
    case "B": return v
    case "K": return v * 1024
    case "M": return v * 1_048_576
    case "G": return v * 1_073_741_824
    case "T": return v * 1_099_511_627_776
    default: return nil
    }
}

// MARK: bench

let sourceNames: [(String, SamplerSources)] = [
    ("gpu", .gpu), ("network", .network), ("details", .details), ("cpuHost", .cpuHost),
    ("power", .power), ("smc", .smc), ("hid", .hid), ("history", .history), ("battery", .battery),
]

struct BenchResult { var wall: [Double]; var cpu: [Double]; var sampler: [Double]; var pids: Int; var groups: Int; var first: (Double, Double) }

/// Process-wide CPU (all threads, so background readers such as NStat count) and wall per pass.
func benchRun(sources: SamplerSources, passes: Int, gapMs: Int) async -> BenchResult {
    let sampler = Sampler(sources: sources)
    var r = BenchResult(wall: [], cpu: [], sampler: [], pids: 0, groups: 0, first: (0, 0))
    for i in 0..<passes {
        let c0 = selfCPUms(), w0 = wallMs()
        let snap = await sampler.sample()
        let w = wallMs() - w0, c = selfCPUms() - c0
        r.pids = snap.processCount; r.groups = snap.groups.count
        if i == 0 { r.first = (w, c) } else { r.wall.append(w); r.cpu.append(c); r.sampler.append(snap.passMs) }
        try? await Task.sleep(for: .milliseconds(gapMs))
    }
    return r
}

func benchMean(_ v: [Double]) -> Double { v.reduce(0, +) / Double(max(v.count, 1)) }

func runBench(_ args: [String]) async {
    let fast = args.contains("--fast")
    let passes = args.first { $0.hasPrefix("--passes=") }.flatMap { Int($0.dropFirst(9)) } ?? 30
    let gap = fast ? 50 : 1000
    var sources: SamplerSources = .all
    if let a = args.first(where: { $0.hasPrefix("--sources=") }) {
        sources = []
        for n in a.dropFirst(10).split(separator: ",") { if let m = sourceNames.first(where: { $0.0 == n }) { sources.insert(m.1) } }
    }
    if args.contains("--ablate") {
        // CPU per pass of the whole process (all threads); base = libproc only; each source alone; then everything.
        let base = await benchRun(sources: .none, passes: passes, gapMs: gap)
        let baseCPU = benchMean(base.cpu)
        print("cost per source, \(passes) passes at \(gap) ms gap, \(base.pids) pids (process-wide CPU ms per pass, passes 2+; cost = source alone minus base)")
        print(String(format: "  base (libproc + grouping + memory only): cpu %.2f ms  wall %.2f ms", baseCPU, benchMean(base.wall)))
        var sum = 0.0
        for (name, src) in sourceNames {
            let r = await benchRun(sources: src, passes: passes, gapMs: gap)
            let d = benchMean(r.cpu) - baseCPU
            sum += d
            print(String(format: "  %-8@ cpu %.2f ms  (+%.2f ms)  sampler-thread wall %.2f ms", name as NSString, benchMean(r.cpu), d, benchMean(r.sampler)))
        }
        let all = await benchRun(sources: .all, passes: passes, gapMs: gap)
        print(String(format: "  sum of source costs: +%.2f ms", sum))
        print("  ALL ON: cpu " + stats(all.cpu))
        print("  ALL ON: sampler-thread wall (passMs) " + stats(all.sampler))
        print(String(format: "  ALL ON at 1 Hz: %.3f%% of one core (mean cpu ms per pass / 1000 ms)", benchMean(all.cpu) / 10))
        return
    }
    let r = await benchRun(sources: sources, passes: passes, gapMs: gap)
    print("mode: \(fast ? "back-to-back (50 ms gap)" : "1 Hz (1 s gap)"), \(passes) passes, sources \(sources.rawValue), release build expected")
    print("pids: \(r.pids)  groups: \(r.groups)")
    print(String(format: "pass 1 (cold, fills caches): wall %.2f ms, cpu %.2f ms", r.first.0, r.first.1))
    print("passes 2-\(passes) wall ms (caller): " + stats(r.wall))
    print("passes 2-\(passes) passMs (in sampler): " + stats(r.sampler))
    print("passes 2-\(passes) cpu  ms (whole process): " + stats(r.cpu))
    print(String(format: "at 1 Hz: %.3f%% of one core (mean cpu ms per pass / 1000 ms)", benchMean(r.cpu) / 10))
}

// MARK: dump (what the Phase 1 sources return, for a human to read)

func runDump(_ args: [String]) async {
    let passes = args.first { $0.hasPrefix("--passes=") }.flatMap { Int($0.dropFirst(9)) } ?? 8
    let sampler = Sampler()
    var snap = await sampler.sample()
    for _ in 1..<passes { try? await Task.sleep(for: .seconds(1)); snap = await sampler.sample() }
    let sys = snap.system
    func f(_ v: Double?, _ fmt: String = "%.2f") -> String { v.map { String(format: fmt, $0) } ?? "nil" }
    print("system: cpuCores \(f(sys.cpuCoresUsed))/\(sys.cpuCoresTotal) cpuW \(f(sys.cpuPowerW)) gpuW \(f(sys.gpuPowerW)) aneW \(f(sys.anePowerW)) systemW \(f(sys.systemPowerW)) gpuUtil \(f(sys.gpuUtilization, "%.0f"))% thermal \(sys.thermalState) hottest \(f(sys.hottestSensorC, "%.1f"))C helper \(sys.helper)")
    let procs = snap.processes
    print("processes \(procs.count): with gpu \(procs.filter { $0.gpuPercent != nil }.count), net \(procs.filter { $0.netInBytesPerSec != nil }.count), threads \(procs.filter { $0.threads != nil }.count), cwd \(procs.filter { $0.cwd != nil }.count), with ports \(procs.filter { !$0.listeningPorts.isEmpty }.count)")
    print("top GPU %:")
    for p in procs.sorted(by: { ($0.gpuPercent ?? 0) > ($1.gpuPercent ?? 0) }).prefix(4) { print(String(format: "  %6d %-24@ %.2f%%", p.pid, p.name as NSString, p.gpuPercent ?? 0)) }
    print("top network (in+out B/s):")
    for p in procs.sorted(by: { ($0.netInBytesPerSec ?? 0) + ($0.netOutBytesPerSec ?? 0) > ($1.netInBytesPerSec ?? 0) + ($1.netOutBytesPerSec ?? 0) }).prefix(5) {
        print(String(format: "  %6d %-24@ in %.0f out %.0f", p.pid, p.name as NSString, p.netInBytesPerSec ?? 0, p.netOutBytesPerSec ?? 0))
    }
    print("listening:")
    for p in procs.filter({ !$0.listeningPorts.isEmpty }).prefix(8) { print("  \(p.pid) \(p.name) ports \(p.listeningPorts) cwd \(p.cwd ?? "nil") threads \(p.threads.map(String.init) ?? "nil")") }
    if let g = snap.groups.max(by: { ($0.cpuCores ?? 0) < ($1.cpuCores ?? 0) }) {
        let h = await sampler.series(id: g.id, metric: .cpu, seconds: 60)
        print("busiest group \(g.name): cpuHistory \(g.cpuHistory.count) values \(g.cpuHistory.suffix(5).map { String(format: "%.2f", $0) }), series(cpu) \(h.count)")
    }
}

// MARK: cpucheck (mach ticks -> ns against ps)

func runCPUCheck() async {
    let sampler = Sampler()
    let snap = await sampler.sample()
    let own = snap.processes.filter { $0.cumCPUns != nil }.sorted { ($0.cumCPUns ?? 0) > ($1.cumCPUns ?? 0) }
    let pick = Array(own.prefix(12))
    let list = pick.map { String($0.pid) }.joined(separator: ",")
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/ps")
    p.arguments = ["-o", "pid=,time=", "-p", list]
    let pipe = Pipe(); p.standardOutput = pipe
    try? p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    let after = await sampler.sample()
    let afterBy = Dictionary(uniqueKeysWithValues: after.processes.map { ($0.pid, $0) })
    print("pid  ours-before(s) ours-after(s) ps-time(s)  inside-window")
    var allIn = 0, n = 0
    for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
        let f = line.split(separator: " ")
        guard f.count == 2, let pid = Int32(f[0]) else { continue }
        // ps time = [dd-]hh:mm:ss.cc or mm:ss.cc
        var t = String(f[1]); var days = 0.0
        if let d = t.firstIndex(of: "-") { days = Double(t[..<d]) ?? 0; t = String(t[t.index(after: d)...]) }
        var secs = 0.0
        for part in t.split(separator: ":") { secs = secs * 60 + (Double(part) ?? 0) }
        secs += days * 86400
        guard let b = pick.first(where: { $0.pid == pid }), let a = afterBy[pid], let bc = b.cumCPUns, let ac = a.cumCPUns else { continue }
        let bs = Double(bc) / 1e9, as_ = Double(ac) / 1e9
        let inside = secs >= bs - 0.011 && secs <= as_ + 0.011
        n += 1; if inside { allIn += 1 }
        print(String(format: "%-6d %12.2f %12.2f %12.2f  %@", pid, bs, as_, secs, inside ? "yes" : "NO"))
    }
    print("\(allIn) of \(n) ps values fall inside [ours-before, ours-after] (+-10 ms, ps resolution)")
}

// MARK: compare

struct TopRow { var memBytes: Double?; var power: Double?; var cpu: Double? }


func runCompare() async {
    let sampler = Sampler()
    _ = await sampler.sample()          // primer: fills static caches
    try? await Task.sleep(for: .milliseconds(300))

    let outPath = NSTemporaryDirectory() + "lucidbench-top-\(getpid()).txt"
    FileManager.default.createFile(atPath: outPath, contents: nil)
    guard let outHandle = FileHandle(forWritingAtPath: outPath) else { print("cannot open temp file"); return }
    let top = Process()
    top.executableURL = URL(fileURLWithPath: "/usr/bin/top")
    top.arguments = ["-l", "2", "-s", "1", "-stats", "pid,mem,power,cpu"]
    top.standardOutput = outHandle
    try? top.run()

    // Our own samples every 250 ms while top runs; keep cumulative counters per tick.
    struct Tick { var at: UInt64; var by: [Int32: ProcessRecord] }
    var ticks: [Tick] = []
    while top.isRunning {
        let s = await sampler.sample()
        ticks.append(Tick(at: s.timestampNs, by: Dictionary(s.processes.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })))
        try? await Task.sleep(for: .milliseconds(250))
    }
    top.waitUntilExit()
    try? outHandle.close()
    // one more tick right after top exits
    let s = await sampler.sample()
    ticks.append(Tick(at: s.timestampNs, by: Dictionary(s.processes.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })))

    // parse top's second sample
    let text = (try? String(contentsOfFile: outPath, encoding: .utf8)) ?? ""
    try? FileManager.default.removeItem(atPath: outPath)
    var headers = 0
    var topRows: [Int32: TopRow] = [:]
    for line in text.split(separator: "\n") {
        let f = line.split(separator: " ", omittingEmptySubsequences: true)
        if f.first == "PID" { headers += 1; continue }
        guard headers >= 2, f.count >= 3, let pid = Int32(f[0]) else { continue }
        topRows[pid] = TopRow(memBytes: benchParseTopSize(String(f[1])), power: Double(f[2]), cpu: f.count > 3 ? Double(f[3]) : nil)
    }
    guard headers >= 2, ticks.count >= 2 else { print("top output not parsed (headers=\(headers), ticks=\(ticks.count))"); return }

    // Our window: the last tick and the earliest tick that is at least 1.0 s older (top's -s 1 interval).
    let last = ticks[ticks.count - 1]
    let startTick = ticks.last { Double(last.at - $0.at) >= 1.0e9 } ?? ticks[0]
    let window = Double(last.at - startTick.at) / 1e9
    print(String(format: "top rows: %d (second sample)   our window: %.2f s over %d ticks", topRows.count, window, ticks.count))

    // P1: memory
    var considered = 0, within = 0
    var worst: [(Int32, String, Double, Double)] = []
    for (pid, t) in topRows {
        guard let tm = t.memBytes, tm > 50 * 1_048_576, let r = last.by[pid], let fp = r.footprint, r.source == .own else { continue }
        considered += 1
        let diff = abs(Double(fp) - tm) / tm
        if diff <= 0.05 { within += 1 } else { worst.append((pid, r.name, Double(fp), tm)) }
    }
    print("\nP1 memory parity (own-uid pids with top MEM > 50 MB)")
    print("  pids compared: \(considered)   within 5% of top MEM: \(within)   -> " + String(format: "%.1f%%", considered == 0 ? 0 : Double(within) * 100 / Double(considered)))
    for w in worst.sorted(by: { $0.3 > $1.3 }).prefix(10) {
        print("  outside 5%: pid \(w.0) \(w.1) ours " + String(format: "%.1f MB top %.1f MB", w.2 / 1_048_576, w.3 / 1_048_576))
    }


    // P3: CPU % per own pid vs top %CPU (same moment: top's 2nd sample interval vs our window)
    var cpuRows: [(pid: Int32, name: String, top: Double, ours: Double)] = []
    for (pid, t) in topRows {
        guard let tc = t.cpu, let a = startTick.by[pid], let b = last.by[pid], b.id == a.id, b.source == .own,
              let c0 = a.cumCPUns, let c1 = b.cumCPUns, c1 >= c0, b.readAtNs > a.readAtNs else { continue }
        cpuRows.append((pid, b.name, tc, Double(c1 - c0) / Double(b.readAtNs - a.readAtNs) * 100))
    }
    // Steady = our own CPU % in the first and second half of the window agree within 20% (or 1 point), so a
    // small shift between top's window and ours cannot change the answer. Bursty pids are listed but not scored.
    let midTick = ticks.min { abs(Double($0.at) - Double(startTick.at + last.at) / 2) < abs(Double($1.at) - Double(startTick.at + last.at) / 2) } ?? startTick
    func halfCPU(_ pid: Int32, _ a: Tick, _ b: Tick) -> Double? {
        guard let x = a.by[pid], let y = b.by[pid], x.id == y.id, let c0 = x.cumCPUns, let c1 = y.cumCPUns, c1 >= c0, y.readAtNs > x.readAtNs else { return nil }
        return Double(c1 - c0) / Double(y.readAtNs - x.readAtNs) * 100
    }
    let steadySet = Set(cpuRows.compactMap { r -> Int32? in
        guard let h1 = halfCPU(r.pid, startTick, midTick), let h2 = halfCPU(r.pid, midTick, last) else { return nil }
        return abs(h1 - h2) <= max(1, 0.2 * max(h1, h2)) ? r.pid : nil
    })
    let busyCPU = cpuRows.filter { $0.top >= 1 || $0.ours >= 1 }
    let steadyCPU = busyCPU.filter { steadySet.contains($0.pid) }
    if !steadyCPU.isEmpty {
        let ok = steadyCPU.filter { abs($0.top - $0.ours) <= max(2, 0.1 * $0.top) }.count
        print("\nP3 steady pids only: \(steadyCPU.count) of \(busyCPU.count) busy pids are steady; within max(2 points, 10%) of top: \(ok) of \(steadyCPU.count)")
    }
    print("\nP3 CPU % per own pid vs top %CPU (\(cpuRows.count) own pids compared; \(busyCPU.count) with top or ours >= 1%)")
    if !busyCPU.isEmpty {
        let diffs = busyCPU.map { abs($0.top - $0.ours) }.sorted()
        let within5 = busyCPU.filter { abs($0.top - $0.ours) <= 5 }.count
        let withinRel = busyCPU.filter { abs($0.top - $0.ours) <= max(2, 0.1 * $0.top) }.count
        print(String(format: "  median |top - ours| = %.2f points, p90 %.2f, max %.2f; within 5 points: %d of %d; within max(2 points, 10%%): %d of %d", diffs[diffs.count / 2], diffs[min(diffs.count - 1, diffs.count * 9 / 10)], diffs[diffs.count - 1], within5, busyCPU.count, withinRel, busyCPU.count))
        print("  top 10 by top %CPU:   pid      name                          top%    ours%")
        for r in busyCPU.sorted(by: { $0.top > $1.top }).prefix(10) {
            print(String(format: "                        %-8d ", r.pid) + String(r.name.prefix(28)).padding(toLength: 28, withPad: " ", startingAt: 0) + String(format: " %7.1f %8.1f", r.top, r.ours))
        }
    }

    // P2: energy
    struct Row { var pid: Int32; var name: String; var topPower: Double; var cpuPct: Double; var watts: Double; var wake: Double }
    var rows: [Row] = []
    for (pid, t) in topRows {
        guard let tp = t.power, let a = startTick.by[pid], let b = last.by[pid],
              b.id == a.id, b.source == .own,
              let c0 = a.cumCPUns, let c1 = b.cumCPUns, let e0 = a.cumEnergyNJ, let e1 = b.cumEnergyNJ,
              c1 >= c0, e1 >= e0, b.readAtNs > a.readAtNs else { continue }
        let dt = Double(b.readAtNs - a.readAtNs)
        rows.append(Row(pid: pid, name: b.name, topPower: tp, cpuPct: Double(c1 - c0) / dt * 100,
                        watts: Double(e1 - e0) / dt, wake: b.wakeupsPerSec ?? 0))
    }
    print("\nP2 energy: top POWER vs ours (own-uid pids, \(rows.count) compared, our window \(String(format: "%.2f", window)) s)")
    print("  ours: cpu% = 100 x (cpu time delta / wall delta);  W = ri_energy_nj delta / wall delta")
    print("  pid      name                          top POWER   our cpu%   our W    wakeups/s")
    for r in rows.sorted(by: { $0.topPower > $1.topPower }).prefix(15) {
        print(String(format: "  %-8d ", r.pid) + String(r.name.prefix(28)).padding(toLength: 28, withPad: " ", startingAt: 0) + String(format: " %9.1f %10.1f %8.3f %11.0f", r.topPower, r.cpuPct, r.watts, r.wake))
    }
    func pearson(_ x: [Double], _ y: [Double]) -> Double {
        let n = Double(x.count); guard n > 2 else { return .nan }
        let mx = x.reduce(0, +) / n, my = y.reduce(0, +) / n
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for i in 0..<x.count { sxy += (x[i] - mx) * (y[i] - my); sxx += (x[i] - mx) * (x[i] - mx); syy += (y[i] - my) * (y[i] - my) }
        return sxy / (sxx * syy).squareRoot()
    }
    func ranks(_ v: [Double]) -> [Double] {
        let idx = v.indices.sorted { v[$0] < v[$1] }
        var r = [Double](repeating: 0, count: v.count)
        var i = 0
        while i < idx.count {
            var j = i
            while j + 1 < idx.count && v[idx[j + 1]] == v[idx[i]] { j += 1 }
            for k in i...j { r[idx[k]] = Double(i + j) / 2 }
            i = j + 1
        }
        return r
    }
    let tp = rows.map(\.topPower), cp = rows.map(\.cpuPct), wt = rows.map(\.watts)
    let busy = rows.filter { $0.topPower >= 1 || $0.cpuPct >= 1 }
    print(String(format: "\n  all %d pids:  Pearson(top POWER, our cpu%%) = %.3f   Pearson(top POWER, our W) = %.3f", rows.count, pearson(tp, cp), pearson(tp, wt)))
    print(String(format: "                Spearman(top POWER, our cpu%%) = %.3f  Spearman(top POWER, our W) = %.3f", pearson(ranks(tp), ranks(cp)), pearson(ranks(tp), ranks(wt))))
    if busy.count > 2 {
        let btp = busy.map(\.topPower), bcp = busy.map(\.cpuPct), bwt = busy.map(\.watts)
        let diffs = busy.map { abs($0.topPower - $0.cpuPct) }.sorted()
        print(String(format: "  busy pids (top POWER>=1 or cpu%%>=1, n=%d): Pearson cpu%% %.3f, W %.3f; median |top POWER - our cpu%%| = %.2f", busy.count, pearson(btp, bcp), pearson(btp, bwt), diffs[diffs.count / 2]))
        let ratio = busy.filter { $0.watts > 0.01 }.map { $0.topPower / $0.watts }.sorted()
        if !ratio.isEmpty { print(String(format: "  top POWER per our watt (busy, W>0.01): median %.1f, min %.1f, max %.1f (not constant: W is a separate model)", ratio[ratio.count / 2], ratio[0], ratio[ratio.count - 1])) }
        let resid = busy.map { ($0.topPower - $0.cpuPct, $0.wake) }
        print(String(format: "  Pearson(top POWER - our cpu%%, wakeups/s) = %.3f  (the 'wakeup term' check)", pearson(resid.map(\.0), resid.map(\.1))))
    }
}

// MARK: battery (cost of one AppleSmartBattery read, and the macOS health line)

func runBattery(_ args: [String]) {
    guard let src = BatterySource() else { print("no battery on this Mac"); return }
    let n = args.first { $0.hasPrefix("--n=") }.flatMap { Int($0.dropFirst(4)) } ?? 2000
    var wall: [Double] = [], cpu: [Double] = []
    for _ in 0..<n {
        let c0 = selfCPUms(), w0 = wallMs()
        _ = src.read()
        wall.append(wallMs() - w0); cpu.append(selfCPUms() - c0)
    }
    print("BatterySource.read() x\(n): wall ms " + stats(wall))
    print(String(format: "  cpu ms per read (mean over the whole run) %.4f  ->  every 2 s: %.5f%% of one core", cpu.reduce(0, +) / Double(n), cpu.reduce(0, +) / Double(n) / 20))
    if let b = src.read() { print(b) }
    let t0 = wallMs()
    _ = BatteryHealthReader.shared.current()
    print(String(format: "health read started (returns at once): %.3f ms; waiting 1 s for system_profiler...", wallMs() - t0))
    Thread.sleep(forTimeInterval: 1.0)
    print("health:", BatteryHealthReader.shared.current().map(String.init) ?? "nil")
}

/// One real on-device generation for 3 local executables with no KB entry. Headless: no window.
func runAI() async {
    let client = AppleModelClient()
    let av = client.availability
    print("model availability: \(av)" + (av.reason.map { "  (\($0))" } ?? ""))
    let sampler = Sampler()
    _ = await sampler.sample()
    try? await Task.sleep(nanoseconds: 1_000_000_000)
    let snap = await sampler.sample()
    let provider = FactsProvider()
    var picks: [(ProcessRecord, ProcessFacts)] = []
    var seen = Set<String>()
    // Prefer user-owned processes outside the system folders, then anything else.
    func sys(_ p: ProcessRecord) -> Bool { p.path.hasPrefix("/System/") || p.path.hasPrefix("/usr/") || p.path.hasPrefix("/Library/Apple/") }
    let all = snap.processes.filter { !$0.path.isEmpty }.sorted { $0.name < $1.name }
    let ordered = all.filter { !sys($0) } + all.filter { sys($0) && $0.uid != 0 } + all.filter { sys($0) && $0.uid == 0 }
    for p in ordered where picks.count < 3 {
        guard KB.entry(for: p) == nil, seen.insert(p.path).inserted else { continue }
        let f = await provider.facts(for: p, in: snap)
        if f.kbEntry != nil { continue }
        picks.append((p, f))
    }
    guard av == .available else {
        print("not generating (model unavailable). Prompts that would be sent (on this Mac only):")
        for (p, f) in picks { print("---\n" + AIPrompt.build(AIInput.make(process: p, facts: f))) }
        return
    }
    let explainer = AIExplainer(client: client, cacheFile: nil)
    for (p, f) in picks {
        let input = AIInput.make(process: p, facts: f)
        let c0 = selfCPUms(), w0 = wallMs()
        let r = await explainer.explain(input)
        let wall = wallMs() - w0, cpu = selfCPUms() - c0
        print("---\n\(p.name)  \(p.path)  uid \(p.uid)")
        if let g = r?.guess {
            print(String(format: "  latency %.0f ms  app CPU %.0f ms", wall, cpu))
            print("  category: \(g.category.rawValue)  safeToQuit: \(g.safeToQuit)  clamped: \(g.clamped)")
            print("  \(g.explanation)  (\(g.explanation.count) chars)")
        } else { print(String(format: "  no result after %.0f ms", wall)) }
    }
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "bench": await runBench(args)
case "compare": await runCompare()
case "cpucheck": await runCPUCheck()
case "dump": await runDump(args)
case "battery": runBattery(args)
case "ai": await runAI()
default:
    print("usage: LucidBench bench [--fast] | compare | cpucheck | ai")
}
