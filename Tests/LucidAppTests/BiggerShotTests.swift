import Testing
import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers
@testable import Lucid
import LucidCore
import LucidDesign

/// Offscreen renders of all ten page heroes at the page sizes of a 1500x950 and a 1100x800 window, dark
/// (LUCID_BIGGER_OUT=<dir>, LUCID_BIGGER_TAG=before|after, LUCID_BIGGER_ONLY=cpu,gpu,...). Without the variable the test does nothing.
@MainActor
struct BiggerShotTests {
    static let env = ProcessInfo.processInfo.environment
    /// (window, page width, page height): the page area beside the sidebar and inspector.
    static let sizes: [(String, CGFloat, CGFloat)] = [("1500x950", 1079, 905), ("1100x800", 679, 755)]

    static func png(_ img: CGImage, _ name: String) {
        guard let dir = env["LUCID_BIGGER_OUT"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dir).appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    }
    static func card<V: View>(_ v: V, w: CGFloat, h: CGFloat) -> CGImage? {
        let r = ImageRenderer(content: v.padding(.horizontal, 22).padding(.vertical, 14).frame(width: w, height: h, alignment: .top).background(PageBackdrop()).environment(\.colorScheme, .dark))
        r.scale = 2; return r.cgImage
    }

    @Test func shots() throws {
        let env = Self.env
        guard env["LUCID_BIGGER_OUT"] != nil else { return }
        let tag = env["LUCID_BIGGER_TAG"] ?? "after"
        let only = env["LUCID_BIGGER_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        _ = NSApplication.shared
        NSApp.appearance = NSAppearance(named: .darkAqua)
        OVDiag.flatShots = true; HeroMetalView.shotMode = true; ChipHeroView.shotMode = true; MNHeroMetalView.shotMode = true; APHeroMetalView.shotMode = true; StorageDiscView.shotMode = true
        HeroShot.on = true
        defer { OVDiag.flatShots = false; HeroMetalView.shotMode = false; ChipHeroView.shotMode = false; MNHeroMetalView.shotMode = false; APHeroMetalView.shotMode = false; StorageDiscView.shotMode = false; HeroShot.on = false; HeroShot.provider = nil; NSApp.appearance = nil }
        let dark = true
        let ap = NSAppearance(named: .darkAqua)
        for (name, pw, ph) in Self.sizes {
            let wide = pw >= HeroMetrics.wideMin
            let sh = HeroMetrics.sceneHeight(wide: wide, pageHeight: ph)
            let ch = wide ? sh + 100 : sh + 560
            func run(_ hero: String, _ f: () -> CGImage?) { if only == nil || only!.contains(hero), let i = f() { Self.png(i, "\(hero)-\(name)-\(tag).png") } }

            run("cpu") {
                HeroShot.provider = { sz in
                    let v = CPUHeroView(topology: ChipHeroShotTests.topo); v.appearance = ap; v.frame = CGRect(origin: .zero, size: sz)
                    v.setLoads(host: ChipHeroShotTests.loadsMid, animated: false); v.shotAdvance(seconds: 3); return v.shot()
                }
                return Self.card(CPUHeroCard(model: ChipHeroShotTests.model(loads: ChipHeroShotTests.loadsMid), wide: wide, topology: ChipHeroShotTests.topo, sceneHeight: sh), w: pw, h: ch)
            }
            run("gpu") {
                let st = ChipHeroShotTests.gpuState(busy: 39)
                HeroShot.provider = { sz in
                    let v = GPUHeroView(); v.appearance = ap; v.frame = CGRect(origin: .zero, size: sz)
                    v.setState(st, animated: false); v.shotAdvance(seconds: 3); return v.shot()
                }
                let m = OverviewModel(); m.live.gpu.set(st); m.gpuCores = 32; m.gpuAvailable = true
                m.rowsGPU = st.apps.map { OVRow(id: $0.id, name: $0.name, bundlePath: nil) }
                return Self.card(GPUHeroCard(model: m, wide: wide, sceneHeight: sh), w: pw, h: ch)
            }
            run("memory") {
                let input = MNHeroShotTests.memory()
                MemoryScene.shotProvider = { sz in
                    let v = MemoryHeroView(); v.appearance = ap; v.frame = CGRect(origin: .zero, size: sz)
                    v.set(input, animated: false); v.shotAdvance(seconds: 3); return v.shotWithLabels()
                }
                defer { MemoryScene.shotProvider = nil }
                let m = MemoryHeroModel(); m.input = input
                return Self.card(MemoryHeroCard(model: m, wide: wide, sceneH: sh), w: pw, h: ch)
            }
            run("network") {
                let input = MNHeroShotTests.network()
                NetworkScene.shotProvider = { sz in
                    let v = NetworkHeroView(); v.appearance = ap; v.frame = CGRect(origin: .zero, size: sz)
                    v.set(input, animated: false); v.shotAdvance(seconds: 3); return v.shotWithLabels()
                }
                defer { NetworkScene.shotProvider = nil }
                let m = NetworkHeroModel(); m.input = input
                return Self.card(NetworkHeroCard(model: m, wide: wide, sceneH: sh), w: pw, h: ch)
            }
            run("storage") {
                let m = StorageRenderTests.model()
                m.seed(space: m.space, layout: m.layout, items: m.items, snapshots: m.snapshots, ssd: m.ssd, others: m.others, swapUsedMiB: 8922.6, swapTotalMiB: 10240, measuredAt: nil, measuring: false)
                let segs = m.segments
                StorageDiscScene.shotProvider = { sz in
                    let v = StorageDiscView(model: nil); v.appearance = ap; v.frame = CGRect(origin: .zero, size: sz)
                    v.setSegments(segs); v.setMeasuring(false); v.shotSetRates(read: 3.8e8, write: 1.2e8); v.shotAdvance(seconds: 1.5); return v.shot()
                }
                defer { StorageDiscScene.shotProvider = nil }
                return Self.card(StorageHeroCard(model: m, wide: wide, sceneHeight: sh), w: pw, h: ch)
            }
            func scene(_ hero: String, _ s: HeroScene, _ v: some View) {
                run(hero) {
                    HeroSceneView.shotProvider = { sz in
                        let hv = HeroMetalView(scene: s); hv.appearance = ap; hv.frame = CGRect(origin: .zero, size: sz)
                        s.settle(); hv.shotAdvance(seconds: 2); return hv.shot()
                    }
                    defer { HeroSceneView.shotProvider = nil }
                    return Self.card(v, w: pw, h: ch)
                }
            }
            let (em, es) = HeroShotTests.energy(); scene("energy", es, EnergyHeroCard(model: em, wide: wide, height: sh))
            let (fm, fs) = HeroShotTests.fans(); scene("fans", fs, FansHeroCard(model: fm, wide: wide, height: sh))
            let (bm, bs) = HeroShotTests.battery(); scene("battery", bs, BatteryHeroCard(model: bm, wide: wide, height: sh))
            run("apps") {
                let apps = APCityMap.apps(APFixture.snapshot().groups)
                APCityScene.shotProvider = { sz in
                    let v = APCityView(); v.appearance = ap; v.frame = CGRect(origin: .zero, size: sz)
                    v.set(apps, animated: false); v.shotAdvance(seconds: 3); return v.shotWithLabels()
                }
                defer { APCityScene.shotProvider = nil }
                let m = APCityModel(); m.apps = apps; m.processes = 863
                return Self.card(APCityCard(model: m, wide: wide, sceneH: sh), w: pw, h: ch)
            }
            run("processes") {
                let s1 = APFixture.snapshot()
                let input = APRootInput(procs: APRootMap.procs(s1), apps: 63)
                APRootScene.shotProvider = { sz in
                    let v = APRootView(); v.appearance = ap; v.frame = CGRect(origin: .zero, size: sz)
                    v.set(input, animated: false); v.shotAdvance(seconds: 1); return v.shotWithLabels()
                }
                defer { APRootScene.shotProvider = nil }
                let m = APRootModel(); m.input = input
                return Self.card(APRootCard(model: m, wide: wide, sceneH: sh), w: pw, h: ch)
            }
        }
    }
}
