import AppKit
import SwiftUI
import Testing
import LucidCore
import LucidDesign
@testable import LucidInsight
@testable import Lucid

@MainActor
struct WowMotionTests {
    @Test func theCurveStartsAtZeroEndsAtOneAndOnlyRises() {
        #expect(WowMotion.ease(0) == 0 && WowMotion.ease(1) == 1)
        var last = 0.0
        for i in 1...50 { let v = WowMotion.ease(Double(i) / 50); #expect(v >= last); last = v }
        #expect(WowMotion.ease(0.5) > 0.5)                       // ease-out: most of the way early
    }
    @Test func tweenGlidesFromWhereItIsAndLandsExactly() {
        var t = WowTween()
        t.start(from: [0, 10], to: [1, 0], animated: true)
        t.step(dt: WowMotion.duration / 2)
        let mid = t.value
        #expect(mid[0] > 0.5 && mid[0] < 1 && mid[1] < 5 && mid[1] > 0)
        t.start(from: mid, to: [0, 0], animated: true)            // a new sample mid-flight: no jump
        #expect(t.value == mid)
        for _ in 0..<30 { t.step(dt: 0.05) }
        #expect(t.value == [0, 0] && !t.active)
        var j = WowTween(); j.start(from: [1], to: [5], animated: false)
        #expect(j.value == [5] && !j.active)                       // not animated (first frame, Still): it jumps
    }
    @Test func cameraFliesInUnderHalfASecondKeepsTheFocusAndComesBack() {
        var c = WowCam()
        let size = CGSize(width: 800, height: 400), ctr = CGPoint(x: 400, y: 190)
        #expect(c.centre(ctr, in: size) == ctr && c.radius(100) == 100)      // identity at rest
        c.go(zoom: 1.3, fx: 0.25, fy: 0.5, animated: true)
        #expect(WowMotion.cameraDuration <= 0.6 && c.moving)
        var t = 0.0
        while c.moving { c.step(dt: 1.0 / 60); t += 1.0 / 60 }
        #expect(t <= 0.6 && c.zoom == 1.3)
        let f = CGPoint(x: 200, y: 200)                                       // the focus point stays where it was
        let z = c.centre(CGPoint(x: f.x, y: f.y), in: size)
        #expect(abs(z.x - f.x) < 1e-9 && abs(z.y - f.y) < 1e-9)
        #expect(c.radius(100) == 130)
        c.reset(animated: true); while c.moving { c.step(dt: 1.0 / 60) }
        #expect(c.zoom == 1 && !c.engaged)
        c.go(zoom: 9, fx: 0.5, fy: 0.5, animated: false); #expect(c.zoom == WowCam.maxZoom)   // Reduce Motion: a jump, and never beyond the limit
    }
    @Test func aCountingTextChangesOnlyWhenTheStringDoes() {
        let live = Live<Double?>(1.04)
        let box = WowLiveString("")
        box.start(live) { $0.map { String(format: "%.1f", $0) } ?? "-" }
        #expect(box.text == "1.0")
        live.set(1.01); #expect(box.text == "1.0")                // the value moved, the shown string did not: nothing to animate
        live.set(1.26); #expect(box.text == "1.3")
        live.set(nil); #expect(box.text == "-")
    }
}

@MainActor
struct WowExplainTests {
    let snap = APFixture.snapshot()
    let topo = CPUTopology.parse(get: { chipM5MaxSysctl[$0] }, fallbackCores: 18)

