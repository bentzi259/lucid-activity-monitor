import Testing
import AppKit
import Foundation
import LucidCore
@testable import LucidInsight
@testable import LucidPanels

private let t0 = Date(timeIntervalSince1970: 2_000_000)
private func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }

/// A process with a stable id "<pid>-1" in its own app group "g<pid>" unless a group is given.
private func proc(_ pid: Int32, _ name: String, cpu: Double? = nil, mem: UInt64? = nil, group: String? = nil, ppid: Int32 = 1) -> ProcessRecord {
    Syn.process(pid, name, ppid: ppid, start: 1, group: group ?? "g\(pid)", footprint: mem, cpu: cpu)
}
private func snap(_ procs: [ProcessRecord], ns: UInt64 = 1, kind: GroupKind = .app) -> Snapshot {
    var byGroup: [String: [ProcessRecord]] = [:]
    for p in procs { byGroup[p.groupID, default: []].append(p) }
    let groups = byGroup.keys.sorted().map { id -> GroupRecord in
        let ps = byGroup[id]!
        let cpu = ps.contains { $0.cpuCores != nil } ? ps.reduce(0) { $0 + ($1.cpuCores ?? 0) } : nil
        let mem = ps.contains { $0.footprint != nil } ? ps.reduce(UInt64(0)) { $0 + ($1.footprint ?? 0) } : nil
        return Syn.group(id, ps[0].name, kind: kind, footprint: mem, cpu: cpu, processes: ps)
    }
    var s = Syn.snapshot(groups: groups)
    s.timestampNs = ns
    return s
}

// MARK: C1 inspector

@MainActor
@Suite struct InspectorFreshRecordTests {
    func model(_ vc: InspectorViewController) -> InspectorHeroModel {
        Mirror(reflecting: vc).children.first { $0.label == "model" }!.value as! InspectorHeroModel
    }
    @Test func whyRowsAndSentenceFollowTheFreshRecordEveryTick() {
        _ = NSApplication.shared
        let vc = InspectorViewController(facts: FactsProvider(), series: nil)
        let GiB: UInt64 = 1 << 30
        func s(cpu: Double, mem: UInt64) -> Snapshot {
            var x = snap([proc(100, "Busy", cpu: cpu, mem: mem, group: "busy")])
            x.system.cpuCoresTotal = 10
            x.memory = Syn.memory(total: 16 * GiB, app: GiB, wired: GiB, compressed: GiB)
            return x
        }
        vc.update(selectedID: "busy", snapshot: s(cpu: 0.1, mem: 1 * GiB))
        vc.update(selectedID: "busy", snapshot: s(cpu: 8.0, mem: 8 * GiB))
        let m = model(vc)
        let cpuRow = m.whyRows.first { $0.id == "c" }!
        let memRow = m.whyRows.first { $0.id == "b" }!
        #expect(cpuRow.fraction == 0.8)
        #expect(memRow.fraction == 0.5)
        #expect(m.whySentence.contains("8.0 GB"))
    }
}

// MARK: C2, C5, T5 sample diff

@Suite struct SampleDifferTests {
    @Test func nilCPUIsNotAFalseSpike() {            // C2
        var d = SampleDiffer(); var c = EventCoalescer()
        _ = d.ingest(snap([proc(1, "a", cpu: 0.1)]), now: at(0), coalescer: &c)
        _ = d.ingest(snap([proc(1, "a", cpu: 0.1), proc(2, "New", cpu: nil)]), now: at(2), coalescer: &c)
        _ = d.ingest(snap([proc(1, "a", cpu: 0.1), proc(2, "New", cpu: 0.9)]), now: at(4), coalescer: &c)
        #expect(!c.rows.contains { $0.kind == .spike })
    }

    @Test func spikeNeedsAtLeastPointThreeCores() {
        var d = SampleDiffer(); var c = EventCoalescer()
        _ = d.ingest(snap([proc(1, "a", cpu: 0.1)]), now: at(0), coalescer: &c)
        _ = d.ingest(snap([proc(1, "a", cpu: 0.39)]), now: at(2), coalescer: &c)       // +0.29: no
        #expect(c.rows.isEmpty)
        _ = d.ingest(snap([proc(1, "a", cpu: 0.70)]), now: at(4), coalescer: &c)       // +0.31: yes
        #expect(c.rows.map(\.kind) == [.spike])
        #expect(c.targets[c.rows[0].id] == "1-1")
        #expect(abs((c.texts[c.rows[0].id]?.spike ?? 0) - 0.31) < 1e-9)
    }

