import Testing
import Foundation
import LucidCore
@testable import LucidInsight

private func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 255), UInt8(v >> 8 & 255), UInt8(v >> 16 & 255), UInt8(v >> 24 & 255)] }
/// The first rows of this Mac's pmgr voltage-states9 (OFF, 338, 486, 636 ... 1620 MHz), as the registry returns them.
private func table(_ mhz: [UInt32]) -> [UInt8] { ([0] + mhz).flatMap { le32($0 * 1_000_000) + le32(600) } }
private let m5: [UInt32] = [338, 486, 636, 796, 888, 988, 1084, 1182, 1278, 1374, 1470, 1578, 1620]

private func snap(util: Double?, groups: [GroupRecord] = [], thermal: Int = 0, detail: GPUDetail? = nil, watts: Double? = nil) -> Snapshot {
    var s = Syn.snapshot(groups: groups, thermal: thermal)
    s.system.gpuUtilization = util; s.system.gpu = detail; s.system.gpuPowerW = watts
    return s
}

@Suite struct GPUDecodeTests {
    @Test func performanceStatistics() {
        // real keys of this Mac's IOAccelerator
        let ps: [String: Any] = ["In use system memory": 1_606_000_000, "Alloc system memory": 5_000_000_000, "recoveryCount": 2,
                                 "Renderer Utilization %": 40, "Tiler Utilization %": 25, "Device Utilization %": 40]
        let d = GPUDecode.detail(from: ps)
        #expect(d.memInUse == 1_606_000_000 && d.memAllocated == 5_000_000_000 && d.recoveryCount == 2)
        #expect(d.rendererPercent == 40 && d.tilerPercent == 25)
        #expect(GPUDecode.detail(from: [:]) == GPUDetail())   // nothing invented
        #expect(GPUDecode.detail(from: ["recoveryCount": -1]).recoveryCount == nil)
    }
    @Test func dvfsTableRows() {
        let t = GPUDecode.dvfsTable(table(m5))
        #expect(t?.count == 13 && t?.first == 338 && t?.last == 1620)
    }
    @Test func dvfsTableRefusals() {
        #expect(GPUDecode.dvfsTable([]) == nil)
        #expect(GPUDecode.dvfsTable(Array(table(m5).dropLast(3))) == nil)                // not whole rows
        #expect(GPUDecode.dvfsTable((m5.flatMap { le32($0 * 1_000_000) + le32(600) })) == nil)   // row 0 is not OFF
        #expect(GPUDecode.dvfsTable(table([486, 338])) == nil)                           // not rising
        #expect(GPUDecode.dvfsTable(table([3, 4])) == nil)                               // not MHz range (a CPU table in other units)
    }
    @Test func clockWeightedWhileOn() {
        let states: [(name: String, residency: Int64)] = [("OFF", 500), ("P1", 250), ("P13", 250)]
        let c = GPUDecode.clock(states: states, table: m5.map(Double.init))
        #expect(c.onFraction == 0.5)
        #expect(abs((c.avgMHz ?? 0) - 979) < 1e-6)
    }
    @Test func clockEdgeCases() {
        let t = m5.map(Double.init)
        // fully off: a fraction but no clock
        let off = GPUDecode.clock(states: [("OFF", 1000), ("P1", 0)], table: t)
        #expect(off.avgMHz == nil && off.onFraction == 0)
        // a state beyond the table was used: never guessed
        let beyond = GPUDecode.clock(states: [("P1", 100), ("P15", 100)], table: t)
        #expect(beyond.avgMHz == nil && beyond.onFraction == 1)
        // nothing measured
        let none = GPUDecode.clock(states: [("OFF", 0), ("P1", 0)], table: t)
        #expect(none.avgMHz == nil && none.onFraction == nil)
        // full load sat in P13 = the top clock
        #expect(GPUDecode.clock(states: [("OFF", 0), ("P13", 48_000_000)], table: t).avgMHz == 1620)
    }
}