    @Test func aCpuClusterNamesItsCoresAndSelectsTheBusiestAppRow() {
        let top = WowExplain.topCPU(snap)!
        let c = WowExplain.cpuCluster(index: 0, name: "Super", cores: 6, l2Bytes: 16 << 20, load: 0.62, snapshot: snap)
        #expect(c.title == "Super cores" && c.value == "62 % busy")
        #expect(c.rowID == top.id && c.body.contains(top.name) && c.body.contains("16 MB of L2"))
        #expect(WowExplain.cpuCluster(index: 1, name: "Efficiency", cores: 4, l2Bytes: 0, load: 0, snapshot: nil).value == "idle")
    }
    @Test func aGpuWindowSelectsItsAppAndEverythingElseSelectsNothing() {
        let w = WowExplain.gpuWindow(index: 1, name: "Safari", percent: 14.4, isRest: false, busy: 39, cores: 32, appID: "Safari", why: "Draws web pages")
        #expect(w.rowID == "Safari" && w.hint == "Draws web pages" && w.value == "14 %" && w.body.contains("4.6 of its 32 cores"))
        let r = WowExplain.gpuWindow(index: 4, name: "Everything else", percent: 6, isRest: true, busy: 39, cores: 32, appID: nil, why: nil)
        #expect(r.rowID == nil)
    }
    @Test func theMemoryAppLayerPointsAtTheBiggestAppAndSwapIsMentioned() {
        let top = WowExplain.topMemory(snap)!
        let m = WowExplain.memoryLayer(.app, bytes: 15 << 30, total: 36 << 30, swapMiB: 0, pressure: 1, snapshot: snap)
        #expect(m.rowID == top.id && m.body.contains(top.name) && m.body.contains("42 %"))
        let c = WowExplain.memoryLayer(.compressed, bytes: 2 << 30, total: 36 << 30, swapMiB: 3072, pressure: 2, snapshot: snap)
        #expect(c.hint?.contains("3.0 GB") == true && c.rowID == nil)
        #expect(WowExplain.memoryLayer(.wired, bytes: 4 << 30, total: 36 << 30, swapMiB: 0, pressure: 1, snapshot: snap).rowID == nil)
    }
    @Test func theDockerDiskExplainsWhatIsReallyUsedAndHowToShrinkIt() {
        let d = WowExplain.storageSegment(kind: .docker, bytes: 65_000_000_000, total: 994_000_000_000)
        #expect(d.title == "Docker VM disk" && d.body.contains("65.0 GB") && d.hint?.contains("docker image prune") == true)
        #expect(WowExplain.storageSegment(kind: .free, bytes: 1, total: 0).hint == nil)
        #expect(StorageDiscMap.kinds[d.slot] == .docker)
    }
    @Test func aNetworkFlowAndTheLinkAreExplainedFromTheirOwnNumbers() {
        var i = NetworkHeroInput()
        i.link.kind = .wifi; i.link.band = 2; i.link.channel = 36; i.link.rssi = -74; i.link.noise = -92; i.link.txMbps = 866
        i.down = 3_000_000; i.up = 200_000
        i.apps = [NetworkApp(id: "Safari", name: "Safari", down: 2_500_000, up: 100_000, path: nil)]
        let l = WowExplain.networkObject(slot: WowNetSlot.link, input: i)
        #expect(l.body.contains("channel 36") && l.body.contains("866 Mbps") && l.hint?.contains("5 GHz") == true)
        let m = WowExplain.networkObject(slot: WowNetSlot.mac, input: i)
        #expect(m.rowID == "Safari")
        let a = WowExplain.networkApp(slot: 0, name: "Safari", down: 2_500_000, up: 100_000, appID: "Safari", snapshot: snap)
        #expect(a.rowID == "Safari" && a.body.contains("Safari"))
        i.link.kind = .none
        #expect(WowExplain.networkObject(slot: WowNetSlot.link, input: i).title == "Not connected")
    }
    @Test func energyFansBatteryTowersAndNeedlesSayRealNumbers() {
        let e = WowExplain.energyBeam(slot: 0, watts: 11.2, total: 19, snapshot: snap)
        #expect(e.value == "11.20 W" || e.value == "11.2 W" || e.value?.hasPrefix("11.") == true)
        #expect(e.body.contains("59 %"))
        let f = WowExplain.fan(slot: 0, side: "The left fan", rpm: 2319, max: 7826, effort: 0.3, dieC: 52, snapshot: snap)
        #expect(f.body.contains("2319 rpm") && f.body.contains("7826 rpm"))
        #expect(WowExplain.fan(slot: 0, side: "The fan", rpm: 0, max: 7826, effort: 0, dieC: nil, snapshot: snap).value == "off")
        #expect(WowExplain.fan(slot: 2, side: "", rpm: 0, max: 0, effort: 0, dieC: 61, snapshot: snap).value == "61 °C")
        #expect(WowExplain.battery(slot: 3, snapshot: nil).body == "No battery reading on this Mac.")
        let apps = APCityMap.apps(snap.groups)
        let t = WowExplain.appTower(rank: 2, app: apps[2], snapshot: snap)
        #expect(t.rowID == apps[2].id && t.slot == 2 && t.body.contains(apps[2].name))
        let ps = APRootMap.procs(snap), p = ps.first { $0.name == "launchd" }!
        let n = WowExplain.processNeedle(slot: 0, proc: p, domain: .system, snapshot: snap)
        #expect(n.rowID == p.id && n.body.contains("pid 1") && n.hero == .processes)
        #expect(WowExplain.domain(.user, count: 133).value == "133 processes")
    }
    @Test func aTableRowMapsToItsObjectAndRowsWithoutOneToNothing() {
        #expect(WowMap.slot(forRow: "Safari", in: ["Chrome", "Safari", nil]) == 1)
        #expect(WowMap.slot(forRow: "Notes", in: ["Chrome", "Safari", nil]) == nil)
        // the GPU binding: the row of an app is its window
        let live = Live<GPUState>(ChipHeroShotTests.gpuState(busy: 40))
        let b = WowBindings.gpu(live: live, hover: ChipHeroHover())
        #expect(b.slotForRow("Safari") == 1 && b.slotForRow("Nope") == nil)
        let d = b.describe(WowHit(slot: 1))!
        #expect(d.rowID == "Safari" && d.title == "Safari")
        // memory: any app is the "App memory" layer; the System group is not
        WowCenter.shared.snapshot = snap
        let mb = WowBindings.memory(model: MemoryHeroModel())
        #expect(mb.slotForRow("Safari") == MemCat.app.rawValue && mb.slotForRow("system") == nil)
        let cb = WowBindings.city(model: { let m = APCityModel(); m.apps = APCityMap.apps(snap.groups); return m }())
        #expect(cb.slotForRow(APCityMap.apps(snap.groups)[3].id) == 3)
    }
}

@MainActor
struct WowTourTests {
    let snap = APFixture.snapshot()
    func input(_ fs: [Finding], clusters: [Double] = [0.9, 0.4, 0.2], gpu: [String] = []) -> WowTourInput { WowTourInput(findings: fs, snapshot: snap, clusterLoads: clusters, gpuWindows: gpu) }
    func f(_ id: String, _ sev: Severity = .warning, related: [String] = []) -> Finding { Finding(id: id, severity: sev, title: "T \(id)", detail: "D \(id)", advice: ["A1", "A2", "A3"], relatedIDs: related) }

