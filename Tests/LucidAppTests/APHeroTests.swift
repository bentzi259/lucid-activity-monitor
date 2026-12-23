import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers
import Testing
import LucidCore
import LucidDesign
@testable import Lucid

enum APFixture {
    static let mb: UInt64 = 1 << 20
    static func proc(_ pid: Int32, ppid: Int32 = 1, uid: UInt32 = 501, name: String, path: String, mem: UInt64, cpu: Double, group: String, start: Int = 1) -> ProcessRecord {
        ProcessRecord(id: "\(pid)-\(start)", pid: pid, ppid: ppid, uid: uid, name: name, path: path, startSec: start, groupID: group, source: .own, footprint: mem, cpuCores: cpu)
    }
    /// 63 apps with helpers, plus ~395 system daemons and ~133 user agents: the shape of a real Mac. `shift` makes some processes exit and new ones start.
    static func snapshot(shift: Int = 0, apps: Int = 63) -> Snapshot {
        var groups: [GroupRecord] = []
        let names = ["Code", "Docker", "Google Chrome", "Claude", "Slack", "Lucid", "Xcode", "Safari", "Mail", "Notes", "Music", "Figma", "Spotify", "Terminal", "Finder", "Preview"]
        var pid: Int32 = 1000
        for a in 0..<apps {
            let name = a < names.count ? names[a] : "App \(a)"
            let n = a < 6 ? [41, 13, 39, 17, 11, 4][a] : 1 + a % 5
            var ps: [ProcessRecord] = []
            for k in 0..<n {
                pid += 1
                ps.append(proc(pid, name: k == 0 ? name : "\(name) Helper \(k)", path: "/Applications/\(name).app/Contents/MacOS/\(k == 0 ? name : "Helper")", mem: UInt64(max(8, 6800 - a * 330 - k * 9)) * mb / (k == 0 ? 1 : 6), cpu: a == 1 ? 0.28 : (a == 2 ? 0.55 : (k == 0 ? max(0.0, 0.5 - Double(a) * 0.01) : 0.01)), group: name, start: a == 2 && k < shift ? 5000 + k : 1))
            }
            groups.append(GroupRecord(id: name, name: name, kind: .app, bundlePath: "/Applications/\(name).app", processes: ps, footprint: ps.reduce(0) { $0 + ($1.footprint ?? 0) }, cpuCores: ps.reduce(0) { $0 + ($1.cpuCores ?? 0) }))
        }
        var sys: [ProcessRecord] = [proc(0, ppid: 0, uid: 0, name: "kernel_task", path: "", mem: 1800 * mb, cpu: 0.4, group: "System"), proc(1, ppid: 0, uid: 0, name: "launchd", path: "/sbin/launchd", mem: 30 * mb, cpu: 0.01, group: "System")]
        for k in 0..<395 { pid += 1; sys.append(proc(pid, uid: k % 7 == 0 ? 88 : 0, name: "daemon\(k)", path: "/usr/libexec/daemon\(k)", mem: UInt64(4 + k % 60) * mb, cpu: k % 11 == 0 ? 0.05 * Double(k % 9) : 0, group: "System", start: k < shift ? 9000 + k : 1)) }
        for k in 0..<133 { pid += 1; sys.append(proc(pid, uid: 501, name: "agent\(k)", path: "/usr/libexec/agent\(k)", mem: UInt64(3 + k % 40) * mb, cpu: k % 13 == 0 ? 0.04 : 0, group: "System")) }
        groups.append(GroupRecord(id: "system", name: "System", kind: .system, processes: sys, footprint: sys.reduce(0) { $0 + ($1.footprint ?? 0) }, cpuCores: 3))
        let mem = SystemMemory(total: 36 << 30, app: 15 << 30, wired: 4 << 30, compressed: 2 << 30, cached: 9 << 30, free: 6 << 30, swapUsedMiB: 0, swapTotalMiB: 0, pressureLevel: 1)
        return Snapshot(timestampNs: UInt64(shift + 1) * 2_000_000_000, groups: groups, memory: mem, processCount: groups.reduce(0) { $0 + $1.processes.count })
    }
}

