import Testing
import Foundation
import LucidCore
@testable import LucidInsight

private let GiB = Syn.GiB

@Test func idleMacHasNoFindings() {
    #expect(Diagnosis.run(Syn.idle()).isEmpty)
}

@Test func memoryPressureEdges() {
    let groups = [
        Syn.group("a", "Chrome", footprint: 9 * GiB), Syn.group("b", "Xcode", footprint: 6 * GiB),
        Syn.group("c", "Slack", footprint: 2 * GiB), Syn.group("d", "Notes", footprint: 1 * GiB),
    ]
    #expect(Diagnosis.run(Syn.snapshot(groups: groups, memory: Syn.memory(swapMiB: 20_000, level: 1))).isEmpty,
            "swap alone, with normal pressure, is not a finding")
    let w = Diagnosis.run(Syn.snapshot(groups: groups, memory: Syn.memory(compressed: 8 * GiB, swapMiB: 16_179, level: 2)))
    #expect(w.count == 1 && w[0].id == "memory-pressure" && w[0].severity == .warning)
    // numbers come from the snapshot: swap 16179 MiB = 15.8 GB, compressed 8.0 GB, top 3 only
    #expect(w[0].detail.contains("15.8 GB swapped"))
    #expect(w[0].detail.contains("compressed 8.0 GB"))
    #expect(w[0].detail.contains("Chrome 9.0 GB") && w[0].detail.contains("Xcode 6.0 GB") && w[0].detail.contains("Slack 2.0 GB"))
    #expect(!w[0].detail.contains("Notes"))
    #expect(w[0].advice.first == "Quit Chrome (9.0 GB) if you are done with it.")
    #expect(w[0].relatedIDs == ["a", "b", "c"])
    let c = Diagnosis.run(Syn.snapshot(groups: groups, memory: Syn.memory(level: 4)))
    #expect(c[0].severity == .critical)
}

@Test func cpuSaturationEdges() {
    let g = [Syn.group("a", "Blender", cpu: 12), Syn.group("b", "Safari", cpu: 3), Syn.group("c", "Mail", cpu: 0.5), Syn.group("d", "Notes", cpu: 0.2)]
    // 18 cores: 0.85 -> 15.3, 0.95 -> 17.1
    #expect(Diagnosis.run(Syn.snapshot(groups: g, cpuUsed: 15.29)).isEmpty)
    let w = Diagnosis.run(Syn.snapshot(groups: g, cpuUsed: 15.3))
    #expect(w.count == 1 && w[0].id == "cpu-saturated" && w[0].severity == .warning)
    #expect(w[0].detail.contains("15.3 of 18 CPU cores"))
    #expect(w[0].detail.contains("Blender 12.0 cores, Safari 3.0 cores, Mail 0.5 cores"))
    #expect(!w[0].detail.contains("Notes"))
    #expect(Diagnosis.run(Syn.snapshot(groups: g, cpuUsed: 17.0))[0].severity == .warning)
    #expect(Diagnosis.run(Syn.snapshot(groups: g, cpuUsed: 17.1))[0].severity == .critical)
    #expect(Diagnosis.run(Syn.snapshot(groups: g, cpuUsed: nil)).isEmpty)
    #expect(Diagnosis.run(Syn.snapshot(groups: g, cpuUsed: 20, cores: 0)).isEmpty)
}

@Test func runawayEdges() {
    func run(_ h: [Float]) -> [Finding] { Diagnosis.run(Syn.snapshot(groups: [Syn.group("n", "node", cpu: 1, history: h)])) }
    #expect(run(Array(repeating: 1.0, count: 30)).first?.id == "cpu-runaway:n")
    // a longer history uses only the last 30 values
    #expect(run(Array(repeating: 0, count: 30) + Array(repeating: 1.0, count: 30)).count == 1)
    #expect(run(Array(repeating: 1.0, count: 29)).isEmpty, "needs 30 seconds of history")
    #expect(run(Array(repeating: 0.89, count: 30)).isEmpty, "mean just under 0.9 cores")
    #expect(run(Array(repeating: 0.9, count: 30)).count == 1, "mean exactly 0.9 cores")
    // a burst: 15 s at 1.9 cores, 15 s idle: mean 0.95 but only half the values are busy
    #expect(run(Array(repeating: 1.9, count: 15) + Array(repeating: 0, count: 15)).isEmpty)
    // 27 of 30 busy (90%) fires, 26 of 30 does not
    #expect(run(Array(repeating: 1.2, count: 27) + Array(repeating: 0, count: 3)).count == 1)
    #expect(run(Array(repeating: 1.2, count: 26) + Array(repeating: 0, count: 4)).isEmpty)
    let f = run(Array(repeating: 1.0, count: 30))[0]
    #expect(f.detail.contains("1.0 CPU cores on average for the last 30 seconds"))
}

