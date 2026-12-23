import Foundation
import LucidCore
import LucidHelperKit
import LucidShared

// Command-line proofs for the root helper (called from main.swift; the helper accepts only this app).

func fmtBytes(_ b: UInt64?) -> String {
    guard let b else { return "unavailable" }
    return String(format: "%.1f MB", Double(b) / 1_048_576)
}
func fmtCPU(_ ns: UInt64?) -> String {
    guard let ns else { return "unavailable" }
    return String(format: "%.2f s", Double(ns) / 1e9)
}

/// Runs a tool and returns what it printed; nil when it could not start (reading a pipe of a process that never ran would block).
private func capture(_ path: String, _ args: [String]) -> String? {
    let p = Process(); p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe(); p.standardOutput = pipe
    do { try p.run() } catch { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

func processNames() -> [Int32: String] {
    var out: [Int32: String] = [:]
    guard let text = capture("/bin/ps", ["-Ax", "-o", "pid=,comm="]) else { return out }
    for line in text.split(separator: "\n") {
        let t = line.drop(while: { $0 == " " })
        guard let sp = t.firstIndex(of: " "), let pid = Int32(t[..<sp]) else { continue }
        out[pid] = (String(t[sp...]).trimmingCharacters(in: .whitespaces) as NSString).lastPathComponent
    }
    out[0] = "kernel_task"
    return out
}

/// Parses top's MEM column: "123M", "45K+", "1G", "12B-".
func parseTopMem(_ s: String) -> UInt64? {
    var t = s
    while let l = t.last, l == "+" || l == "-" { t.removeLast() }
    guard let unit = t.last else { return nil }
    let mult: Double
    switch unit {
    case "B": mult = 1
    case "K": mult = 1024
    case "M": mult = 1_048_576
    case "G": mult = 1_073_741_824
    case "T": mult = 1_099_511_627_776
    default: return nil
    }
    guard let v = Double(t.dropLast()) else { return nil }
    return UInt64(v * mult)
}

/// Runs `top -l <samples> -stats pid,mem` and returns pid -> bytes from the last sample. (The first sample already has memory and returns fast.)
func topMem(samples: Int) -> [Int32: UInt64] {
    let args = ["-l", "\(samples)"] + (samples > 1 ? ["-s", "1"] : []) + ["-stats", "pid,mem"]
    guard let text = capture("/usr/bin/top", args) else { return [:] }
    var headers = 0
    var out: [Int32: UInt64] = [:]
    for line in text.split(separator: "\n") {
        let f = line.split(separator: " ", omittingEmptySubsequences: true)
        if f.first == "PID" { headers += 1; continue }
        guard headers >= samples, f.count >= 2, let pid = Int32(f[0]), let m = parseTopMem(String(f[1])) else { continue }
        out[pid] = m
    }
    return out
}
func topMemSecondSample() -> [Int32: UInt64] { topMem(samples: 2) }
func topMemFirstSample() -> [Int32: UInt64] { topMem(samples: 1) }

func runHelperHook(_ args: [String]) async {
    let client = HelperClient(timeout: 10)
    do {
        if args.contains("--helper-ping") {
            print(try await client.ping())
        }
        if args.contains("--helper-sample") || args.contains("--helper-compare") {
            let snap = try await client.sampleAll()
            let names = processNames()
            let samples = snap.samples
            if args.contains("--helper-sample") {
                print("helperUID=\(snap.helperUID) pids=\(samples.count) readable=\(samples.filter { $0.physFootprint != nil }.count)")
                for want in ["WindowServer", "kernel_task"] {
                    if let s = samples.first(where: { names[$0.pid] == want }) {
                        print("\(want) pid=\(s.pid) footprint=\(fmtBytes(s.physFootprint)) cpuTime=\(fmtCPU(s.cpuTimeNs))")
                    } else { print("\(want): not in snapshot") }
                }
                print("top 10 by footprint:")
                for s in samples.sorted(by: { ($0.physFootprint ?? 0) > ($1.physFootprint ?? 0) }).prefix(10) {
                    print(String(format: "  %6d  %-28@  %@", s.pid, (names[s.pid] ?? "?") as NSString, fmtBytes(s.physFootprint) as NSString))
                }
            }
            if args.contains("--helper-compare") {
                let top = topMemSecondSample()
                var big = 0, within = 0, missing = 0
                var worst: [(Int32, UInt64, UInt64)] = []
                for s in samples {
                    guard let ours = s.physFootprint, let t = top[s.pid], t > 50 * 1_048_576 else { continue }
                    big += 1
                    let diff = abs(Double(ours) - Double(t)) / Double(t)
                    if diff <= 0.05 { within += 1 } else { worst.append((s.pid, ours, t)) }
                }
                for s in samples where s.physFootprint == nil && top[s.pid] != nil { missing += 1 }
                print("top pids=\(top.count) helper pids=\(samples.count) pids above 50 MB in top: \(big)")
                if big > 0 { print(String(format: "within 5%%: %d of %d = %.1f%%", within, big, 100 * Double(within) / Double(big))) }
                print("pids top shows but helper could not read: \(missing)")
                for (pid, o, t) in worst.prefix(10) {
                    print("  outside 5%: pid \(pid) \(names[pid] ?? "?") ours=\(fmtBytes(o)) top=\(fmtBytes(t))")
                }
                if let ws = samples.first(where: { names[$0.pid] == "WindowServer" }), let t = top[ws.pid] {
                    print("WindowServer pid=\(ws.pid) ours=\(fmtBytes(ws.physFootprint)) top=\(fmtBytes(t))")
                }
            }
        }
    } catch {
        print("helper error: \(error)")
    }
}


// MARK: --engine-check (exit tests E1 and E2, run from the installed app)

/// Runs the Sampler with the real HelperClient for 10 s, then prints counts by DataSource, WindowServer and
/// kernel_task numbers, the helper health and a memory comparison with `top -l 1` read back to back.
func runEngineCheck() async {
    setvbuf(stdout, nil, _IOLBF, 0)
    guard let source = PrivilegedSourceFactory.make() else {
        print("engine-check: not running as \(LucidIDs.appBundleID): no helper client (run the installed app binary)")
        return
    }
    let sampler = Sampler(privileged: source)
    var last: Snapshot?
    var passMs: [Double] = [], cpuMs: [Double] = []
    func selfCPU() -> Double {
        var ru = rusage(); getrusage(RUSAGE_SELF, &ru)
        func ms(_ t: timeval) -> Double { Double(t.tv_sec) * 1000 + Double(t.tv_usec) / 1000 }
        return ms(ru.ru_utime) + ms(ru.ru_stime)
    }
    for i in 0..<10 {
        let c0 = selfCPU()
        let s = await sampler.sample()
        last = s
        if i > 0 { passMs.append(s.passMs); cpuMs.append(selfCPU() - c0) }
        try? await Task.sleep(for: .seconds(1))
    }
    guard let snap = last else { return }
    let procs = snap.processes
    var counts: [String: Int] = ["own": 0, "helper": 0, "unavailable": 0]
    for p in procs {
        switch p.source {
        case .own: counts["own", default: 0] += 1
        case .helper: counts["helper", default: 0] += 1
        case .unavailable: counts["unavailable", default: 0] += 1
        }
    }
    print("helper health: \(snap.system.helper)")
    if CommandLine.arguments.contains("--dead-sim") { await runDeadHelperSim() }
    print("processes: \(procs.count)  own=\(counts["own"]!) helper=\(counts["helper"]!) unavailable=\(counts["unavailable"]!)")
    for p in procs where p.source == .unavailable { print("  unavailable: pid \(p.pid) \(p.name)") }
    print("E1 \(counts["unavailable"] == 0 && snap.system.helper != .unknown ? "PASS" : "FAIL"): 0 processes with source .unavailable (helper must be running)")
    for want in ["WindowServer", "kernel_task"] {
        if let p = procs.first(where: { $0.name == want }) {
            print(String(format: "%@ pid=%d source=%@ memory=%@ cpu=%@ cores energy=%@ W gpu=%@ %%", want, p.pid, "\(p.source)",
                         fmtBytes(p.footprint), p.cpuCores.map { String(format: "%.3f", $0) } ?? "nil",
                         p.energyW.map { String(format: "%.3f", $0) } ?? "nil", p.gpuPercent.map { String(format: "%.2f", $0) } ?? "nil"))
        } else { print("\(want): not found") }
    }
    let sys = snap.system
    func f(_ v: Double?, _ fmt: String = "%.2f") -> String { v.map { String(format: fmt, $0) } ?? "nil" }
    print("system: cpuCores \(f(sys.cpuCoresUsed))/\(sys.cpuCoresTotal) cpuW \(f(sys.cpuPowerW)) gpuW \(f(sys.gpuPowerW)) aneW \(f(sys.anePowerW)) systemW \(f(sys.systemPowerW)) gpuUtil \(f(sys.gpuUtilization, "%.0f"))% thermal \(sys.thermalState) hottest \(f(sys.hottestSensorC, "%.1f"))C")
    print(String(format: "sampler passes 2-10 with the helper: mean %.2f ms wall (passMs), mean %.2f ms process CPU", passMs.reduce(0, +) / Double(max(passMs.count, 1)), cpuMs.reduce(0, +) / Double(max(cpuMs.count, 1))))
    // Helper round trip, measured alone (XPC + plist decode), 10 calls.
    let hc = HelperClient()
    var rt: [Double] = [], rtCPU: [Double] = []
    for _ in 0..<10 {
        let t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), c0 = selfCPU()
        _ = try? await hc.sampleAll()
        rt.append(Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6); rtCPU.append(selfCPU() - c0)
    }
    var lat: [Double] = []
    for _ in 0..<5 {
        try? await Task.sleep(for: .milliseconds(700))
        let t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        _ = await source.latest()
        lat.append(Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6)
    }
    print("HelperClient.latest() wait per call (ms): \(lat.map { String(format: "%.1f", $0) })")
    print(String(format: "helper sampleAll round trip (wall): mean %.2f ms max %.2f ms; process CPU for the call (client side, decode): mean %.2f ms", rt.reduce(0, +) / 10, rt.max() ?? 0, rtCPU.reduce(0, +) / 10))

    // Memory vs top, back to back: our sample right before and right after `top -l 1`.
    let before = await sampler.sample()
    let top = topMemFirstSample()
    let after = await sampler.sample()
    func compare(_ s: Snapshot, label: String) {
        let by = Dictionary(s.processes.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var big = 0, within = 0
        var worst: [(Int32, String, UInt64, UInt64)] = []
        for (pid, t) in top where t > 50 * 1_048_576 {
            guard let r = by[pid], let fp = r.footprint else { continue }
            big += 1
            if abs(Double(fp) - Double(t)) / Double(t) <= 0.05 { within += 1 } else { worst.append((pid, r.name, fp, t)) }
        }
        print(String(format: "memory vs top (%@): %d of %d pids above 50 MB within 5%% = %.1f%%", label, within, big, big == 0 ? 0 : 100 * Double(within) / Double(big)))
        for w in worst.sorted(by: { $0.3 > $1.3 }).prefix(8) { print("  outside 5%: pid \(w.0) \(w.1) ours \(fmtBytes(w.2)) top \(fmtBytes(w.3))") }
    }
    print("top pids: \(top.count)")
    compare(before, label: "sample before top")
    compare(after, label: "sample after top")
}

/// Simulates "enabled but not answering": a client for a mach service that does not exist, while the real
/// SMAppService status still says enabled.
func runDeadHelperSim() async {
    let dead = HelperClient(timeout: 2, machService: LucidIDs.helperMachService + ".doesnotexist")
    for i in 1...6 {
        let snap = await dead.latest()
        print("dead helper, call \(i): snapshot \(snap == nil ? "nil" : "present"), health \(await dead.helperHealth())")
        try? await Task.sleep(for: .seconds(1))
    }
}
