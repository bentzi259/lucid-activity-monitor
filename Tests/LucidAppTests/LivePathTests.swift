import Testing
import AppKit
import LucidCore
@testable import Lucid

/// Bugs a live window showed and the offscreen renders did not: data that only reached the hero while another page was on screen.
@MainActor
struct LivePathTests {
    private func snap(loads: [Double]) -> Snapshot {
        var s = AppearanceRenderTests.snapshot()
        s.system.coreLoads = loads
        s.system.cpuCoresUsed = loads.reduce(0, +)
        return s
    }

    @Test func cpuPageGetsLiveCoresThroughTheShell() {
        let shell = ShellController(expandAll: false, series: nil)
        shell.apply(snap(loads: [Double](repeating: 0, count: 18)))
        shell.sidebar(didSelect: .cpu)
        let hot = [Double](repeating: 0.5, count: 18)
        for _ in 0..<3 { shell.apply(snap(loads: hot)) }
        let m = shell.overviewModel
        #expect(m.live.coreLoads.value == hot)
        #expect(m.live.coresUsed.value == 9)
    }

    @Test func energyHeroSeesChipWattsOnlyIfThePageAsksForThem() {
        #expect(PageDemand.sources(for: .energy).contains(.power))
        #expect(PageDemand.sources(for: .overview).contains(.power))
        #expect(PageDemand.sources(for: .gpu).contains(.power))
        #expect(!PageDemand.sources(for: .memory).contains(.power))
        #expect(!PageDemand.sources(for: .energy).contains(.hid))
        let h = EnergyTableHero()
        var s = AppearanceRenderTests.snapshot()
        s.system.cpuPowerW = 6.5; s.system.gpuPowerW = 1.2; s.system.anePowerW = 0; s.system.systemPowerW = 21.3
        h.update(s)
        #expect(h.model.parts?.cpu == 6.5 && h.model.parts?.gpu == 1.2)
    }
}