@Test func powerEdges() {
    let g = [Syn.group("a", "Blender", energy: 22.5), Syn.group("b", "Safari", energy: 3.2), Syn.group("c", "Tiny", energy: 0.4)]
    // 14 cores: 3 W per core = 42 W
    #expect(Diagnosis.run(Syn.snapshot(groups: g, cores: 14, power: 41.9)).isEmpty)
    let f = Diagnosis.run(Syn.snapshot(groups: g, cores: 14, power: 42))
    #expect(f.count == 1 && f[0].id == "power-high")
    #expect(f[0].detail.contains("42 W") && f[0].detail.contains("Blender 22.5 W, Safari 3.2 W"))
    #expect(!f[0].detail.contains("Tiny"), "under 0.5 W is not named")
    #expect(Diagnosis.run(Syn.snapshot(groups: g, power: nil)).isEmpty)
}

@Test func powerThresholdScalesWithTheMachine() {
    #expect(DiagnosisThresholds.systemPowerWatts(cores: 8) == 24)
    #expect(DiagnosisThresholds.systemPowerWatts(cores: 4) == 20)       // floor
    #expect(DiagnosisThresholds.systemPowerWatts(cores: 64) == 120)     // ceiling
    #expect(DiagnosisThresholds.systemPowerWatts(cores: 0) == 40)       // unknown: the old default
    let g = [Syn.group("a", "Blender", energy: 22.5)]
    // 30 W: heavy on an 8-core Air, ordinary on a 32-core Ultra (96 W)
    #expect(Diagnosis.run(Syn.snapshot(groups: g, cores: 8, power: 30)).count == 1)
    #expect(Diagnosis.run(Syn.snapshot(groups: g, cores: 32, power: 30)).isEmpty)
}

@Test func thermalEdges() {
    let g = [Syn.group("a", "Blender", cpu: 9)]
    #expect(Diagnosis.run(Syn.snapshot(groups: g, thermal: 1)).isEmpty)
    #expect(Diagnosis.run(Syn.snapshot(groups: g, thermal: 2))[0].severity == .warning)
    let c = Diagnosis.run(Syn.snapshot(groups: g, thermal: 3))
    #expect(c[0].id == "thermal" && c[0].severity == .critical && c[0].detail.contains("Blender 9.0 cores"))
}

@Test func diskEdges() {
    let limit = 100.0 * 1024 * 1024
    #expect(Diagnosis.run(Syn.snapshot(groups: [Syn.group("a", "Backup", disk: limit - 1)])).isEmpty)
    let f = Diagnosis.run(Syn.snapshot(groups: [Syn.group("a", "Backup", disk: limit)]))
    #expect(f.count == 1 && f[0].id == "disk-heavy:a" && f[0].detail.contains("105 MB/s"))
}

@Test func gpuEdges() {
    #expect(Diagnosis.run(Syn.snapshot(groups: [Syn.group("a", "Game", gpu: 49.9)])).isEmpty)
    let f = Diagnosis.run(Syn.snapshot(groups: [Syn.group("a", "Game", gpu: 50)]))
    #expect(f.count == 1 && f[0].id == "gpu-heavy:a" && f[0].detail.contains("50%"))
}

@Test func helperFindings() {
    let a = Diagnosis.run(Syn.snapshot(helper: .needsApproval))
    #expect(a.count == 1 && a[0].severity == .info)
    #expect(a[0].advice == ["Turn it on in System Settings > General > Login Items & Extensions."])
    let b = Diagnosis.run(Syn.snapshot(helper: .enabledNotAnswering))
    #expect(b.count == 1 && b[0].id == "helper-not-answering" && b[0].severity == .info)
    for h in [HelperHealth.unknown, .notRegistered, .running(version: "1")] {
        #expect(Diagnosis.run(Syn.snapshot(helper: h)).isEmpty)
    }
}

@Test func findingsAreSortedBySeverityThenImpact() {
    let g = [Syn.group("a", "Game", gpu: 80), Syn.group("b", "Backup", disk: 300 * 1024 * 1024),
             Syn.group("m", "Chrome", footprint: 20 * GiB, cpu: 1)]
    let s = Diagnosis.run(Syn.snapshot(groups: g, memory: Syn.memory(level: 4), thermal: 2, helper: .needsApproval))
    // critical first; warnings by impact (GPU 0.80, thermal 2/3, disk 0.29); info last.
    #expect(s.map(\.id) == ["memory-pressure", "gpu-heavy:a", "thermal", "disk-heavy:b", "helper-approval"])
}

@Test func diagnosisIsPure() {
    let s = Syn.snapshot(groups: [Syn.group("a", "Game", gpu: 80)], thermal: 2)
    #expect(Diagnosis.run(s) == Diagnosis.run(s))
}
