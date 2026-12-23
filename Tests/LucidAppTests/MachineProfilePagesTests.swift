import Testing
import AppKit
import SwiftUI
@testable import Lucid
import LucidCore

/// Each LUCID_MACHINE profile through the app's own mapping code: topology, die layout, hidden pages, the first-launch notice.
@MainActor
struct MachineProfilePagesTests {
    @Test(arguments: MachineProfile.all)
    func topologyAndDieLayoutFollowTheProfile(p: MachineProfile) {
        let topo = CPUTopology.parse(get: { MachineInfo.sysctl($0, profile: p) }, fallbackCores: p.totalCores)
        #expect(topo.brand == p.chip)
        #expect(topo.totalCores == p.totalCores)
        if p.levels.isEmpty { #expect(topo.levels.map(\.name) == ["Cores"]) } else { #expect(topo.levels.map(\.name) == p.levels.map(\.name)) }
        let layout = CPULayout.make(topo)
        #expect(layout.cores.count == p.totalCores && !layout.clusters.isEmpty)
        // every core maps to a distinct host core inside the reshaped load list
        let hosts = layout.cores.map(\.host)
        #expect(Set(hosts).count == hosts.count && hosts.allSatisfy { $0 >= 0 && $0 < p.totalCores })
        #expect(layout.cores.allSatisfy { $0.cluster < layout.clusters.count })
    }

    @Test(arguments: MachineProfile.all)
    func hiddenPagesFollowBatteryAndFans(p: MachineProfile) {
        let caps = Capabilities.current(profile: p)
        let hidden = Set(ViewKind.allCases.filter { !$0.isAvailable(hasBattery: caps.batteryPresent, hasFans: caps.fanCount > 0) }.map(\.rawValue))
        #expect(hidden == Set(caps.hiddenPages))
        if !p.hasBattery { #expect(hidden.contains("battery")) }
        if p.fanCount == 0 { #expect(hidden.contains("fans")) }
        #expect(ViewKind.cpu.isAvailable(hasBattery: false, hasFans: false) && ViewKind.overview.isAvailable(hasBattery: false, hasFans: false))
    }

    @Test func launchNoticeOnlyWhereSensorsCannotWork() {
        func caps(_ p: MachineProfile) -> Capabilities {
            var c = Capabilities.current(profile: p)
            // fixture: what a real chip of that profile would report
            if p.hasEnergyModel { c.powerChannelsUsed = Capabilities.appReadsChannels }
            if p.hasDieTemperature { c.dieTemperatureSensors = ["PMU tdie1"] }
            c.smcAvailable = p.hasSMC
            return c
        }
        for p in MachineProfile.all where p.name != "nosensors" { #expect(LaunchCheck.message(for: caps(p), appleSilicon: true) == nil, "\(p.name)") }
        #expect(LaunchCheck.message(for: caps(.nosensors), appleSilicon: true)?.contains("virtual machine") == true)
        #expect(LaunchCheck.message(for: caps(.air), appleSilicon: false)?.contains("Apple silicon") == true)
    }

    @Test func plistIsArm64OnlyAndMacOS26() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Info.plist")
        let d = try #require(NSDictionary(contentsOf: url) as? [String: Any])
        #expect(d["LSArchitecturePriority"] as? [String] == ["arm64"])
        #expect(d["LSMinimumSystemVersion"] as? String == "26.0")
    }
}

// Fixes found by running every profile at the minimum window size.
@MainActor
final class StubFillHero: TableHero {
    let view = NSView()
    func update(_ snap: Snapshot) {}
    func layout(wide: Bool, sceneHeight: CGFloat) -> CGFloat { 0 }
    var fillsPage: Bool { true }
}
@MainActor
final class StubEnergyHero: TableHero {
    let view = NSView()
    func update(_ snap: Snapshot) {}
    func layout(wide: Bool, sceneHeight: CGFloat) -> CGFloat { sceneHeight + 64 }
}

@MainActor
struct MinimumWindowLayoutTests {
    private func container(_ hero: TableHero, height: CGFloat) -> TableContainerView {
        let c = TableContainerView(strip: nil, card: nil, scroll: NSScrollView())
        c.setHero(hero)
        c.frame = NSRect(x: 0, y: 0, width: 740, height: height)
        c.layoutSubtreeIfNeeded()
        return c
    }

    @Test(arguments: [430.0, 488, 600, 820, 1100])
    func aPageHeroNeverCoversTheTable(height: CGFloat) {
        let hero = StubFillHero()
        let c = container(hero, height: height)
        #expect(hero.view.frame.maxY <= c.scroll.frame.minY + 0.5, "height \(height)")
        if height >= 488 { #expect(c.scroll.frame.height >= TableContainerView.minTableHeight - 0.5, "height \(height)") }
    }

    @Test(arguments: [430.0, 488, 600, 820])
    func aTopHeroGivesWayBeforeTheTableDisappears(height: CGFloat) {
        let hero = StubEnergyHero()
        let c = container(hero, height: height)
        #expect(hero.view.frame.maxY <= c.scroll.frame.minY + 0.5)
        if height >= 488 { #expect(c.scroll.frame.height >= TableContainerView.minTableHeight - 0.5, "height \(height)") }
    }

    @Test(arguments: [300.0, 330, 360, 540, 820])
    func aNarrowHeroCardFitsItsHost(height: CGFloat) {
        // the real Processes hero at the main column's width in a minimum-size window (narrow branch)
        let hero = APRootPane()
        let c = container(hero, height: height)
        let host = hero.view.frame.height
        if host >= 270 { #expect(HeroMetrics.fillBody(wide: false, hostHeight: host) + HeroMetrics.narrowOverhead <= host + 0.5, "host \(host)") }
        #expect(hero.view.frame.maxY <= c.scroll.frame.minY + 0.5)
    }

    @Test func fillBodyFollowsTheHostDownToItsFloor() {
        #expect(HeroMetrics.fillBody(wide: true, hostHeight: HeroMetrics.minFillHost) == HeroMetrics.minFillHost - HeroMetrics.chrome)
        #expect(HeroMetrics.fillBody(wide: true, hostHeight: 100) == HeroMetrics.minFillHost - HeroMetrics.chrome)
        #expect(HeroMetrics.fillBody(wide: true, hostHeight: 400) == 400 - HeroMetrics.chrome - 4)
        #expect(HeroMetrics.fillBody(wide: true, hostHeight: 2000) == 620 - HeroMetrics.chrome)
    }

    @Test func manyClustersGetShortHeaderNames() {
        #expect(CPUClusterHeader.shortName("Performance C") == "Perf C")
        #expect(CPUClusterHeader.shortName("Efficiency A") == "Eff A")
        #expect(CPUClusterHeader.shortName("Super") == "Super")
        #expect(CPUClusterHeader.initials("Performance C") == "P C")
        #expect(CPUClusterHeader.initials("Efficiency") == "E")
    }

    @Test func unknownCoreCountFallsBackToTheProfileNotTheRealMac() {
        // a Mac that reports no perflevels: one "Cores" cluster of the logical CPU count the sysctl layer gives
        let p = MachineProfile.nosensors
        let topo = CPUTopology.parse(get: { MachineInfo.sysctl($0, profile: p) }, fallbackCores: Int(MachineInfo.sysctl("hw.logicalcpu", profile: p) ?? "") ?? -1)
        #expect(topo.totalCores == p.plainCores)
    }

    @Test func memoryHeroNamesTheProfileChip() {
        #expect(VMReader.chip == (MachineInfo.sysctl("machdep.cpu.brand_string") ?? ""))
    }

    @Test(arguments: [CGSize(width: 700, height: 395), CGSize(width: 1100, height: 433), CGSize(width: 1900, height: 433), CGSize(width: 2000, height: 300), CGSize(width: 400, height: 500)])
    func clusterHeadersStayInsideTheScene(size: CGSize) {
        let (R, centre) = CPUGeometry.disc(size)
        let top = CPUGeometry.project([0, CPULayout.labelY, CPULayout.headerZ], centre: centre, R: Double(R))
        #expect(top.y >= CPUGeometry.headerRoom - 0.5 || R <= 40.5, "\(size)")
        #expect(R <= size.height * 1.6 + 0.01 && R <= size.width * 0.74 + 0.01 || R == 40)
    }

    @Test func theNarrowEnergyCardIsNoTallerThanItsLayoutSays() {
        let hero = EnergyTableHero()
        var snap = AppearanceRenderTests.snapshot()   // with data: the verdict line under the legend exists
        snap.system.cpuPowerW = 11.2; snap.system.gpuPowerW = 2.1; snap.system.anePowerW = 0.4; snap.system.systemPowerW = 19
        hero.update(snap)
        let total = hero.layout(wide: false, sceneHeight: 120)
        let host = NSHostingController(rootView: EnergyHeroCard(model: hero.model, wide: false, height: 120))
        let fit = host.sizeThatFits(in: CGSize(width: 700, height: 5000))   // the card at the page's width, as tall as it wants
        #expect(fit.height <= total + 1)
    }
}