@Suite struct GPUStateTests {
    private func users() -> [GroupRecord] {
        [Syn.group("sys", "System", kind: .system, processes: [
            { var p = Syn.process(406, "WindowServer", path: "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer", group: "sys"); p.gpuPercent = 18; return p }(),
            { var p = Syn.process(407, "coreaudiod", group: "sys"); p.gpuPercent = 0.1; return p }()]),
         Syn.group("chrome", "Chrome", gpu: 9),
         Syn.group("safari", "Safari", gpu: 0.2)]
    }
    @Test func levelsAndHysteresis() {
        #expect(GPUTracker.level(busy: 5, current: .idle) == .idle)
        #expect(GPUTracker.level(busy: 8, current: .idle) == .light)
        #expect(GPUTracker.level(busy: 30, current: .light) == .busy)
        #expect(GPUTracker.level(busy: 70, current: .busy) == .heavy)
        // leaving a level needs a 3-point margin
        #expect(GPUTracker.level(busy: 28, current: .busy) == .busy)
        #expect(GPUTracker.level(busy: 26, current: .busy) == .light)
        #expect(GPUTracker.level(busy: 6, current: .light) == .light)
        #expect(GPUTracker.level(busy: 4, current: .light) == .idle)
    }
    @Test func busyNeverBelowTheProcessesSum() {
        var t = GPUTracker(selfPid: 1)
        let st = t.update(snap(util: 0, groups: users()))       // device reads 0, WindowServer 18 + Chrome 9
        #expect(st.busy == 27)                                   // WindowServer 18 + Chrome 9 (rows under 0.5% are not users)
        #expect(st.level != .idle && st.verdict != "GPU mostly idle")
        #expect(st.top?.name == "WindowServer")
        // the device figure wins when it is higher, and the total never passes 100
        var t2 = GPUTracker(selfPid: 1)
        #expect(t2.update(snap(util: 60, groups: users())).busy == 60)
        var t3 = GPUTracker(selfPid: 1)
        #expect(t3.update(snap(util: 90, groups: [Syn.group("a", "A", gpu: 80), Syn.group("b", "B", gpu: 70)])).busy == 100)
    }
    @Test func usersSystemByProcessAppsByGroup() {
        let u = GPUTracker.users(snap(util: 30, groups: users()), selfPid: 1)
        #expect(u.map(\.name) == ["WindowServer", "Chrome"])   // below 0.5% left out
        #expect(u[0].percent == 18)
        #expect(u[0].why?.contains("draws every window") == true)   // the knowledge base's explanation, not ours
    }
    @Test func ownAppSaysSo() {
        var g = Syn.group("me", "Lucid", gpu: 6, processes: [Syn.process(4242, "Lucid", group: "me")])
        g.gpuPercent = 6
        let u = GPUTracker.users(snap(util: 20, groups: [g]), selfPid: 4242)
        #expect(u.first?.isSelf == true && u.first?.why == GPUText.selfWhy)
        #expect(GPUTracker.users(snap(util: 20, groups: [g]), selfPid: 1).first?.isSelf == false)
    }
    @Test func verdictWords() {
        var t = GPUTracker(selfPid: 1)
        var s = t.update(snap(util: 2, groups: [Syn.group("safari", "Safari", gpu: 0.2)]))
        #expect(s.verdict == "GPU mostly idle" && s.shortLine == nil)
        s = GPUState.preview(busy: 20, apps: [GPUApp(id: "c", name: "Chrome", percent: 15)])
        #expect(s.verdict == "GPU lightly used, mostly by Chrome" && s.shortLine == nil)
        s = GPUState.preview(busy: 50, apps: [GPUApp(id: "c", name: "Chrome", percent: 40)])
        #expect(s.verdict == "GPU busy: Chrome is using most of it" && s.shortLine == "GPU 50% busy \u{00B7} Chrome")
        s = GPUState.preview(busy: 70, apps: [GPUApp(id: "c", name: "Chrome", percent: 10), GPUApp(id: "x", name: "Xcode", percent: 5)])
        #expect(s.verdict == "GPU working hard: Chrome is the biggest user")
        #expect(GPUState.preview(busy: 60).verdict == "GPU busy" && GPUState.preview(busy: 60).shortLine == "GPU 60% busy")
        #expect(GPUState.none.verdict == "The GPU can\u{2019}t be read on this Mac" && GPUState.none.shortLine == nil)
        #expect(GPUState.preview(busy: 3, thermal: 2).verdict.hasSuffix("macOS is slowing the chip to cool it"))
    }
    @Test func smoothingOneSpikeDoesNotFlipTheWords() {
        var t = GPUTracker(selfPid: 1)
        for _ in 0..<3 { _ = t.update(snap(util: 3)) }
        #expect(t.update(snap(util: 90)).level == .idle)       // median of 3,3,90 = 3
        #expect(t.update(snap(util: 90)).level == .heavy)      // 3,90,90
    }
    @Test func resetIsAnEventForAWhile() {
        var t = GPUTracker(selfPid: 1)
        func d(_ n: Int) -> GPUDetail { var x = GPUDetail(); x.recoveryCount = n; return x }
        #expect(t.update(snap(util: 3, detail: d(0))).resetNow == false)
        let s = t.update(snap(util: 3, detail: d(1)))
        #expect(s.resetNow && s.verdict.contains("just reset") && s.resets == 1)
        for _ in 0..<15 { _ = t.update(snap(util: 3, detail: d(1))) }
        #expect(t.update(snap(util: 3, detail: d(1))).resetNow == false)
        // a counter that is already above 0 at start is not an event
        var t2 = GPUTracker(selfPid: 1)
        #expect(t2.update(snap(util: 3, detail: d(4))).resetNow == false)
    }
    @Test func unreadableStaysNil() {
        var t = GPUTracker(selfPid: 1)
        let s = t.update(snap(util: nil))
        #expect(s.available == false && s.watts == nil && s.freqMHz == nil && s.memoryText == nil)
    }
    @Test func texts() {
        #expect(GPUText.mhz(1620) == "1,620 MHz" && GPUText.mhz(338) == "338 MHz")
        #expect(GPUText.bytes(1_606_000_000) == "1.6 GB" && GPUText.bytes(640_000_000) == "640 MB")
        #expect(GPUText.percent(0.3) == "<1%" && GPUText.percent(17.6) == "18%")
        #expect(GPUState.preview(busy: 32).memoryText == "1.6 GB of unified memory used by graphics")
        #expect(GPUState.preview(busy: 32).busyText == "32% busy")
    }
}