    @Test func memoryPressureLightsAppMemoryAndCompressedWhenSwapIsHigh() {
        let c = WowTour.culprits(f("memory-pressure"), input([]))!
        #expect(c.hero == .memory && c.slots.contains(MemCat.app.rawValue))
        var s = snap; s.memory.swapUsedMiB = 4096
        let c2 = WowTour.culprits(f("memory-pressure"), WowTourInput(findings: [], snapshot: s))!
        #expect(c2.slots == [MemCat.app.rawValue, MemCat.compressed.rawValue])
    }
    @Test func cpuFindingsLightTheBusiestClustersInOrder() {
        #expect(WowTour.culprits(f("cpu-saturated"), input([], clusters: [0.2, 0.95, 0.7, 0.6]))!.slots == [1, 2])
        #expect(WowTour.culprits(f("cpu-runaway:Code"), input([], clusters: [0.1, 0.3]))!.slots == [1])     // nothing above 50 %: the busiest one
        #expect(WowTour.culprits(f("cpu-saturated"), input([], clusters: [])) == nil)
    }
    @Test func thermalPowerAndGpuFindingsFindTheirHeroes() {
        var s = snap
        s.system.fans = [Fan(index: 0, actual: 5000, min: 1200, max: 7800), Fan(index: 1, actual: 1300, min: 1200, max: 7800)]
        let t = WowTour.culprits(f("thermal"), WowTourInput(findings: [], snapshot: s))!
        #expect(t.hero == .fans && t.slots == [2, 0])                    // the die, and the fan that is working
        s.system.cpuPowerW = 12; s.system.gpuPowerW = 9
        #expect(WowTour.culprits(f("power-high"), WowTourInput(findings: [], snapshot: s))!.slots == [0, 1])
        let g = snap.groups[2]
        var s2 = snap; s2.groups[2].gpuPercent = 70
        let gc = WowTour.culprits(f("gpu-heavy:\(g.id)"), WowTourInput(findings: [], snapshot: s2, gpuWindows: ["Slack", g.name]))!
        #expect(gc.hero == .gpu && gc.slots == [1])
        #expect(WowTour.culprits(f("gpu-heavy:\(g.id)"), WowTourInput(findings: [], snapshot: s2, gpuWindows: [])) == nil)
        #expect(WowTour.culprits(f("disk-heavy:x"), input([])) == nil && WowTour.culprits(f("helper-approval", .info), input([])) == nil)
    }
    @Test func thePlanSwitchesToTheMostSevereFindingsPageAndOffersRealActions() {
        let app = snap.groups[2]
        let fs = [f("memory-pressure", .critical, related: [app.id]), f("cpu-saturated", .warning, related: [app.id])]
        let p = WowTour.plan(input(fs))
        #expect(p.page == .memory && p.hero == .memory && p.steps.count == 1 && p.severity == .critical)   // the cpu finding belongs to another hero
        #expect(p.title == "T memory-pressure" && p.more == 1 && p.advice == ["A1", "A2"])
        #expect(p.actions == [.quit(id: app.id, name: app.name), .show(id: app.id, name: app.name), .details])
        #expect(WowAction.quit(id: "x", name: "Chrome").title == "Quit Chrome")
    }
    @Test func twoFindingsOfTheSameHeroShareOneTourAndSlotsAreLitOnce() {
        let p = WowTour.plan(input([f("cpu-saturated", .critical), f("cpu-runaway:Code")], clusters: [0.9, 0.8, 0.1]))
        #expect(p.hero == .cpu && p.steps.count == 2 && p.slots == [0, 1])
    }
    @Test func aFindingWithoutAPictureStaysOnThePageAndHelperOffersLoginItems() {
        let p = WowTour.plan(input([f("helper-approval", .info)]))
        #expect(p.page == nil && p.hero == nil && p.actions == [.loginItems, .details])
        let none = WowTour.plan(input([]))
        #expect(none.title == "Nothing is slowing your Mac down" && none.actions.isEmpty && none.detail.contains("No rule"))
    }
}
