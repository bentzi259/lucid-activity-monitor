import Testing
import Foundation
import LucidCore
@testable import LucidInsight

@Suite struct InspectorMathTests {
    static let GiB = Syn.GiB

    // family chain
    @Test func familyChainIsRealPpidChainOldestFirst() {
        let a = Syn.process(1, "launchd", ppid: 0, group: "sys")
        let b = Syn.process(50, "volta-shim", ppid: 1, group: "sys")
        let c = Syn.process(60, "node", ppid: 50, group: "sys")
        let d = Syn.process(70, "node", ppid: 60, group: "sys")
        let snap = Syn.snapshot(groups: [Syn.group("sys", "System", kind: .system, processes: [a, b, c, d])])
        let steps = Family.steps(of: d, in: snap)
        #expect(steps.map(\.pid) == [1, 50, 60, 70])
        #expect(steps.last?.kind == .me)
        #expect(steps.dropLast().allSatisfy { $0.kind == .ancestor })
        #expect(steps.last?.id == d.id)
    }

    @Test func familyChainStopsAtMissingParentAndCycles() {
        let lone = Syn.process(70, "x", ppid: 999, group: "g")
        #expect(Family.steps(of: lone, byPid: [70: lone]).map(\.pid) == [70])
        let x = Syn.process(10, "x", ppid: 11, group: "g"), y = Syn.process(11, "y", ppid: 10, group: "g")
        #expect(Family.steps(of: x, byPid: [10: x, 11: y]).map(\.pid) == [11, 10])
    }

    @Test func familyNodesFoldLongChains() {
        let steps = (1...8).map { FamilyStep(pid: Int32($0), name: "p\($0)", id: "\($0)", kind: $0 == 8 ? .me : .ancestor) }
        let n = Family.nodes(steps, limit: 5)
        #expect(n.count == 5)
        #expect(n[1] == .folded(4))
        if case .step(let last) = n[4] { #expect(last.pid == 8) } else { Issue.record("last must be a step") }
        #expect(Family.nodes(Array(steps.prefix(4)), limit: 5).count == 4)
    }

    // why this much
    @Test func whyRowsProcessInApp() {
        let big = Syn.process(100, "Helper", group: "app", footprint: 2 * Self.GiB, cpu: 4.5)
        let small = Syn.process(101, "Main", group: "app", footprint: 2 * Self.GiB)
        var g = Syn.group("app", "App", footprint: 4 * Self.GiB, cpu: 4.5, processes: [big, small])
        g.energyW = 2
        let snap = Syn.snapshot(groups: [g], memory: Syn.memory(total: 36 * Self.GiB), cores: 18, power: 8)
        var b = big; b.energyW = 2
        let rows = WhyThisMuch.rows(process: b, group: g, snapshot: snap)
        #expect(rows.map(\.kind) == [.thisVsApp, .appVsMemory, .cpuVsCores, .energyVsMac])
        #expect(rows[0].fraction == 0.5)
        #expect(abs(rows[1].fraction! - 4.0 / 36.0) < 1e-9)
        #expect(rows[2].fraction == 4.5 / 18.0)
        #expect(rows[3].fraction == 0.25)
    }

    @Test func whyRowsUnknownIsNilNeverZero() {
        let p = Syn.process(100, "Solo", group: "s", footprint: nil, cpu: nil)
        let g = Syn.group("s", "Solo", processes: [p])
        let snap = Syn.snapshot(groups: [g], cores: 18, power: nil)
        let rows = WhyThisMuch.rows(process: p, group: g, snapshot: snap)
        #expect(rows.map(\.kind) == [.appVsMemory, .cpuVsCores, .energyVsMac])   // alone in its app: no "vs its app"
        #expect(rows.allSatisfy { $0.fraction == nil })
    }

    @Test func whyFractionsAreCappedAtOne() {
        let p = Syn.process(1, "x", group: "g", footprint: 40 * Self.GiB, cpu: 30)
        let g = Syn.group("g", "g", footprint: 40 * Self.GiB, processes: [p])
        let snap = Syn.snapshot(groups: [g], memory: Syn.memory(total: 36 * Self.GiB), cores: 18)
        let rows = WhyThisMuch.rows(process: p, group: g, snapshot: snap)
        #expect(rows[0].fraction == 1 && rows[1].fraction == 1)
    }

    @Test func whyRowsGroup() {
        let a = Syn.process(1, "a", group: "g", footprint: 3 * Self.GiB), b = Syn.process(2, "b", group: "g", footprint: 1 * Self.GiB)
        let g = Syn.group("g", "G", footprint: 4 * Self.GiB, cpu: 9, processes: [a, b])
        let snap = Syn.snapshot(groups: [g], memory: Syn.memory(total: 36 * Self.GiB), cores: 18, power: 8)
        let rows = WhyThisMuch.rows(group: g, snapshot: snap)
        #expect(rows.map(\.kind) == [.topProcessVsApp, .appVsMemory, .cpuVsCores, .energyVsMac])
        #expect(rows[0].fraction == 0.75)
        #expect(rows[2].fraction == 0.5)
        #expect(rows[3].fraction == nil)   // the group has no energy reading
    }

    // verdict
    private func entry(whyCPU: String? = nil, whyRAM: String? = nil) -> KBEntry {
        KBEntry(id: "x", match: KBMatch(), kind: .process, displayName: "x", category: "graphics", oneLiner: "o", whatItDoes: "w",
                whyHigh: (whyCPU != nil || whyRAM != nil) ? KBWhyHigh(cpu: whyCPU, ram: whyRAM) : nil,
                isNormal: nil, ifStopped: nil, whatToDo: nil, related: nil, ownerHint: nil, sources: [], evidenceBasis: [],
                confidence: .high, confidenceNote: nil, verifiedMacOS: nil, verifiedDate: nil)
    }

    @Test func verdictRules() {
        let total = 36 * Self.GiB
        #expect(InspectorVerdict.evaluate(entry: nil, cpuCores: 5, footprint: 1, totalMemory: total) == .notRated)
        #expect(InspectorVerdict.evaluate(entry: entry(), cpuCores: 0.1, footprint: Self.GiB, totalMemory: total) == .normal)
        #expect(InspectorVerdict.evaluate(entry: entry(), cpuCores: 2, footprint: Self.GiB, totalMemory: total) == .check)
        #expect(InspectorVerdict.evaluate(entry: entry(whyCPU: "because"), cpuCores: 2, footprint: Self.GiB, totalMemory: total) == .normal)
        #expect(InspectorVerdict.evaluate(entry: entry(), cpuCores: 0, footprint: 2 * Self.GiB, totalMemory: total) == .check)
        #expect(InspectorVerdict.evaluate(entry: entry(whyRAM: "because"), cpuCores: 0, footprint: 2 * Self.GiB, totalMemory: total) == .normal)
        #expect(InspectorVerdict.evaluate(entry: entry(), cpuCores: nil, footprint: nil, totalMemory: total) == .normal)
    }
}
