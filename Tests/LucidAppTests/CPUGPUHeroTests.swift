import Testing
import AppKit
import SwiftUI
import UniformTypeIdentifiers
@testable import Lucid
import LucidCore
import LucidInsight
import LucidDesign

/// The M5 Max as macOS reports it (sysctl values of a 36 GB M5 Max).
let chipM5MaxSysctl: [String: String] = [
    "machdep.cpu.brand_string": "Apple M5 Max", "hw.memsize": "38654705664", "hw.nperflevels": "2",
    "hw.perflevel0.name": "Super", "hw.perflevel0.physicalcpu": "6", "hw.perflevel0.cpusperl2": "6", "hw.perflevel0.l2cachesize": "16777216",
    "hw.perflevel1.name": "Performance", "hw.perflevel1.physicalcpu": "12", "hw.perflevel1.cpusperl2": "6", "hw.perflevel1.l2cachesize": "8388608",
]

@MainActor
struct ChipHeroMapTests {
    let topo = CPUTopology.parse(get: { chipM5MaxSysctl[$0] }, fallbackCores: 18)

    @Test func topologyIsRead() {
        #expect(topo.brand == "Apple M5 Max")
        #expect(topo.levels.map(\.name) == ["Super", "Performance"])
        #expect(topo.totalCores == 18)
        let c = topo.clusters
        #expect(c.map(\.cores) == [6, 6, 6])              // 12 Performance cores with 6 per L2 = two clusters
        #expect(c.map(\.name) == ["Super", "Performance A", "Performance B"])
        #expect(c[0].label == "SUPER \u{00B7} 6 CORES \u{00B7} 16 MB L2")
        #expect(c[1].label == "PERFORMANCE A \u{00B7} 6 CORES \u{00B7} 8 MB L2")
        #expect(topo.engraved == "APPLE M5 MAX")
        #expect(topo.coreWords == "6 Super + 12 Performance")
    }
    @Test func hostOrderListsTheWeakestCoresFirst() {
        // host_processor_info: the 12 Performance cores are 0...11, the 6 Super cores 12...17
        let c = topo.clusters
        #expect(c[0].firstHostCore == 12)
        #expect(c[1].firstHostCore == 0)
        #expect(c[2].firstHostCore == 6)
    }
    @Test func unknownTopologyFallsBack() {
        let t = CPUTopology.parse(get: { $0 == "machdep.cpu.brand_string" ? "Intel Core" : nil }, fallbackCores: 8)
        #expect(t.levels == [CPUTopology.Level(name: "Cores", cores: 8, perL2: 8, l2Bytes: 0)])
        #expect(t.clusters.count == 1)
        #expect(t.clusters[0].label == "CORES \u{00B7} 8 CORES")     // no cache size is claimed
    }
    @Test func layoutPlacesEveryCoreOnce() {
        let l = CPULayout.make(topo)
        #expect(l.clusters.count == 3 && l.cores.count == 18)
        #expect(Set(l.cores.map(\.host)).count == 18)
        for c in l.cores { #expect(abs(c.x) < CPULayout.dieX + 0.01) }
        for (a, b) in zip(l.clusters, l.clusters.dropFirst()) { #expect(a.x1 < b.x0) }
        #expect(l.cores.filter { $0.cluster == 0 }.allSatisfy { $0.x >= l.clusters[0].x0 && $0.x <= l.clusters[0].x1 })
    }
    @Test func perCoreLoadsFollowTheHostOrder() {
        var host = [Double](repeating: 0, count: 18)
        for i in 12..<18 { host[i] = 0.9 }          // the Super cores
        host[3] = 0.5                                // a Performance core of the first Performance cluster
        let l = CPULayout.make(topo)
        let r = CPUHeroMap.renderLoads(host, layout: l)
        #expect(zip(l.cores, r).filter { $0.0.cluster == 0 }.allSatisfy { $0.1 == 0.9 })
        #expect(zip(l.cores, r).filter { $0.0.cluster == 1 }.map(\.1).filter { $0 > 0 } == [0.5])
        #expect(zip(l.cores, r).filter { $0.0.cluster == 2 }.allSatisfy { $0.1 == 0 })
        #expect(CPUHeroMap.renderLoads([0.4], layout: l).filter { $0 > 0 }.count == 1)   // cores that are not reported are 0, not invented
        #expect(CPUHeroMap.renderLoads([2, -1] + [Double](repeating: 0, count: 16), layout: l).allSatisfy { $0 >= 0 && $0 <= 1 })
    }
    @Test func litCoresAndAverages() {
        let l = CPULayout.make(topo)
        var host = [Double](repeating: 0.02, count: 18)
        for i in 12..<15 { host[i] = 0.6 }
        let r = CPUHeroMap.renderLoads(host, layout: l)
        #expect(CPUHeroMap.lit(r) == 3)
        let a = CPUHeroMap.clusterAverages(r, layout: l)
        #expect(abs(a[0] - (3 * 0.6 + 3 * 0.02) / 6) < 1e-9)
        #expect(abs(a[1] - 0.02) < 1e-9)
    }
    @Test func packetDensityGrowsWithLoad() {
        #expect(CPUHeroMap.packetDensity([0, 0, 0]) == 0)
        #expect(CPUHeroMap.packetDensity([0.1, 0.1]) < CPUHeroMap.packetDensity([0.5, 0.5]))
        #expect(CPUHeroMap.packetDensity([1, 1]) == 1)
        #expect(CPUHeroMap.columnHeight(0) == 0 && CPUHeroMap.columnHeight(1) == 1 && CPUHeroMap.columnHeight(0.5) > 0.5)
    }
    @Test func hoverFindsTheClusterUnderThePointer() {
        let l = CPULayout.make(topo)
        let c = l.clusters[1]
        #expect(CPUHeroView.cluster(at: (c.x0 + c.x1) / 2, (c.z0 + c.l2z1) / 2, l) == 1)
        #expect(CPUHeroView.cluster(at: 0.7, 0.0, l) == nil)
    }
    @Test func coresAreHitAndLabelledFromTheSameProjection() {
        let l = CPULayout.make(topo)
        #expect(l.cores.map(\.tag).prefix(2) == ["P0", "P1"] || l.cores.map(\.tag).contains("S0"))
        #expect(Set(l.cores.map(\.tag)).count == 18)
        let v = CPUHeroView(topology: topo); v.frame = CGRect(x: 0, y: 0, width: 900, height: 480)
        let (R, c) = CPUGeometry.disc(v.bounds.size)
        for (k, core) in l.cores.enumerated() {
            let r = CPUGeometry.cellRect(core, centre: c, R: Double(R))
            #expect(v.slot(at: NSPoint(x: r.midX, y: r.midY)) == CPUHeroView.coreSlot + k)   // the pointer finds the cell the label sits on
            #expect(r.width > 40 && r.height > 36)
        }
        #expect(CPUTier.of(0.49) == .low && CPUTier.of(0.5) == .mid && CPUTier.of(0.85) == .mid && CPUTier.of(0.86) == .hot)
    }
    @Test func coreHistoryKeepsSixtySeconds() {
        let h = CPUCoreHistory(); 
        for i in 0..<100 { h.push([Double(i % 10) / 10], now: 1000 + Double(i)) }
        let s = h.series(host: 0, now: 1099)
        #expect(s.count == 61 && s.allSatisfy { $0.age <= 60 })
        #expect(h.series(host: 5, now: 1099).isEmpty)
    }
    @Test func cpuShaderCompilesAndDraws() {
        ChipHeroView.shotMode = true
        defer { ChipHeroView.shotMode = false }
        let v = CPUHeroView(topology: topo)
        v.frame = CGRect(x: 0, y: 0, width: 600, height: 300)
        v.setLoads(host: (0..<18).map { Double($0) / 18 }, animated: false)
        let img = v.shot()
        #expect(img != nil)
    }
}

@MainActor
struct GPUHeroMapTests {
    static func apps(_ p: [(String, Double)]) -> [GPUApp] { p.map { GPUApp(id: $0.0, name: $0.0, percent: $0.1) } }

    @Test func windowsAreTheRealUsersAndTheRest() {
        let s = GPUHeroMap.sheets(apps: Self.apps([("WindowServer", 18), ("Safari", 11), ("Xcode", 5), ("Slack", 3), ("Mail", 1)]), busy: 39)
        #expect(s.map(\.name) == ["WindowServer", "Safari", "Xcode", "Slack", "Everything else"])   // at most 5 windows: the 5th app folds into the rest
        #expect(abs(s.last!.percent - 2) < 1e-9 && s.last!.isRest)
        #expect(GPUHeroMap.sheets(apps: [], busy: 0.2).isEmpty)
        #expect(GPUHeroMap.sheets(apps: [], busy: 12).map(\.name) == ["Everything else"])
        #expect(GPUHeroMap.sheets(apps: Self.apps([("A", 0.2)]), busy: 0.2).isEmpty)               // under half a percent is not a window
    }
    @Test func litTilesAreTheBusyShareOfTheCores() {
        let sh = GPUHeroMap.sheets(apps: Self.apps([("WindowServer", 18), ("Safari", 11), ("Xcode", 5), ("Slack", 3)]), busy: 39)
        let t = GPUHeroMap.tiles(cores: 32, busy: 39, sheets: sh)
        #expect(GPUHeroMap.lit(t.level) == 13)            // 39% of 32 = 12.48 -> 13 tiles, the last one partly lit
        #expect(t.level.filter { $0 == 1 }.count == 12)
        #expect(t.level.filter { $0 > 0 && $0 < 1 }.count == 1)
        let own = (0..<5).map { o in t.owner.filter { $0 == o }.count }
        #expect(own.reduce(0, +) == 13)
        #expect(own[0] > own[1] && own[1] > own[2] && own[2] >= own[3] && own[3] >= own[4])   // windows light tiles in proportion to their share
        #expect(GPUHeroMap.lit(GPUHeroMap.tiles(cores: 32, busy: 0, sheets: sh).level) == 0)
        #expect(GPUHeroMap.lit(GPUHeroMap.tiles(cores: 32, busy: 100, sheets: sh).level) == 32)
        #expect(Set(GPUHeroMap.order(32)).count == 32)                 // every tile exactly once
    }
    @Test func gridMemoryAndClock() {
        #expect(GPUHeroMap.grid(32) == (8, 4))
        #expect(GPUHeroMap.grid(10).cols * GPUHeroMap.grid(10).rows >= 10)
        #expect(GPUHeroMap.memFill(used: 2_400_000_000, total: 36_000_000_000)! > 0.066)
        #expect(GPUHeroMap.memFill(used: nil, total: 8) == nil)
        #expect(GPUHeroMap.refreshHz(maxFPS: 120) == 120 && GPUHeroMap.refreshHz(maxFPS: nil) == 60)
        var s = GPUState(); s.freqMHz = 800; s.maxFreqMHz = 1600
        #expect(GPUHeroMap.clockRatio(s) == 0.5)
        s.maxFreqMHz = nil
        #expect(GPUHeroMap.clockRatio(s) == nil)
    }
    @Test func gpuShaderCompilesAndDraws() {
        ChipHeroView.shotMode = true
        defer { ChipHeroView.shotMode = false }
        let v = GPUHeroView()
        v.frame = CGRect(x: 0, y: 0, width: 600, height: 300)
        v.setState(ChipHeroShotTests.gpuState(busy: 39), animated: false)
        #expect(v.shot() != nil)
        #expect(v.slot(at: NSPoint(x: 5, y: 5)) == nil)
    }
}

/// Offscreen renders of the heroes for review (LUCID_HERO_OUT=<dir>); without it only the pipeline checks above run.
@MainActor
struct ChipHeroShotTests {
    static let out = ProcessInfo.processInfo.environment["LUCID_HERO_OUT"]
    static let topo = CPUTopology.parse(get: { chipM5MaxSysctl[$0] }, fallbackCores: 18)

    static func png(_ img: CGImage, _ name: String) {
        guard let dir = out else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dir).appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    }
    static func gif(_ frames: [CGImage], _ name: String) {
        guard let dir = out else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dir).appendingPathComponent(name) as CFURL, UTType.gif.identifier as CFString, frames.count, nil) else { return }
        CGImageDestinationSetProperties(d, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for f in frames { CGImageDestinationAddImage(d, f, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary) }
        CGImageDestinationFinalize(d)
    }

