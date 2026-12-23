import Testing
import AppKit
import SwiftUI
@testable import Lucid
import LucidCore

/// Every hero page still builds its hero view after the merge of the five hero lines (offscreen, no window).
@MainActor
struct AllHeroPagesTests {
    private func lay(_ v: NSView) { v.frame = NSRect(x: 0, y: 0, width: 900, height: 700); v.layoutSubtreeIfNeeded() }

    @Test func tableHeroesConstruct() {
        let kinds: [ViewKind] = [.energy, .memory, .network]
        for k in kinds {
            let h = ProcessTableController.heroFactory?(k) ?? (k == .energy ? EnergyTableHero() : MNHeroes.pane(k))
            #expect(h != nil, "\(k)")
            if let h { _ = h.layout(wide: true, sceneHeight: 300); lay(h.view); #expect(h.view.frame.width == 900) }
        }
        #expect(MNHeroes.pane(.apps) == nil)
    }

    @Test func pageHeroesConstruct() {
        let model = OverviewModel(); model.animates = false
        for v: NSView in [
            HeroMetalSurface(frame: .zero),
            CPUPageController(model: model, table: ProcessTableController(kind: .cpu, expandAll: false)).view,
            GPUPageController(model: model).view,
            NSHostingView(rootView: FansHeroCard(model: FansHeroModel(live: model.live.cooling), wide: true, height: 300)),
            NSHostingView(rootView: BatteryHeroCard(model: BatteryModel(store: FileManager.default.temporaryDirectory.appendingPathComponent("allhero-\(UUID().uuidString)")), wide: true, height: 300)),
        ] { lay(v); #expect(v.frame.width == 900) }
    }
}
