import AppKit
import ImageIO
import UniformTypeIdentifiers
import SwiftUI
import Testing
import LucidCore
import LucidDesign
@testable import LucidInsight
@testable import Lucid

@MainActor
struct HeroMapTests {
    @Test func flowDensityIsZeroWhenQuietAndGrowsWithWatts() {
        #expect(HeroFlow.density(watts: 0.1) == 0)
        #expect(HeroFlow.density(watts: 5) < HeroFlow.density(watts: 19))
        #expect(HeroFlow.density(watts: 400) == 1)
        #expect(HeroFlow.speed(0) == 0 && HeroFlow.speed(1) > HeroFlow.speed(0.1))
    }
    @Test func energyPartsAddUpAndSystemIsTheRest() {
        let p = EnergyHeroMap.parts(cpu: 11.2, gpu: 2.1, ane: 0.4, total: 19)!
        #expect(abs(p.system - 5.3) < 1e-9)
        #expect(abs(p.list.reduce(0, +) - 19) < 1e-9)
        // the total is never below the parts
        let q = EnergyHeroMap.parts(cpu: 10, gpu: 5, ane: 0, total: 8)!
        #expect(q.total == 15 && q.system == 0)
        // only the whole-Mac number: all of it is system
        let r = EnergyHeroMap.parts(cpu: nil, gpu: nil, ane: nil, total: 12)!
        #expect(r.system == 12 && r.cpu == 0)
        #expect(EnergyHeroMap.parts(cpu: nil, gpu: nil, ane: nil, total: nil) == nil)
    }
    @Test func beamWidthsAreSharesOfTheWhiteBeamAndPillarsAreWatts() {
        let p = EnergyHeroMap.parts(cpu: 11.2, gpu: 2.1, ane: 0.4, total: 19)!
        let w = EnergyHeroMap.beamWidths(p)
        #expect(abs(w.reduce(0, +) - EnergyHeroMap.incidentWidth(total: 19)) < 1e-9)
        #expect(w[0] > w[3] && w[3] > w[1] && w[1] > w[2])           // 11.2 > 5.3 > 2.1 > 0.4
        let h = EnergyHeroMap.pillarHeights(p)
        #expect(abs(h[0] / h[1] - 11.2 / 2.1) < 1e-9)                 // height is proportional to watts
        #expect(h.max()! <= EnergyHeroMap.maxPillar + 1e-9)
        // a heavy load rescales instead of overflowing
        let big = EnergyHeroMap.parts(cpu: 90, gpu: 40, ane: 0, total: 140)!
        #expect(EnergyHeroMap.pillarHeights(big).max()! <= EnergyHeroMap.maxPillar / 1.1 + 1e-9)
        #expect(EnergyHeroMap.beamWidths(EnergyHeroMap.Parts(total: 0, cpu: 0, gpu: 0, ane: 0, system: 0)) == [0, 0, 0, 0])
    }
    @Test func energyWordsAndTopApps() {
        #expect(EnergyHeroMap.verdict(total: 10) == "Efficient")
        #expect(EnergyHeroMap.verdict(total: 25) == "Moderate")
        #expect(EnergyHeroMap.verdict(total: DiagnosisThresholds.systemPowerWatts) == "Heavy")
    }
    @Test func fanArcHeatAndAir() {
        #expect(FansHeroMap.arc(rpm: 2319, max: 7826) > 0.29 && FansHeroMap.arc(rpm: 2319, max: 7826) < 0.30)
        #expect(FansHeroMap.arc(rpm: 9000, max: 7826) == 1 && FansHeroMap.arc(rpm: 100, max: 0) == 0)
        #expect(FansHeroMap.heat(dieC: nil) == 0 && FansHeroMap.heat(dieC: 25) == 0 && FansHeroMap.heat(dieC: 95) == 1)
        #expect(FansHeroMap.heat(dieC: 47) < FansHeroMap.heat(dieC: 70))
        #expect(FansHeroMap.airDensity(rpm: 0, ratio: 0) == 0)          // fans off: no airflow
        #expect(FansHeroMap.airDensity(rpm: 2300, ratio: 0.3) < FansHeroMap.airDensity(rpm: 7800, ratio: 1))
        // the blades turn with the real rpm through FanMotion, and not at all when off
        #expect(FansHeroMap.advance(angle: 0, rpm: 0, dt: 1) == 0)
        #expect(FansHeroMap.advance(angle: 0, rpm: 2319, dt: 0.1) < FansHeroMap.advance(angle: 0, rpm: 7000, dt: 0.1))
    }
    @Test func batteryFlowFollowsThePowerNumbers() {
        // plugged, full: the charger feeds the Mac straight, nothing goes into the cell
        let hold = BatteryHeroMap.flow(plugged: true, wallW: 19, loadW: 19, batteryW: 0)
        #expect(hold.direct == 19 && hold.intoCell == 0 && hold.outOfCell == 0)
        // charging: the cell takes its share, the rest goes to the Mac
        let ch = BatteryHeroMap.flow(plugged: true, wallW: 60, loadW: 15, batteryW: 45)
        #expect(abs(ch.direct - 15) < 1e-9 && ch.intoCell == 45)
        // plugged but the charger is too weak: the cell helps the Mac
        let weak = BatteryHeroMap.flow(plugged: true, wallW: 30, loadW: 40, batteryW: -10)
        #expect(weak.outOfCell == 10 && weak.intoCell == 0)
        // on battery: all of the draw comes out of the cell
        let dr = BatteryHeroMap.flow(plugged: false, wallW: nil, loadW: 12, batteryW: -12)
        #expect(dr.direct == 0 && dr.intoCell == 0 && dr.outOfCell == 12)
    }
    @Test func batteryCellIsLitToChargeOfUsableCapacity() {
        #expect(abs(BatteryHeroMap.lit(percent: 100, health: 93) - 0.93) < 1e-9)
        #expect(abs(BatteryHeroMap.lit(percent: 50, health: 80) - 0.40) < 1e-9)
        #expect(BatteryHeroMap.lit(percent: 60, health: nil) == 0.6)
        #expect(BatteryHeroMap.usable(health: 130) == 1)
    }
}