    /// A busy-ish afternoon: the Super cores carry the work, one Performance cluster is warm, the other idles.
    static let loadsMid: [Double] = [0.12, 0.05, 0.31, 0.02, 0.18, 0.08, 0.04, 0.02, 0.07, 0.01, 0.03, 0.05, 0.92, 0.74, 0.61, 0.38, 0.55, 0.22]
    static let loadsHot: [Double] = [0.5, 0.9, 0.6, 0.85, 0.7, 0.95, 0.55, 0.8, 0.65, 0.9, 0.75, 0.6, 1, 0.97, 0.99, 0.88, 1, 0.93]

    static func model(loads: [Double]) -> OverviewModel {
        let m = OverviewModel()
        m.live.coresUsed.set(loads.reduce(0, +)); m.live.coreLoads.set(loads)
        let apps = [("Safari", "1.52 cores"), ("Xcode", "0.94 cores"), ("WindowServer", "0.57 cores")]
        m.rowsCPU = apps.map { OVRow(id: $0.0, name: $0.0, bundlePath: nil) }
        m.live.rank[.cpu]!.set(apps.enumerated().map { OVApp(id: $1.0, name: $1.0, bundlePath: nil, value: 1, text: $1.1, fraction: 0.5, flash: 0) })
        return m
    }

