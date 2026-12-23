import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import Testing
import LucidCore
import LucidDesign
@testable import LucidInsight
@testable import Lucid

/// Offscreen renders of the three Wow features (LUCID_WOW_OUT=<dir>); nothing is opened. Without the variable the file does nothing.
/// The popover and the answer card are drawn as the SwiftUI views they are made of (the real popover is an NSPopover window, which cannot be rendered offscreen).
@MainActor
struct WowShotTests {
    static let out = ProcessInfo.processInfo.environment["LUCID_WOW_OUT"]
    static let topo = ChipHeroShotTests.topo
    static let W: CGFloat = 1294, H: CGFloat = 500

    static func plate<V: View>(_ v: V) -> some View {
        v.background(RoundedRectangle(cornerRadius: 16).fill(Color(red: 0.12, green: 0.13, blue: 0.17).opacity(0.96)))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.7))
            .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
    }

    /// One frame of the CPU page: the persistent hero view (its camera, light and tween keep their state), the card, and an optional overlay.
    static func cpuFrame<O: View>(_ v: CPUHeroView, loads: [Double], used: Double, @ViewBuilder overlay: () -> O) -> CGImage? {
        HeroShot.on = true; OVDiag.flatShots = true
        defer { HeroShot.on = false; HeroShot.provider = nil; OVDiag.flatShots = false }
        HeroShot.provider = { sz in v.appearance = NSAppearance(named: .darkAqua); v.frame = CGRect(origin: .zero, size: sz); return v.shot() }
        let m = ChipHeroShotTests.model(loads: loads); m.live.coresUsed.set(used)
        let r = ImageRenderer(content: ZStack(alignment: .topLeading) {
            CPUHeroCard(model: m, wide: true, topology: topo)
            overlay()
        }.padding(.horizontal, 22).padding(.vertical, 14).frame(width: W, height: H, alignment: .topLeading).background(PageBackdrop()).environment(\.colorScheme, .dark))
        r.scale = 2
        return r.cgImage
    }
    static func gif(_ frames: [CGImage], _ name: String, delay: Double = 0.08) {
        guard let dir = out, !frames.isEmpty else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dir).appendingPathComponent(name) as CFURL, UTType.gif.identifier as CFString, frames.count, nil) else { return }
        CGImageDestinationSetProperties(d, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for f in frames { CGImageDestinationAddImage(d, f, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary) }
        CGImageDestinationFinalize(d)
    }
    static func png(_ img: CGImage, _ name: String) { guard let dir = out else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dir).appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    }
    static func prepare() { _ = NSApplication.shared; ChipHeroView.shotMode = true; NSApp.appearance = NSAppearance(named: .darkAqua) }
    static func finish() { ChipHeroView.shotMode = false; NSApp.appearance = nil }
    static func newCPU(_ loads: [Double]) -> CPUHeroView {
        let v = CPUHeroView(topology: topo); v.appearance = NSAppearance(named: .darkAqua)
        v.frame = CGRect(x: 0, y: 0, width: 1250, height: 430)
        v.setLoads(host: loads, animated: false); v.shotAdvance(seconds: 1); return v
    }
    static var snap: Snapshot { APFixture.snapshot() }

    // MARK: 1. numbers that count, the scene arrives with them

    @Test func countingNumbers() {
        guard Self.out != nil else { return }
        Self.prepare(); defer { Self.finish() }
        let a = ChipHeroShotTests.loadsMid, b = ChipHeroShotTests.loadsHot
        let v = Self.newCPU(a)
        let from = a.reduce(0, +), to = b.reduce(0, +)
        var fr: [CGImage] = []
        for i in 0..<30 {
            if i == 6 { v.setLoads(host: b) }                       // a new sample arrives
            if i >= 6 { v.shotAdvance(seconds: 1.0 / 20) } else { v.shotAdvance(seconds: 1.0 / 20) }
            // the number follows the same curve and duration as the scene
            let k = i < 6 ? 0 : WowMotion.ease(Double(i - 5) / 20 / WowMotion.duration)
            if let img = Self.cpuFrame(v, loads: i < 6 ? a : b, used: from + (to - from) * k, overlay: { EmptyView() }) { fr.append(img) }
        }
        Self.gif(fr, "1-numbers-count.gif", delay: 0.05)
        if let f = fr.first { Self.png(f, "1-numbers-before.png") }
        if let f = fr.last { Self.png(f, "1-numbers-after.png") }
    }

    // MARK: 2. click an object

    static func cardOverlay(_ c: WowCard, x: CGFloat, y: CGFloat) -> some View {
        Self.plate(WowCardView(card: c)).fixedSize().offset(x: x, y: y)
    }

    @Test func clickToExplain() {
        guard Self.out != nil else { return }
        Self.prepare(); defer { Self.finish() }
        let loads = ChipHeroShotTests.loadsMid
        WowCenter.shared.snapshot = Self.snap
        let v = Self.newCPU(loads)
        let layout = CPULayout.make(Self.topo)
        let avg = CPUHeroMap.clusterAverages(CPUHeroMap.renderLoads(loads, layout: layout), layout: layout)
        let card = WowExplain.cpuCluster(index: 0, name: "Super", cores: 6, l2Bytes: 16 << 20, load: avg[0], snapshot: Self.snap)
        let f = v.wowFocus(0) ?? CGPoint(x: 0.4, y: 0.5)
        var fr: [CGImage] = []
        for _ in 0..<4 { if let i = Self.cpuFrame(v, loads: loads, used: loads.reduce(0, +), overlay: { EmptyView() }) { fr.append(i) } }
        // the click: camera flies in (0.5 s), the cluster lights, the popover follows
        v.wow.cam.go(zoom: WowCam.clickZoom, fx: f.x, fy: f.y, animated: true); v.setHovered(0)
        for i in 0..<14 {
            v.shotAdvance(seconds: 1.0 / 20)
            let pop = i >= 8
            if let img = Self.cpuFrame(v, loads: loads, used: loads.reduce(0, +), overlay: { if pop { Self.cardOverlay(card, x: 700, y: 160) } }) { fr.append(img) }
        }
        for _ in 0..<10 { v.shotAdvance(seconds: 1.0 / 20); if let i = Self.cpuFrame(v, loads: loads, used: loads.reduce(0, +), overlay: { Self.cardOverlay(card, x: 700, y: 160) }) { fr.append(i) } }
        // Esc: the camera flies back
        v.wow.cam.reset(animated: true); v.setHovered(nil)
        for _ in 0..<12 { v.shotAdvance(seconds: 1.0 / 20); if let i = Self.cpuFrame(v, loads: loads, used: loads.reduce(0, +), overlay: { EmptyView() }) { fr.append(i) } }
        Self.gif(fr, "2-click-explain-cpu.gif", delay: 0.07)
        if fr.count > 22 { Self.png(fr[22], "2-click-explain-cpu.png") }
    }

    /// Every hero's popover from the same fixtures (what each object says).
    @Test func explainCards() {
        guard Self.out != nil else { return }
        let s = Self.snap
        WowCenter.shared.snapshot = s
        let apps = APCityMap.apps(s.groups), ps = APRootMap.procs(s)
        var net = NetworkHeroInput(); net.link.kind = .wifi; net.link.phy = 7; net.link.band = 2; net.link.channel = 44; net.link.width = 4; net.link.rssi = -61; net.link.noise = -95; net.link.txMbps = 432
        net.down = 9.4e6; net.up = 1.2e6; net.apps = [NetworkApp(id: "Safari", name: "Safari", down: 4.1e6, up: 0.3e6, path: nil)]
        let b = BatterySnapshot(externalConnected: true, isCharging: true, percent: 78, voltageMV: 12_400, amperageMA: 1800, temperatureC: 31, cycleCount: 214, adapter: AdapterInfo(name: "96W", watts: 96), healthPercent: 94)
        let cards: [WowCard] = [
            WowExplain.cpuCluster(index: 0, name: "Super", cores: 6, l2Bytes: 16 << 20, load: 0.62, snapshot: s),
            WowExplain.gpuWindow(index: 1, name: "Safari", percent: 14.4, isRest: false, busy: 39, cores: 32, appID: "Safari", why: "Draws web pages and runs their animations on the graphics chip."),
            WowExplain.memoryLayer(.app, bytes: 15 << 30, total: 36 << 30, swapMiB: 1229, pressure: 1, snapshot: s),
            WowExplain.storageSegment(kind: .docker, bytes: 65_000_000_000, total: 994_000_000_000),
            WowExplain.networkObject(slot: WowNetSlot.link, input: net),
            WowExplain.energyBeam(slot: 0, watts: 11.2, total: 19, snapshot: s),
            WowExplain.fan(slot: 0, side: "The left fan", rpm: 2319, max: 7826, effort: 0.3, dieC: 52, snapshot: s),
            WowExplain.battery(slot: 3, snapshot: b),
            WowExplain.appTower(rank: 0, app: apps[0], snapshot: s),
            WowExplain.processNeedle(slot: 0, proc: ps.first { $0.name == "launchd" }!, domain: .system, snapshot: s),
        ]
        let grid = LazyVGrid(columns: [GridItem(.fixed(330), spacing: 14), GridItem(.fixed(330), spacing: 14), GridItem(.fixed(330), spacing: 14)], alignment: .leading, spacing: 14) {
            ForEach(Array(cards.enumerated()), id: \.offset) { _, c in
                VStack(alignment: .leading, spacing: 4) {
                    Text(c.hero.rawValue.uppercased() + (c.rowID.map { "  \u{2192} row: \($0)" } ?? "  (no row)")).font(.system(size: 10, design: .monospaced)).foregroundStyle(.white.opacity(0.5))
                    Self.plate(WowCardView(card: c))
                }
            }
        }.padding(20).frame(width: 1100, alignment: .topLeading).background(Color(red: 0.07, green: 0.08, blue: 0.11)).environment(\.colorScheme, .dark)
        let r = ImageRenderer(content: grid); r.scale = 2
        if let i = r.cgImage { Self.png(i, "2-explain-cards-all-heroes.png") }
    }

    // MARK: 3. "Why is my Mac slow?"

    @Test func slowTour() {
        guard Self.out != nil else { return }
        Self.prepare(); defer { Self.finish() }
        let loads = ChipHeroShotTests.loadsHot
        var s = Self.snap
        s.system.coreLoads = loads; s.system.cpuCoresUsed = loads.reduce(0, +); s.system.cpuCoresTotal = 18
        WowCenter.shared.snapshot = s
        let layout = CPULayout.make(Self.topo)
        let avg = CPUHeroMap.clusterAverages(CPUHeroMap.renderLoads(loads, layout: layout), layout: layout)
        let app = s.groups[2]
        let finding = Finding(id: "cpu-saturated", severity: .critical, title: "The processor is almost fully busy",
                              detail: "\(String(format: "%.1f", loads.reduce(0, +))) of 18 CPU cores are busy (\(Int((loads.reduce(0, +) / 18 * 100).rounded()))%). Biggest: \(app.name) \(String(format: "%.1f", app.cpuCores ?? 0)) cores.",
                              advice: ["Quit \(app.name) (\(String(format: "%.1f", app.cpuCores ?? 0)) cores) if you are done with it."], relatedIDs: [app.id])
        let plan = WowTour.plan(WowTourInput(findings: [finding], snapshot: s, clusterLoads: avg))
        #expect(plan.hero == .cpu && !plan.slots.isEmpty)
        let model = WowTourModel(); model.shown = true
        func tourCard(running: Bool) -> some View { model.running = running; return WowTourCardView(plan: plan, model: model).fixedSize().offset(x: 10, y: 300) }
        let v = Self.newCPU(loads)
        var fr: [CGImage] = []
        func snapFrame(running: Bool, card: Bool = true) { if let i = Self.cpuFrame(v, loads: loads, used: loads.reduce(0, +), overlay: { if card { tourCard(running: running) } }) { fr.append(i) } }
        for _ in 0..<3 { snapFrame(running: true, card: false) }
        // light the culprits in order, camera pushes in
        for slot in plan.slots.prefix(3) {
            v.setHovered(slot)
            if let f = v.wowFocus(slot) { v.wow.cam.go(zoom: 1.18, fx: f.x, fy: f.y, animated: true) }
            for _ in 0..<8 { v.shotAdvance(seconds: 0.06); snapFrame(running: true) }
        }
        for _ in 0..<14 { v.shotAdvance(seconds: 0.06); snapFrame(running: false) }
        Self.gif(fr, "3-why-slow-tour-cpu.gif", delay: 0.07)
        if let l = fr.last { Self.png(l, "3-why-slow-answer-cpu.png") }
        // the answer for a Mac with a full memory: the memory page, "App memory" lit
        var m = s; m.memory.pressureLevel = 4; m.memory.swapUsedMiB = 5200
        let mf = Finding(id: "memory-pressure", severity: .critical, title: "Memory is critically full", detail: "Memory pressure is critical: 33.9 of 36.0 GB in use and 5.1 GB swapped to disk. Biggest: \(m.groups[0].name) 6.6 GB.", advice: ["Quit \(m.groups[0].name) (6.6 GB) if you are done with it."], relatedIDs: [m.groups[0].id])
        let mp = WowTour.plan(WowTourInput(findings: [mf], snapshot: m, clusterLoads: []))
        #expect(mp.page == .memory && mp.slots == [MemCat.app.rawValue, MemCat.compressed.rawValue])
        MNHeroMetalView.shotMode = true; defer { MNHeroMetalView.shotMode = false }
        if let img = MNHeroShotTests.memoryPage(dark: true, width: 1294, input: MNHeroShotTests.memory(), steps: 3, hover: MemCat.app.rawValue) {
            let r = ImageRenderer(content: ZStack(alignment: .bottom) { Image(decorative: img, scale: 2); WowTourCardView(plan: mp, model: { let x = WowTourModel(); x.running = false; x.shown = true; return x }()).padding(.bottom, 16) }.frame(width: 1294, height: 510)); r.scale = 2
            if let i = r.cgImage { Self.png(i, "3-why-slow-answer-memory.png") }
        }
    }
}