@MainActor
struct APHeroMapTests {
    @Test func appsAreRankedByMemoryAndSystemIsNotAnApp() {
        let a = APCityMap.apps(APFixture.snapshot().groups)
        #expect(a.count == 63 && a.first?.name == "Code" && !a.contains { $0.name == "System" })
        #expect(zip(a, a.dropFirst()).allSatisfy { $0.mem >= $1.mem })
        #expect(a[0].procs == 41 && a[0].helperMem.count == APCityMap.maxSats)
    }
    @Test func footprintFollowsMemoryAndHeightFollowsCPU() {
        #expect(APCityMap.half(100, max: 100) > APCityMap.half(25, max: 100) && APCityMap.half(25, max: 100) > APCityMap.half(1, max: 100))
        #expect(APCityMap.height(0) < APCityMap.height(0.5) && APCityMap.height(0.5) < APCityMap.height(2) && APCityMap.height(50) <= 0.52)
    }
    @Test func towersDoNotOverlapAndStayOnThePlatter() {
        let a = APCityMap.apps(APFixture.snapshot().groups), p = APCityMap.towerPlaces(a)
        #expect(p.count == APCityMap.maxTowers)
        for i in 0..<p.count { #expect((p[i].x * p[i].x + p[i].z * p[i].z).squareRoot() + p[i].half <= 1.02)
            for j in (i + 1)..<p.count { #expect(abs(p[i].x - p[j].x) >= p[i].half + p[j].half - 0.02 || abs(p[i].z - p[j].z) >= p[i].half + p[j].half - 0.02, "\(i) \(j)") } }
        #expect(APCityMap.blocks(a).count == APCityMap.maxBlocks)
        let boxes = APCityMap.maxTowers + APCityMap.maxCores + APCityMap.maxBlocks
        #expect(boxes <= MNHeroCam.maxBoxes)
    }
    @Test func satellitesAreStableAndOnePerHelper() {
        let a = APCityMap.apps(APFixture.snapshot().groups)[2], p = APCityMap.Place(x: 0.3, z: 0.1, half: 0.1, h: 0.3)
        let s = APCityMap.satellites(a, at: p)
        #expect(s.count == min(APCityMap.maxSats, a.procs - 1) && s == APCityMap.satellites(a, at: p))
        #expect(s.allSatisfy { hypot($0.x - p.x, $0.z - p.z) > p.half })
    }
    @Test func processesAreClassifiedFromPathUidAndTheParentTree() {
        func p(_ pid: Int32, _ ppid: Int32, _ uid: UInt32, _ path: String) -> APProc { APProc(id: "\(pid)", pid: pid, ppid: ppid, uid: uid, name: "n", path: path, mem: 1, cpu: 0) }
        let ps = [p(0, 0, 0, ""), p(1, 0, 0, "/sbin/launchd"), p(10, 1, 0, "/usr/libexec/d"), p(11, 1, 88, "/usr/sbin/ws"), p(20, 1, 501, "/usr/libexec/agent"),
                  p(30, 1, 501, "/Applications/Code.app/Contents/MacOS/Code"), p(31, 30, 501, "/usr/local/bin/node"), p(32, 31, 501, "/bin/zsh"), p(40, 20, 501, "/bin/sleep")]
        let d = APRootMap.classify(ps)
        #expect(d["0"] == nil && d["1"] == nil)
        #expect(d["10"] == .system && d["11"] == .system && d["20"] == .user && d["30"] == .app)
        #expect(d["31"] == .app && d["32"] == .app)        // descendants of an app through the ppid tree
        #expect(d["40"] == .user)                           // a child of a user agent is not an app
        #expect(APRootMap.counts(d) == [2, 2, 3])
        var loop = ps; loop.append(p(50, 51, 501, "/x")); loop.append(p(51, 50, 501, "/y"))
        #expect(APRootMap.classify(loop)["50"] == .user)    // a ppid cycle terminates
    }
    @Test func bornAndExitedComeFromThePidSets() {
        #expect(APRootMap.delta(prev: nil, now: ["a", "b"]).born.isEmpty)        // first sample: nothing is "new"
        let d = APRootMap.delta(prev: ["a", "b", "c"], now: ["b", "c", "d", "e"])
        #expect(d.born == ["d", "e"] && d.exited == ["a"])
        #expect(APRootMap.delta(prev: ["1-5"], now: ["1-9"]).born == ["1-9"])    // a reused pid is a new process
    }
    @Test func needlesAreCappedAndKeepTheBusiest() {
        var ps = (0..<2000).map { APProc(id: "\($0)", pid: Int32($0 + 2), ppid: 1, uid: 0, name: "", path: "", mem: UInt64($0), cpu: 0) }
        ps[1500].cpu = 3
        let d = APRootMap.drawn(ps)
        #expect(d.count == APRootMap.maxNeedles && d.contains { $0.id == "1500" } && !d.contains { $0.pid <= 1 })
        #expect(APRootMap.needleHeight(0) < APRootMap.needleHeight(0.5) && APRootMap.glow(1 << 20) < APRootMap.glow(1 << 30))
        let s = APRootMap.sectors([395, 133, 333]); #expect(s[1].0 > s[0].0 && s[2].0 > s[1].0 && s.allSatisfy { $0.1 > 0 })
        let f = APRootMap.foot("x-1", sector: s[0]); #expect(f == APRootMap.foot("x-1", sector: s[0]))
    }
}

@MainActor
struct APHeroLiveTests {
    /// The hero gets data from the page's own apply path (not only from the Overview), and again on every later sample.
    @Test func theTablesFeedTheirHeroOnApply() {
        let saved = ProcessTableController.heroFactory
        ProcessTableController.heroFactory = { APHeroes.pane($0) }
        defer { ProcessTableController.heroFactory = saved }
        let apps = ProcessTableController(kind: .apps, expandAll: false), procs = ProcessTableController(kind: .processes, expandAll: false)
        _ = apps.root; _ = procs.root
        let city = apps.hero as? APCityPane, root = procs.hero as? APRootPane
        #expect(city != nil && root != nil)
        #expect(city?.model.apps == nil)
        let s1 = APFixture.snapshot()
        apps.apply(s1); procs.apply(s1)
        #expect(city?.model.apps?.count == 63 && city?.model.processes == s1.processCount)
        #expect(root?.model.input?.procs.count == s1.processCount && root?.model.input?.born.isEmpty == true)
        let s2 = APFixture.snapshot(shift: 6)
        procs.apply(s2)
        #expect(root?.model.input?.born.count == 6 || (root?.model.input?.born.count ?? 0) > 0)
        #expect((root?.model.input?.exited.count ?? 0) > 0)
    }
    @Test func aClickInTheHeroSelectsTheRowInTheTable() {
        let saved = ProcessTableController.heroFactory
        ProcessTableController.heroFactory = { APHeroes.pane($0) }
        defer { ProcessTableController.heroFactory = saved }
        let t = ProcessTableController(kind: .apps, expandAll: false)
        _ = t.root
        t.apply(APFixture.snapshot())
        var got: String?; t.onSelect = { got = $0 }
        (t.hero as? APPane)?.pick?("Docker")
        #expect(t.selectedID == "Docker" && got == "Docker")
    }
    @Test func bothPagesBuildAndTheOthersDoNot() {
        for k in [ViewKind.apps, .processes] {
            let h = APHeroes.pane(k); #expect(h != nil); h?.view.frame = NSRect(x: 0, y: 0, width: 900, height: 500); h?.view.layoutSubtreeIfNeeded()
        }
        #expect(APHeroes.pane(.memory) == nil && APHeroes.pane(.energy) == nil)
    }
}

@MainActor
struct APHeroShotTests {
    static let out = ProcessInfo.processInfo.environment["LUCID_HERO_OUT"]

    @Test func shadersCompileAndDraw() {
        APHeroMetalView.shotMode = true; defer { APHeroMetalView.shotMode = false }
        for dark in [true, false] {
            let c = APCityView(); c.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); c.frame = CGRect(x: 0, y: 0, width: 640, height: 300)
            c.set(APCityMap.apps(APFixture.snapshot().groups), animated: false); #expect(c.shot() != nil && c.recordCount > 0)
            let r = APRootView(); r.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); r.frame = CGRect(x: 0, y: 0, width: 640, height: 300)
            r.set(APRootInput(procs: APRootMap.procs(APFixture.snapshot()), apps: 63), animated: false); #expect(r.shot() != nil && r.recordCount > 100)
        }
    }