    static func cpuCard(dark: Bool, width: CGFloat, loads: [Double], steps: Double, hover: Int? = nil) -> CGImage? {
        HeroShot.on = true; OVDiag.flatShots = true
        defer { HeroShot.on = false; HeroShot.provider = nil; OVDiag.flatShots = false }
        HeroShot.provider = { sz in
            let v = CPUHeroView(topology: topo)
            v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            v.frame = CGRect(origin: .zero, size: sz)
            v.setLoads(host: loads, animated: false)
            if let h = hover { v.setHovered(h); v.shotSettle() }
            v.shotAdvance(seconds: steps)
            return v.shot()
        }
        let wide = width - 44 >= 700
        let h: CGFloat = wide ? 500 : 820
        let r = ImageRenderer(content: CPUHeroCard(model: model(loads: loads), wide: wide, topology: topo).padding(.horizontal, 22).padding(.vertical, 14).frame(width: width, height: h, alignment: .top).background(PageBackdrop()).environment(\.colorScheme, dark ? .dark : .light))
        r.scale = 2
        return r.cgImage
    }

    static func gpuState(busy: Double) -> GPUState {
        var s = GPUState()
        s.available = true; s.busy = busy; s.cores = 32; s.watts = 4.2; s.freqMHz = 1398; s.maxFreqMHz = 1578; s.memInUse = 2_400_000_000; s.memTotal = 38_654_705_664
        s.level = busy >= 70 ? .heavy : busy >= 30 ? .busy : busy >= 8 ? .light : .idle
        s.apps = busy < 1 ? [] : [GPUApp(id: "WindowServer", name: "WindowServer", percent: busy * 0.46), GPUApp(id: "Safari", name: "Safari", percent: busy * 0.28), GPUApp(id: "Xcode", name: "Xcode", percent: busy * 0.13), GPUApp(id: "Slack", name: "Slack", percent: busy * 0.08)]
        return s
    }
    static func gpuCard(dark: Bool, width: CGFloat, busy: Double, steps: Double, hover: Int? = nil) -> CGImage? {
        HeroShot.on = true; OVDiag.flatShots = true
        defer { HeroShot.on = false; HeroShot.provider = nil; OVDiag.flatShots = false }
        let st = gpuState(busy: busy)
        HeroShot.provider = { sz in
            let v = GPUHeroView()
            v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            v.frame = CGRect(origin: .zero, size: sz)
            v.setState(st, animated: false)
            if let h = hover { v.setHovered(h); v.shotSettle() }
            v.shotAdvance(seconds: steps)
            return v.shot()
        }
        let m = OverviewModel()
        m.live.gpu.set(st); m.gpuCores = 32; m.gpuAvailable = true
        m.rowsGPU = st.apps.map { OVRow(id: $0.id, name: $0.name, bundlePath: nil) }
        let wide = width - 44 >= 700
        let h: CGFloat = wide ? 500 : 860
        let r = ImageRenderer(content: GPUHeroCard(model: m, wide: wide).padding(.horizontal, 22).padding(.vertical, 14).frame(width: width, height: h, alignment: .top).background(PageBackdrop()).environment(\.colorScheme, dark ? .dark : .light))
        r.scale = 2
        return r.cgImage
    }