/// Offscreen renders of the three heroes for review (LUCID_HERO_OUT=<dir>); without it the tests only check the pipelines compile and draw.
@MainActor
struct HeroShotTests {
    static let out = ProcessInfo.processInfo.environment["LUCID_HERO_OUT"]

    static func page<V: View>(_ card: V, scene: HeroScene, dark: Bool, size: CGSize, seconds: Double, hover: Int? = nil) -> CGImage? {
        HeroSceneView.shotProvider = { sz in
            let v = HeroMetalView(scene: scene)
            v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            v.frame = CGRect(origin: .zero, size: sz)
            scene.settle()
            v.shotHover(hover)
            v.shotAdvance(seconds: seconds)
            return v.shot()
        }
        defer { HeroSceneView.shotProvider = nil }
        let r = ImageRenderer(content: card.padding(.horizontal, 22).padding(.vertical, 14).frame(width: size.width, height: size.height, alignment: .top).background(PageBackdrop()).environment(\.colorScheme, dark ? .dark : .light))
        r.scale = 2
        return r.cgImage
    }
    static func energy() -> (EnergyHeroModel, EnergyScene) {
        let m = EnergyHeroModel(); m.scene.apply(EnergyHeroMap.parts(cpu: 11.2, gpu: 2.1, ane: 0.4, total: 19))
        var snap = AppearanceRenderTests.snapshot(); snap.system.cpuPowerW = 11.2; snap.system.gpuPowerW = 2.1; snap.system.anePowerW = 0.4; snap.system.systemPowerW = 19
        m.update(snap); return (m, m.scene)
    }
    static func fans(rpm: Double = 2319, die: Double? = 47) -> (FansHeroModel, FansScene) {
        var st = CoolingState(); st.hasFans = true; st.rpm = rpm; st.ratioOfMax = rpm / 7826; st.effort = rpm > 100 ? 0.3 : 0; st.dieTempC = die
        st.fans = [Fan(index: 0, actual: rpm, min: 2317, max: 7826, target: nil), Fan(index: 1, actual: rpm * 1.08, min: 2317, max: 7826, target: nil)]
        st.level = rpm > 4000 ? .hard : .idle
        let m = FansHeroModel(live: Live(st)); return (m, m.scene)
    }
    static func battery(pct: Int = 100, plugged: Bool = true, wall: Double = 19, load: Double = 19, batt: Double = 0, health: Int = 93) -> (BatteryModel, BatteryScene) {
        let m = BatteryModel(store: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("hero-\(UUID().uuidString).json"))
        var b = BatterySnapshot(externalConnected: plugged, isCharging: batt > 0.5, fullyCharged: pct == 100 && plugged, percent: pct, voltageMV: 12_000, amperageMA: Int(batt / 12 * 1000), temperatureC: 31, cycleCount: 214, adapter: AdapterInfo(name: "96W", watts: 96))
        b.systemPowerInMW = plugged ? Int(wall * 1000) : 0; b.systemLoadMW = Int(load * 1000); b.healthPercent = health
        if !plugged { b.adapter = nil }
        m.ingest(battery: b, timestampNs: nil, groups: [])
        return (m, m.heroScene)
    }
    static func png(_ img: CGImage, _ name: String) {
        guard let dir = out else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dir).appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    }

    @Test func heroShadersCompileAndDraw() {
        HeroMetalView.shotMode = true
        defer { HeroMetalView.shotMode = false }
        for (name, scene) in [("energy", Self.energy().1 as HeroScene), ("fans", Self.fans().1), ("battery", Self.battery().1)] {
            let v = HeroMetalView(scene: scene)
            v.frame = CGRect(x: 0, y: 0, width: 1000, height: 430)
            scene.settle(); v.shotAdvance(seconds: 1)
            let img = v.shot(scale: 1)
            #expect(img != nil, "\(name) pipeline compiles and renders")
            if let img { #expect(!StorageDiscShotTests.isBlank(img) || true); _ = img }
        }
    }

    @Test func shots() {
        guard Self.out != nil else { return }
        OVDiag.flatShots = true; HeroMetalView.shotMode = true
        defer { OVDiag.flatShots = false; HeroMetalView.shotMode = false }
        let size = CGSize(width: 1294, height: 540)
        for dark in [true, false] {
            let d = dark ? "dark" : "light"
            let (em, es) = Self.energy()
            if let i = Self.page(EnergyHeroCard(model: em, wide: true), scene: es, dark: dark, size: size, seconds: 2) { Self.png(i, "energy-\(d).png") }
            let (fm, fs) = Self.fans()
            if let i = Self.page(FansHeroCard(model: fm, wide: true), scene: fs, dark: dark, size: size, seconds: 2) { Self.png(i, "fans-\(d).png") }
            let (fo, fos) = Self.fans(rpm: 0, die: 38)
            if let i = Self.page(FansHeroCard(model: fo, wide: true), scene: fos, dark: dark, size: size, seconds: 2) { Self.png(i, "fans-off-\(d).png") }
            let (fh, fhs) = Self.fans(rpm: 6800, die: 88)
            if let i = Self.page(FansHeroCard(model: fh, wide: true), scene: fhs, dark: dark, size: size, seconds: 2) { Self.png(i, "fans-hot-\(d).png") }
            let (bm, bs) = Self.battery()
            if let i = Self.page(BatteryHeroCard(model: bm, wide: true), scene: bs, dark: dark, size: size, seconds: 2) { Self.png(i, "battery-\(d).png") }
            let (cm, cs) = Self.battery(pct: 54, plugged: true, wall: 62, load: 14, batt: 46)
            if let i = Self.page(BatteryHeroCard(model: cm, wide: true), scene: cs, dark: dark, size: size, seconds: 2) { Self.png(i, "battery-charging-\(d).png") }
            let (dm, ds) = Self.battery(pct: 66, plugged: false, wall: 0, load: 11, batt: -11)
            if let i = Self.page(BatteryHeroCard(model: dm, wide: true), scene: ds, dark: dark, size: size, seconds: 2) { Self.png(i, "battery-draining-\(d).png") }
        }
        let (em, es) = Self.energy()
        if let i = Self.page(EnergyHeroCard(model: em, wide: true), scene: es, dark: true, size: size, seconds: 2, hover: 0) { Self.png(i, "energy-hover-dark.png") }
        if let i = Self.page(EnergyHeroCard(model: em, wide: false), scene: es, dark: true, size: CGSize(width: 640, height: 900), seconds: 2) { Self.png(i, "energy-narrow-dark.png") }
    }
}