    static func write(_ img: CGImage, _ name: String) { MNHeroShotTests.write(img, name) }
    static func city(dark: Bool, width: CGFloat, steps: Double, hover: Int? = nil) -> CGImage? {
        let wide = width - 32 >= 700, sh: CGFloat = wide ? 430 : 340 - 60
        let apps = APCityMap.apps(APFixture.snapshot().groups)
        APCityScene.shotProvider = { sz in
            let v = APCityView(); v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); v.frame = CGRect(origin: .zero, size: sz)
            v.set(apps, animated: false); if let h = hover { v.setHovered(h) }; v.shotAdvance(seconds: steps); return v.shotWithLabels()
        }
        defer { APCityScene.shotProvider = nil }
        let m = APCityModel(); m.apps = apps; m.processes = 863; m.hover = hover
        return MNHeroShotTests.card(APCityCard(model: m, wide: wide, sceneH: sh), dark: dark, size: CGSize(width: width, height: wide ? 510 : 520))
    }
    static func root(dark: Bool, width: CGFloat, steps: Double, hover: Int? = nil, churn: Bool = true) -> CGImage? {
        let wide = width - 32 >= 700, sh: CGFloat = wide ? 430 : 340 - 60
        let s1 = APFixture.snapshot(), s2 = APFixture.snapshot(shift: 6)
        let d = APRootMap.delta(prev: Set(APRootMap.procs(s1).map(\.id)), now: Set(APRootMap.procs(s2).map(\.id)))
        let input = APRootInput(procs: APRootMap.procs(s2), born: churn ? d.born : [], exited: churn ? d.exited : [], apps: 63)
        APRootScene.shotProvider = { sz in
            let v = APRootView(); v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); v.frame = CGRect(origin: .zero, size: sz)
            v.set(APRootInput(procs: APRootMap.procs(s1), apps: 63), animated: false)
            v.set(input, animated: true)
            if let h = hover { v.setHovered(h) }; v.shotAdvance(seconds: steps); return v.shotWithLabels()
        }
        defer { APRootScene.shotProvider = nil }
        let m = APRootModel(); m.input = input; m.hover = hover
        return MNHeroShotTests.card(APRootCard(model: m, wide: wide, sceneH: sh), dark: dark, size: CGSize(width: width, height: wide ? 510 : 520))
    }

    @Test func shots() {
        guard Self.out != nil else { return }
        APHeroMetalView.shotMode = true; OVDiag.flatShots = true
        defer { APHeroMetalView.shotMode = false; OVDiag.flatShots = false }
        for dark in [true, false] {
            let tag = dark ? "dark" : "light"
            for (nm, w) in [("wide", CGFloat(1294)), ("narrow", CGFloat(700))] {
                if let i = Self.city(dark: dark, width: w, steps: 3) { Self.write(i, "apps-\(tag)-\(nm).png") }
                if let i = Self.root(dark: dark, width: w, steps: 0.7) { Self.write(i, "processes-\(tag)-\(nm).png") }
            }
            if let i = Self.city(dark: dark, width: 1294, steps: 3, hover: 1) { Self.write(i, "apps-\(tag)-hover.png") }
            if let i = Self.root(dark: dark, width: 1294, steps: 3, hover: 2) { Self.write(i, "processes-\(tag)-hover.png") }
            var cf: [CGImage] = [], rf: [CGImage] = []
            for k in 0..<24 {
                let st = 0.12 * Double(k + 1)
                if let i = Self.city(dark: dark, width: 1294, steps: st, hover: k >= 14 ? 2 : nil) { cf.append(i) }
                if let i = Self.root(dark: dark, width: 1294, steps: 0.12 * Double(k + 1), hover: k >= 16 ? 0 : nil) { rf.append(i) }
            }
            MNHeroShotTests.gif(cf, "apps-\(tag).gif"); MNHeroShotTests.gif(rf, "processes-\(tag).gif")
        }
    }
}

struct APSettleTests {
    @Test func approachSnapsAndStops() {
        var a: Float = 0; var steps = 0
        while APCityView.approach(&a, to: 1, by: 0.1) { steps += 1; if steps > 500 { break } }
        #expect(a == 1)
        #expect(steps < 100)
        // already there: no movement reported
        #expect(!APCityView.approach(&a, to: 1, by: 0.1))
    }
    @Test func settledComparesWithEpsilon() {
        let p = APCityMap.Place(x: 1, z: 2, half: 0.1, h: 0.3)
        var q = p; q.h += 0.0005
        #expect(APCityView.settled([p], [q]))
        q.h += 0.01
        #expect(!APCityView.settled([p], [q]))
        #expect(!APCityView.settled([p], []))
    }
}