    @Test func firstSampleLogsNothing() {
        var d = SampleDiffer(); var c = EventCoalescer()
        _ = d.ingest(snap([proc(1, "a", cpu: 0.1)]), now: at(0), coalescer: &c)
        #expect(c.rows.isEmpty)
        #expect(d.pendingCount == 0)
    }

    @Test func shortLivedRunFoldsIntoChurnAndALongOneIsAnExit() {
        var d = SampleDiffer(); var c = EventCoalescer()
        _ = d.ingest(snap([proc(1, "keep", cpu: 0.1)]), now: at(0), coalescer: &c)
        _ = d.ingest(snap([proc(1, "keep", cpu: 0.1), proc(2, "sleep")]), now: at(2), coalescer: &c)
        _ = d.ingest(snap([proc(1, "keep", cpu: 0.1)]), now: at(4), coalescer: &c)       // alive 2 s: short-lived
        #expect(c.rows.map(\.kind) == [.churn])
        // keep was already running at launch (never seen starting): its exit is a plain exit
        _ = d.ingest(snap([]), now: at(6), coalescer: &c)
        #expect(c.rows.map(\.kind) == [.exit, .churn])
        #expect(c.rows[0].name == "keep")
    }

    @Test func aProcessSeenLongerThanTheLimitExitsAsAnExit() {
        var d = SampleDiffer(); var c = EventCoalescer()
        _ = d.ingest(snap([proc(1, "keep")]), now: at(0), coalescer: &c)
        _ = d.ingest(snap([proc(1, "keep"), proc(2, "App")]), now: at(2), coalescer: &c)
        _ = d.ingest(snap([proc(1, "keep")]), now: at(20), coalescer: &c)               // alive 18 s
        #expect(c.rows.map(\.kind) == [.exit, .start])
    }

    @Test func exitTargetIsTheGroupWhileItStillExistsElseNil() {
        var d = SampleDiffer(); var c = EventCoalescer()
        let a = proc(10, "Helper", group: "app"), b = proc(11, "Main", group: "app")
        _ = d.ingest(snap([a, b]), now: at(0), coalescer: &c)
        var ids = d.ingest(snap([b]), now: at(30), coalescer: &c)
        #expect(ids == ["10-1"])
        #expect(c.targets[c.rows[0].id] == "app")
        ids = d.ingest(snap([proc(99, "x")]), now: at(60), coalescer: &c)                // the whole group is gone
        let main = c.rows.first { $0.name == "Main" }!
        #expect(c.targets[main.id] == nil)
        #expect(ids.sorted() == ["11-1"])
    }

    @Test func pulsesAreNotQueuedWithoutEnd() {       // C5
        var d = SampleDiffer(); var c = EventCoalescer()
        _ = d.ingest(snap([proc(1, "base")]), now: at(0), coalescer: &c)
        for i in 1...200 {                              // 200 samples, nobody calls takePulses (Overview hidden)
            _ = d.ingest(snap([proc(1, "base"), proc(Int32(1000 + i), "n\(i)")]), now: at(Double(i) * 2), coalescer: &c)
        }
        #expect(d.pendingCount <= SampleDiffer.pulseLimit)
        let p = d.takePulses(now: at(401))
        #expect(p.count <= SampleDiffer.pulseLimit)
        #expect(p.count >= 1)
        #expect(d.takePulses(now: at(402)).isEmpty)
    }

    @Test func oldPulsesAreNeverPlayed() {            // C5
        var d = SampleDiffer(); var c = EventCoalescer()
        _ = d.ingest(snap([proc(1, "base")]), now: at(0), coalescer: &c)
        _ = d.ingest(snap([proc(1, "base"), proc(2, "n")]), now: at(2), coalescer: &c)
        #expect(d.takePulses(now: at(60)).isEmpty)      // the page opens a minute later: nothing replays
    }
}

// MARK: C3, C4, T2 coalescer

