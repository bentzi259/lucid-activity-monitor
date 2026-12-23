import Testing
import Foundation
import LucidCore
@testable import LucidInsight

/// E6 evidence: runs the rules on a live snapshot (LucidCore.Sampler, two samples 1 s apart) and prints what it finds.
@Test func diagnosisOnLiveSnapshot() async {
    let snap = await LiveSnapshot.get()
    let m = snap.memory
    func g(_ b: UInt64) -> String { String(format: "%.1f GB", Double(b) / 1_073_741_824) }
    print("LIVE-DIAG input: \(snap.processCount) processes, \(snap.groups.count) groups; memory used \(g(m.used)) of \(g(m.total)), "
          + "compressed \(g(m.compressed)), swap \(String(format: "%.0f", m.swapUsedMiB)) MiB, pressure level \(m.pressureLevel); "
          + "cpuCoresUsed \(snap.system.cpuCoresUsed.map { String(format: "%.2f", $0) } ?? "nil") of \(snap.system.cpuCoresTotal); "
          + "systemPowerW \(snap.system.systemPowerW.map { String(format: "%.1f", $0) } ?? "nil"); thermal \(snap.system.thermalState); helper \(snap.system.helper)")
    let top = snap.groups.compactMap { gr in gr.footprint.map { (gr.name, $0) } }.sorted { $0.1 > $1.1 }.prefix(3)
    print("LIVE-DIAG top memory groups: " + top.map { "\($0.0) \(g($0.1))" }.joined(separator: ", "))
    let findings = Diagnosis.run(snap)
    print("LIVE-DIAG \(findings.count) finding(s)")
    for f in findings {
        print("LIVE-DIAG [\(f.severity)] \(f.id): \(f.title)")
        print("LIVE-DIAG     \(f.detail)")
        for a in f.advice { print("LIVE-DIAG     - \(a)") }
    }
    // The same snapshot with the pressure forced to "warning": shows the memory rule on real group numbers.
    var forced = snap
    forced.memory.pressureLevel = 2
    let mem = Diagnosis.run(forced).first { $0.id == "memory-pressure" }
    print("LIVE-DIAG (pressure forced to warning on the same snapshot) \(mem?.detail ?? "none")")
    #expect(mem != nil)
    #expect(Diagnosis.run(snap) == findings, "pure: same input, same output")
}
