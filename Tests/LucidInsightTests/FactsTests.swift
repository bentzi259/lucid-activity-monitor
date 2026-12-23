import Testing
import Foundation
import LucidCore
@testable import LucidInsight

/// One live snapshot (two samples, 1 s apart), taken once and shared by the tests that need real processes.
actor LiveSnapshot {
    static let shared = LiveSnapshot()
    private var cached: Snapshot?
    static func get() async -> Snapshot { await shared.snapshot() }
    func snapshot() async -> Snapshot {
        if let c = cached { return c }
        let s = Sampler()
        _ = await s.sample()
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let snap = await s.sample()
        cached = snap
        return snap
    }
}

private func find(_ snap: Snapshot, _ name: String) -> ProcessRecord? { snap.processes.first { $0.name == name } }

@Test func signerKinds() {
    #expect(FactsProvider.signer(path: "/bin/ls").kind == .apple)
    #expect(FactsProvider.signer(path: "/usr/sbin/cfprefsd").kind == .apple)
    #expect(FactsProvider.signer(path: "/nonexistent/thing").kind == .unknown)
}

@Test func signerAdHocAndUnsigned() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lucid-facts-\(getpid())")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let bin = dir.appendingPathComponent("tool").path
    try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: bin)
    // stripped copy: remove the signature, then it is unsigned
    func run(_ args: [String]) throws {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign"); p.arguments = args
        p.standardError = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
    }
    try run(["--remove-signature", bin])
    #expect(FactsProvider.signer(path: bin).kind == .unsigned)
    try run(["-s", "-", "-f", bin])
    #expect(FactsProvider.signer(path: bin).kind == .adHoc)
}

@Test func developerIDSignerFromInstalledApps() throws {
    // Any installed Developer ID app will do; skip when none is present.
    let candidates = ["/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", "/Applications/Docker.app/Contents/MacOS/Docker Desktop",
                      "/Applications/Visual Studio Code.app/Contents/MacOS/Electron", "/Applications/Slack.app/Contents/MacOS/Slack"]
    guard let path = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) else { return }
    guard case .developerID(let team, let name) = FactsProvider.signer(path: path).kind else {
        Issue.record("not Developer ID: \(path)"); return
    }
    #expect(team.count == 10 && !name.isEmpty && !name.contains("(") && !name.contains(":"))
}

@Test func argumentsOfOwnProcess() {
    let a = FactsProvider.arguments(pid: getpid())
    #expect(a != nil && a!.count >= 1)
    #expect(FactsProvider.arguments(pid: 1) == nil, "launchd belongs to root")
}

@Test func parentChainAndResponsibleApp() async {
    let main = Syn.process(10, "Slack", path: "/Applications/Slack.app/Contents/MacOS/Slack", ppid: 1, group: "slack")
    let helper = Syn.process(11, "Slack Helper", path: "/Applications/Slack.app/Contents/Frameworks/H.app/Contents/MacOS/Slack Helper", ppid: 10, group: "slack")
    let launchd = Syn.process(1, "launchd", uid: 0, path: "/sbin/launchd", ppid: 0, group: "sys")
    let snap = Syn.snapshot(groups: [Syn.group("slack", "Slack", processes: [main, helper]), Syn.group("sys", "System", kind: .system, processes: [launchd])])
    let f = await FactsProvider().facts(for: helper, in: snap)
    #expect(f.parentChain == [ParentLink(pid: 10, name: "Slack"), ParentLink(pid: 1, name: "launchd")])
    #expect(f.responsibleApp == "Slack")
    let fm = await FactsProvider().facts(for: main, in: snap)
    #expect(fm.responsibleApp == nil, "the main process is the app itself")
}

@Test func liveFactsForWellKnownProcesses() async throws {
    let snap = await LiveSnapshot.get()
    let fp = FactsProvider()
    let ws = try #require(find(snap, "WindowServer"))
    let f = await fp.facts(for: ws, in: snap)
    #expect(f.signer?.kind == .apple)
    #expect(f.launchdJob?.label == "com.apple.WindowServer")
    #expect(f.manPage == "WindowServer(8)")
    #expect(f.arguments == nil, "root process: no arguments")
    #expect(f.summary.hasPrefix("Apple system daemon"), "\(f.summary)")
    #expect(f.parentChain.last?.name == "launchd")
    if let mds = find(snap, "mds") {
        let m = await fp.facts(for: mds, in: snap)
        #expect(m.manPage == "mds(8)" && m.launchdJob?.label == "com.apple.metadata.mds")
    }
    if let kt = find(snap, "kernel_task") {
        let k = await fp.facts(for: kt, in: snap)
        #expect(k.path.isEmpty)
        #expect(!k.summary.isEmpty)
    }
    // own process: arguments present
    let me = try #require(snap.processes.first { $0.pid == getpid() })
    let mf = await fp.facts(for: me, in: snap)
    #expect(mf.arguments?.isEmpty == false)
}