@Suite struct EventCoalescerFixTests {
    @Test func countCoversOnlyTheLastSixtySeconds() {   // C3
        var c = EventCoalescer()
        for i in 0..<120 { c.start(name: "job", count: 1, target: "j", now: at(Double(i) * 30)) }   // every 30 s for an hour
        c.expire(now: at(119 * 30))
        let n = c.texts[c.rows[0].id]!.count
        #expect(n == 3)                                  // starts at 3510, 3540, 3570 are inside 60 s of 3570
    }

    @Test func laterStartsOfAChurnNameStayVisible() {   // C4
        var c = EventCoalescer()
        c.start(name: "Helper", count: 3, target: "h1", now: at(0))
        c.exit(name: "Helper", count: 1, target: nil, lifetime: 2, now: at(2))
        c.start(name: "Helper", count: 4, target: "h4", now: at(4))
        c.expire(now: at(11))                             // the 4 kept running past shortLived: now shown
        let kinds = c.rows.map(\.kind)
        #expect(kinds.contains(.start) && kinds.contains(.churn))
        let start = c.rows.first { $0.kind == .start }!
        #expect(c.texts[start.id]?.count == 6)           // 2 left from the first three, plus 4
        let churn = c.rows.first { $0.kind == .churn }!
        #expect(c.texts[churn.id]?.count == 1)
    }

    @Test func aNameThatComesAndGoesDoesNotBlinkAStartRow() {   // verifier D2
        var c = EventCoalescer()
        c.start(name: "mdworker", count: 1, target: nil, now: at(0))
        c.exit(name: "mdworker", count: 1, target: nil, lifetime: 2, now: at(2))
        var startRows = Set<Int>()
        for k in 1...10 {
            let t = Double(k) * 4
            c.start(name: "mdworker", count: 1, target: nil, now: at(t)); c.expire(now: at(t))
            for r in c.rows where r.kind == .start { startRows.insert(r.id) }
            c.exit(name: "mdworker", count: 1, target: nil, lifetime: 2, now: at(t + 2)); c.expire(now: at(t + 2))
            for r in c.rows where r.kind == .start { startRows.insert(r.id) }
        }
        #expect(startRows.isEmpty)
        let churn = c.rows.first { $0.kind == .churn }!
        #expect(c.texts[churn.id]?.count == 11)
    }

    @Test func rowCapTrimsTextsAndTargetsToo() {        // T2
        var c = EventCoalescer()
        let n = EventCoalescer.maxRows + 1
        for i in 0..<n { c.start(name: "p\(i)", count: 1, target: "t\(i)", now: at(Double(i) * 0.01)) }
        let oldest = n - EventCoalescer.maxRows - 1
        #expect(c.rows.count == EventCoalescer.maxRows)
        #expect(c.texts.count == EventCoalescer.maxRows)
        #expect(c.targets.count == EventCoalescer.maxRows)
        #expect(!c.rows.contains { $0.name == "p\(oldest)" })
        #expect(c.rows.first?.name == "p\(n - 1)")
        // many more: still bounded (and by the real cap, not a huge one)
        for i in n..<(n + 500) { c.start(name: "p\(i)", count: 1, target: "t\(i)", now: at(Double(i) * 0.01)) }
        #expect(c.texts.count == EventCoalescer.maxRows && c.targets.count == EventCoalescer.maxRows)
        #expect(EventCoalescer.maxRows < 200 && c.rows.count < 200)
    }
}

// MARK: T3 rank hysteresis