    @Test func gpuShots() throws {
        guard Self.out != nil else { return }
        _ = NSApplication.shared
        ChipHeroView.shotMode = true
        defer { ChipHeroView.shotMode = false; NSApp.appearance = nil }
        for dark in [true, false] {
            let d = dark ? "dark" : "light"
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for (n, w) in [("wide", 1294.0), ("narrow", 700.0)] {
                if let c = Self.gpuCard(dark: dark, width: w, busy: 39, steps: 3) { Self.png(c, "gpu-\(n)-\(d).png") }
            }
            if let c = Self.gpuCard(dark: dark, width: 1294, busy: 88, steps: 3) { Self.png(c, "gpu-heavy-\(d).png") }
            if let c = Self.gpuCard(dark: dark, width: 1294, busy: 2, steps: 3) { Self.png(c, "gpu-idle-\(d).png") }
            if let c = Self.gpuCard(dark: dark, width: 1294, busy: 39, steps: 2, hover: 1) { Self.png(c, "gpu-hover-\(d).png") }
            var fr: [CGImage] = []
            let v = GPUHeroView(); v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            v.frame = CGRect(x: 0, y: 0, width: 1250, height: 430)
            v.setState(Self.gpuState(busy: 39), animated: false); v.shotAdvance(seconds: 1)
            for i in 0..<24 {
                if i == 8 { v.setState(Self.gpuState(busy: 72)) }
                v.shotAdvance(seconds: 0.1)
                if let img = v.shot() { fr.append(img) }
            }
            Self.gif(fr, "gpu-\(d).gif")
        }
    }