@Test func factsCoverageAndLatency() async throws {
    let snap = await LiveSnapshot.get()
    let fp = FactsProvider()

    // Index build, once.
    let t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    await fp.prewarm()
    let indexMs = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6
    let nJobs = await fp.launchdProgramCount()

    // 20 real processes: cold (first time for the path) then warm (cached).
    let wanted = ["WindowServer", "kernel_task", "com.apple.Virtualization.VirtualMachine", "node", "Code Helper", "Code Helper (Renderer)",
                  "Google Chrome Helper", "Google Chrome Helper (Renderer)", "Google Chrome Helper (GPU)", "mds_stores", "mds", "Finder", "Dock",
                  "launchd", "Claude", "claude", "zsh", "Safari", "Slack", "Ghostty", "iTerm2", "Terminal", "trustd", "cfprefsd", "coreaudiod",
                  "bluetoothd", "powerd", "logd", "distnoted", "SystemUIServer"]
    var picked: [ProcessRecord] = []
    var seenPaths = Set<String>()
    for n in wanted {
        if let p = snap.processes.first(where: { $0.name == n || $0.name.hasPrefix(n) }), seenPaths.insert(p.path).inserted { picked.append(p) }
        if picked.count == 20 { break }
    }
    var cold: [(String, Double)] = [], warm: [Double] = []
    for p in picked {
        let a = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        _ = await fp.facts(for: p, in: snap)
        let b = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        _ = await fp.facts(for: p, in: snap)
        let c = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        cold.append((p.name, Double(b - a) / 1e6)); warm.append(Double(c - b) / 1e6)
    }
    print("FACTS-LATENCY launchd index build \(String(format: "%.1f", indexMs)) ms (\(nJobs) program paths)")
    for (i, c) in cold.enumerated() { print("FACTS-LATENCY \(picked[i].name): cold \(String(format: "%.2f", c.1)) ms, warm \(String(format: "%.3f", warm[i])) ms") }
    let maxCold = cold.map(\.1).max() ?? 0
    let meanCold = cold.map(\.1).reduce(0, +) / Double(max(cold.count, 1))
    print("FACTS-LATENCY n=\(picked.count) cold mean \(String(format: "%.2f", meanCold)) ms, cold max \(String(format: "%.2f", maxCold)) ms, warm max \(String(format: "%.3f", warm.max() ?? 0)) ms")
    #expect(picked.count >= 10)
    #expect(maxCold < 300, "E5: cold facts under 300 ms")

    // Coverage over ALL running processes.
    var withFact = 0, strict = 0, total = 0
    var missing: [String] = []
    let t1 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    for p in snap.processes {
        let f = await fp.facts(for: p, in: snap)
        total += 1
        if f.hasFactBeyondPath { withFact += 1 } else { missing.append("\(p.name) [\(p.path)]") }
        if f.signer.map({ $0.kind != .unknown }) == true || f.launchdJob != nil || f.manPage != nil || f.bundleID != nil { strict += 1 }
    }
    let allMs = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t1) / 1e6
    let pct = Double(withFact) / Double(total) * 100
    print("FACTS-COVERAGE \(withFact) of \(total) processes = \(String(format: "%.1f", pct))% have a fact beyond the path (\(strict) without counting the responsible-app link); all facts built in \(String(format: "%.0f", allMs)) ms")
    print("FACTS-COVERAGE without any fact: \(missing.prefix(40).joined(separator: "; "))")
    #expect(pct >= 95)
}

@Test func summaryExamples() {
    var f = ProcessFacts(pid: 1, name: "WindowServer", path: "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer")
    f.signer = SignerInfo(kind: .apple)
    f.launchdJob = LaunchdJob(label: "com.apple.WindowServer", plistPath: "/x", domain: "system daemon")
    #expect(FactsProvider.summary(f) == "Apple system daemon \u{00B7} launchd job com.apple.WindowServer")
    var h = ProcessFacts(pid: 2, name: "com.docker.helper", path: "/Applications/Docker.app/Contents/MacOS/Docker Desktop.app/Contents/MacOS/com.docker.helper")
    h.signer = SignerInfo(kind: .developerID(team: "9BNSXJN65R", name: "Docker Inc"))
    #expect(FactsProvider.summary(h) == "Developer ID app helper \u{00B7} Docker Inc")
}