@Suite struct RankHysteresisFixTests {
    private func items(_ v: [(String, Double)]) -> [(id: String, value: Double)] {
        v.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }.map { (id: $0.0, value: $0.1) }
    }
    @Test func streakResetsAfterASwap() {
        var h = RankHysteresis()
        _ = h.update(items([("a", 1.0), ("b", 0.95), ("c", 0.9)]), floor: 0.02)
        _ = h.update(items([("a", 1.0), ("b", 1.05), ("c", 0.9)]), floor: 0.02)
        #expect(h.update(items([("a", 1.0), ("b", 1.06), ("c", 0.9)]), floor: 0.02) == ["b", "a", "c"])   // confirmed swap
        // now c edges past a by a small lead: this is its first sample ahead, so it must not move yet
        #expect(h.update(items([("a", 0.95), ("b", 1.06), ("c", 0.97)]), floor: 0.02) == ["b", "a", "c"])
        // and b, which just won a swap, is not carrying its old streak: a small dip-and-lead over a stays put
        #expect(h.update(items([("a", 1.1), ("b", 1.06), ("c", 0.5)]), floor: 0.02) == ["b", "a", "c"])
    }
    @Test func anItemThatJustSwappedDoesNotKeepItsStreakForTheNextPlace() {
        var h = RankHysteresis()
        _ = h.update(items([("c", 1.10), ("a", 1.0), ("b", 0.95)]), floor: 0.02)
        let v: [(String, Double)] = [("c", 1.03), ("a", 1.0), ("b", 1.05)]            // b is ahead of a and of c, by small leads
        #expect(h.update(items(v), floor: 0.02) == ["c", "a", "b"])                    // first sample ahead of a
        // second sample: b swaps past a (confirmed). Its streak must restart, so it does not also jump past c in the same pass
        #expect(h.update(items(v), floor: 0.02) == ["c", "b", "a"])
    }
    @Test func aTenPercentLeadDoesNotMoveOnTheFirstSample() {
        var h = RankHysteresis()
        _ = h.update(items([("a", 1.0), ("b", 0.9)]), floor: 0.02)
        // b leads by 10% (0.1 above the floor) but the relative margin is 15%: first sample stays
        #expect(h.update(items([("a", 1.0), ("b", 1.10)]), floor: 0.02) == ["a", "b"])
        // a 20% lead moves at once
        var h2 = RankHysteresis()
        _ = h2.update(items([("a", 1.0), ("b", 0.9)]), floor: 0.02)
        #expect(h2.update(items([("a", 1.0), ("b", 1.20)]), floor: 0.02) == ["b", "a"])
    }
}

// MARK: T4 verdict

@Suite struct VerdictBoundaryTests {
    private func entry() -> KBEntry {
        KBEntry(id: "x", match: KBMatch(), kind: .process, displayName: "x", category: "graphics", oneLiner: "o", whatItDoes: "w",
                whyHigh: nil, isNormal: nil, ifStopped: nil, whatToDo: nil, related: nil, ownerHint: nil, sources: [], evidenceBasis: [],
                confidence: .high, confidenceNote: nil, verifiedMacOS: nil, verifiedDate: nil)
    }
    @Test func unknownTotalMemoryNeverMakesItHeavy() {
        #expect(InspectorVerdict.evaluate(entry: entry(), cpuCores: 0.1, footprint: 8 << 30, totalMemory: 0) == .normal)
    }
    @Test func exactlyOneCoreIsHeavy() {
        #expect(InspectorVerdict.evaluate(entry: entry(), cpuCores: 1.0, footprint: 1 << 20, totalMemory: 16 << 30) == .check)
        #expect(InspectorVerdict.evaluate(entry: entry(), cpuCores: 0.999, footprint: 1 << 20, totalMemory: 16 << 30) == .normal)
    }
    @Test func exactlyFivePercentOfMemoryIsHeavy() {
        let total: UInt64 = 20 << 30
        #expect(InspectorVerdict.evaluate(entry: entry(), cpuCores: 0, footprint: total / 20, totalMemory: total) == .check)
        #expect(InspectorVerdict.evaluate(entry: entry(), cpuCores: 0, footprint: total / 20 - 1, totalMemory: total) == .normal)
    }
}

// MARK: T5, U1 ranker