    @Test func cpuShots() throws {
        guard Self.out != nil else { return }
        _ = NSApplication.shared
        ChipHeroView.shotMode = true
        defer { ChipHeroView.shotMode = false; NSApp.appearance = nil }
        for dark in [true, false] {
            let d = dark ? "dark" : "light"
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for (n, w) in [("wide", 1294.0), ("narrow", 700.0)] {
                if let c = Self.cpuCard(dark: dark, width: w, loads: Self.loadsMid, steps: 3) { Self.png(c, "cpu-\(n)-\(d).png") }
            }
            if let c = Self.cpuCard(dark: dark, width: 1294, loads: Self.loadsHot, steps: 3) { Self.png(c, "cpu-hot-\(d).png") }
            if let c = Self.cpuCard(dark: dark, width: 1294, loads: Self.loadsMid, steps: 2, hover: 0) { Self.png(c, "cpu-hover-\(d).png") }
            // 24 frames, 0.1 s apart: the load changes half way
            var fr: [CGImage] = []
            let v = CPUHeroView(topology: Self.topo); v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            v.frame = CGRect(x: 0, y: 0, width: 1250, height: 430)
            v.setLoads(host: Self.loadsMid, animated: false); v.shotAdvance(seconds: 1)
            for i in 0..<24 {
                if i == 8 { v.setLoads(host: Self.loadsHot) }
                v.shotAdvance(seconds: 0.1)
                if let img = v.shot() { fr.append(img) }
            }
            Self.gif(fr, "cpu-\(d).gif")
        }
    }