@Suite struct OverviewRankerTests {
    private func groups(_ v: [(String, Double)], kind: GroupKind = .app) -> [GroupRecord] {
        v.map { Syn.group($0.0, $0.0, kind: kind, cpu: $0.1) }
    }
    @Test func membershipFollowsValuesAndRespectsLimitAndMinimum() {
        var r = OverviewRanker(); _ = r.begin(timestampNs: 1)
        let out = r.rank("cpu", groups([("a", 1), ("b", 0.5), ("c", 0.3), ("d", 0.2), ("z", 0.0001)]), value: { $0.cpuCores }, minV: 0.0005, floor: 0.02, limit: 3)
        #expect(out.map(\.id) == ["a", "b", "c"])
        #expect(out[0].fraction == 1)
        #expect(abs(out[1].fraction - 0.5) < 1e-9)
    }
    @Test func appsOnlyLeavesOutSystemGroups() {
        var r = OverviewRanker(); _ = r.begin(timestampNs: 1)
        let g = groups([("a", 1)]) + groups([("sys", 5)], kind: .system)
        #expect(r.rank("t", g, value: { $0.cpuCores }, minV: 0, floor: 0.02, limit: 3, appsOnly: true).map(\.id) == ["a"])
        #expect(r.rank("u", g, value: { $0.cpuCores }, minV: 0, floor: 0.02, limit: 3).map(\.id) == ["sys", "a"])
    }
    @Test func appsOnlyLeavesOutOtherGroupsToo() {      // verifier T5 mutant (!= .system)
        var r = OverviewRanker(); _ = r.begin(timestampNs: 1)
        let g = groups([("a", 1)]) + groups([("o", 5)], kind: .other)
        #expect(r.rank("t", g, value: { $0.cpuCores }, minV: 0, floor: 0.02, limit: 3, appsOnly: true).map(\.id) == ["a"])
    }
    @Test func flashChangesOnlyWhenARowMovesUp() {
        var r = OverviewRanker()
        _ = r.begin(timestampNs: 1)
        let first = r.rank("k", groups([("a", 1.0), ("b", 0.5)]), value: { $0.cpuCores }, minV: 0, floor: 0.02, limit: 3)
        #expect(first.map(\.flash) == [0, 0])
        _ = r.begin(timestampNs: 2)
        let same = r.rank("k", groups([("a", 1.0), ("b", 0.5)]), value: { $0.cpuCores }, minV: 0, floor: 0.02, limit: 3)
        #expect(same.map(\.flash) == [0, 0])
        _ = r.begin(timestampNs: 3)
        let up = r.rank("k", groups([("a", 1.0), ("b", 2.0)]), value: { $0.cpuCores }, minV: 0, floor: 0.02, limit: 3)   // b clearly leads
        #expect(up.map(\.id) == ["b", "a"])
        #expect(up[0].flash == r.tick)                  // b moved up
        #expect(up[1].flash == 0)                       // a moved down: no flash
    }
    @Test func theSameSnapshotPublishedTwiceCountsOnce() {      // U1
        var r = OverviewRanker()
        func publish(_ ns: UInt64, _ v: [(String, Double)]) -> [String] {
            guard r.begin(timestampNs: ns) else { return [] }
            return r.rank("k", groups(v), value: { $0.cpuCores }, minV: 0, floor: 0.02, limit: 3).map(\.id)
        }
        #expect(publish(1, [("a", 1.0), ("b", 0.95)]) == ["a", "b"])
        #expect(publish(2, [("a", 1.0), ("b", 1.05)]) == ["a", "b"])
        #expect(publish(2, [("a", 1.0), ("b", 1.05)]) == [])        // diagnosis task re-pushes the same sample
        #expect(publish(3, [("a", 1.0), ("b", 1.06)]) == ["b", "a"]) // second real sample ahead: moves now
        // without the gate the repeat would have counted as the second sample and moved b one sample early
        var h = RankHysteresis()
        _ = h.update([(id: "a", value: 1.0), (id: "b", value: 0.95)], floor: 0.02)
        _ = h.update([(id: "a", value: 1.0), (id: "b", value: 1.05)], floor: 0.02)
        #expect(h.update([(id: "b", value: 1.05), (id: "a", value: 1.0)], floor: 0.02) == ["b", "a"])
    }
}

// MARK: O2, O3, U3 cloud

@MainActor
@Suite struct CloudMembershipTests {
    /// 40 processes: p0 biggest. Memory = (100 - i) MB, no CPU.
    /// CPU is distinct and follows the memory order, so the CPU half of the cut is stable too.
    private func procs(_ ids: [Int], mem: (Int) -> UInt64) -> [ProcessRecord] {
        ids.map { proc(Int32($0 + 10), "p\($0)", cpu: Double(100 - $0) * 0.001, mem: mem($0)) }
    }
    private func ids(_ n: [CloudNode]) -> Set<String> { Set(n.map(\.id)) }

    @Test func theSelectedAppIsAlwaysANode() {         // O3
        let ps = procs(Array(0..<40), mem: { UInt64(100 - $0) << 20 })
        let s = snap(ps + [proc(999, "tiny", mem: 1)])
        let without = CloudNodes.make(from: s, selected: nil, cap: 10) { _ in nil }
        #expect(!ids(without).contains("999-1"))
        let with = CloudNodes.make(from: s, selected: "999-1", cap: 10) { _ in nil }
        #expect(ids(with).contains("999-1"))
    }

    @Test func aSelectedAppGroupShowsItsLargestProcess() {   // verifier O3 (group ids)
        let ps = procs(Array(0..<40), mem: { UInt64(100 - $0) << 20 })
        let s = snap(ps + [proc(999, "tiny", mem: 1, group: "tinyapp"), proc(998, "tiny2", mem: 2, group: "tinyapp")])
        var m = CloudMembership()
        let n = m.make(from: s, selected: "tinyapp", cap: 10) { _ in nil }
        #expect(ids(n).contains("998-1"))
        #expect(m.resolvedSelected == "998-1")
    }

    @Test func keptNodesNeverPushTheCloudOverItsCap() {   // verifier D1
        var m = CloudMembership()
        let cap = 10
        func sample(_ shift: Int, ns: UInt64) -> Snapshot {
            // p10..p14 always top CPU; memory top five moves from p0..p4 to p5..p9 (p0..p4 stay in the wide band)
            let ps = (0..<30).map { k -> ProcessRecord in
                let memRank = shift == 0 ? k : (k < 5 ? k + 5 : (k < 10 ? k - 5 : k))
                return proc(Int32(k + 10), "p\(k)", cpu: (10...14).contains(k) ? 1.0 : 0.0, mem: UInt64(100 - memRank) << 20)
            }
            return snap(ps, ns: ns)
        }
        _ = m.make(from: sample(0, ns: 1), selected: nil, cap: cap) { _ in nil }
        let n = m.make(from: sample(1, ns: 2), selected: nil, cap: cap) { _ in nil }
        #expect(n.count <= cap)
    }

    @Test func aNodeNearTheCutDoesNotFlicker() {       // O2
        var m = CloudMembership()
        let cap = 10   // top 5 by memory (half)
        var flips = 0, prev: Set<String>?
        for i in 0..<20 {
            // p4 and p5 swap places around the cut every sample
            let ps = procs(Array(0..<30), mem: { k in
                let base = UInt64(100 - k) << 20
                return (k == 4 && i % 2 == 0) ? base - (2 << 20) : ((k == 5 && i % 2 == 0) ? base + (2 << 20) : base)
            })
            let now = ids(m.make(from: snap(ps, ns: UInt64(i + 1)), selected: nil, cap: cap) { _ in nil })
            if i >= 2, let p = prev, p != now { flips += 1 }
            prev = now
        }
        #expect(flips == 0)
    }

    @Test func aNodeThatIsClearlyOutLeavesAfterThreeSamples() {   // O2
        var m = CloudMembership()
        let cap = 10
        func run(_ big: Bool) -> Set<String> {
            var ps = procs(Array(0..<30), mem: { k in UInt64(100 - k) << 20 })
            if !big { ps[0] = proc(10, "p0", cpu: 0.00001, mem: 1) }          // smallest in memory and in CPU
            return ids(m.make(from: snap(ps), selected: nil, cap: cap) { _ in nil })
        }
        #expect(run(true).contains("10-1"))
        #expect(run(false).contains("10-1"))              // out 1
        #expect(run(false).contains("10-1"))              // out 2
        #expect(!run(false).contains("10-1"))             // out 3: gone
    }

    @Test func aProcessThatExitedIsDroppedAtOnce() {
        var m = CloudMembership()
        let ps = procs(Array(0..<30), mem: { UInt64(100 - $0) << 20 })
        _ = m.make(from: snap(ps), selected: nil, cap: 10) { _ in nil }
        let out = m.make(from: snap(Array(ps.dropFirst())), selected: nil, cap: 10) { _ in nil }
        #expect(!ids(out).contains("10-1"))
    }

    @Test func theCloudIsOneAccessibilityElementWithASummary() {   // U3
        let v = ProcessCloudView(frame: .zero)
        v.accessibilitySummary = "Process cloud, 122 processes, largest: Code"
        #expect(v.isAccessibilityElement())
        #expect(v.accessibilityLabel() == "Process cloud, 122 processes, largest: Code")
    }
}