    /// A 60 s history per core that ends at the loads given: a slow random walk, so every cell shows a trace.
    static func seedHistory(_ end: [Double]) {
        let h = CPUCoreHistory.shared; h.reset()
        let now = ProcessInfo.processInfo.systemUptime
        var rng = SystemRandomNumberGenerator()
        var cur = end.map { min(1, max(0, $0 + Double.random(in: -0.25...0.25, using: &rng))) }
        for i in 0..<60 {
            for k in cur.indices { cur[k] = min(1, max(0, cur[k] + (end[k] - cur[k]) * 0.06 + Double.random(in: -0.12...0.12, using: &rng))) }
            h.push(i == 59 ? end : cur, now: now - Double(59 - i))
        }
    }
    static func cpuPage(dark: Bool, window: CGSize, loads: [Double], hover: Int? = nil) -> CGImage? {
        HeroShot.on = true; OVDiag.flatShots = true; CPUHeroCard.shotHover = hover
        defer { HeroShot.on = false; HeroShot.provider = nil; OVDiag.flatShots = false; CPUHeroCard.shotHover = nil }
        seedHistory(loads)
        HeroShot.provider = { sz in
            let v = CPUHeroView(topology: topo)
            v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            v.frame = CGRect(origin: .zero, size: sz)
            v.setLoads(host: loads, animated: false)
            if let h = hover { v.setHovered(h); v.shotSettle() }
            v.shotAdvance(seconds: 3)
            return v.shot()
        }
        let content = CGSize(width: window.width - 232, height: window.height - 52)
        let wide = content.width >= CPUHeroCard.wideMin
        let sh = CPUHeroCard.sceneHeight(width: content.width, pageHeight: content.height)
        let r = ImageRenderer(content: CPUHeroCard(model: model(loads: loads), wide: wide, topology: topo, sceneHeight: sh).padding(.horizontal, 22).padding(.vertical, 14).frame(width: content.width, height: wide ? sh + HeroMetrics.chrome + 28 : sh + 330, alignment: .top).background(PageBackdrop()).environment(\.colorScheme, dark ? .dark : .light))
        r.scale = 2
        return r.cgImage
    }
    @Test func cpuPageShots() throws {
        guard Self.out != nil else { return }
        _ = NSApplication.shared
        ChipHeroView.shotMode = true
        defer { ChipHeroView.shotMode = false; NSApp.appearance = nil }
        for dark in [true, false] {
            let d = dark ? "dark" : "light"
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for (n, sz) in [("1500", CGSize(width: 1500, height: 950)), ("1100", CGSize(width: 1100, height: 800))] {
                if let c = Self.cpuPage(dark: dark, window: sz, loads: Self.loadsMid) { Self.png(c, "cpu2-\(n)-\(d)-v2.png") }
            }
            if let c = Self.cpuPage(dark: dark, window: CGSize(width: 1500, height: 950), loads: Self.loadsHot) { Self.png(c, "cpu2-hot-\(d).png") }
            if let c = Self.cpuPage(dark: dark, window: CGSize(width: 1500, height: 950), loads: Self.loadsMid, hover: 100 + 13) { Self.png(c, "cpu2-hover-\(d).png") }
        }
    }
}
