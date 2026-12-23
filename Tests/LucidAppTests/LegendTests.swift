import AppKit
import Testing
import LucidCosmos
import LucidInstruments
import LucidVitals

/// The "How to read it" panel of each picture starts closed (even on a big panel), opens with the ? button, closes with it or Escape,
/// and the choice is kept for the session only (nothing is saved).
@MainActor
struct LegendTests {
    @Test func legendStartsClosedAndEscapeClosesIt() {
        let big = CGRect(x: 0, y: 0, width: 1294, height: 830)
        let c = CosmosPanelView(frame: big), i = InstrumentsPanelView(frame: big), v = VitalsPanelView(frame: big)
        #expect(!c.ui.legendOn && !i.ui.legendOn && !v.ui.legendOn)
        c.ui.toggleLegend(); i.ui.toggleLegend(); v.ui.toggleLegend()
        #expect(c.ui.legendOn && i.ui.legendOn && v.ui.legendOn)
        #expect(CosmosUIModel().legendOn)                       // kept for the session
        c.cancelOperation(nil); i.cancelOperation(nil); v.cancelOperation(nil)
        #expect(!c.ui.legendOn && !i.ui.legendOn && !v.ui.legendOn)
        c.ui.toggleLegend(); c.ui.toggleLegend()
        #expect(!c.ui.legendOn)
        #expect(UserDefaults.standard.object(forKey: "cosmosLegend") == nil)
        #expect(!CosmosUIModel().legendOn && !InstrumentsUIModel().legendOn && !VitalsUIModel().legendOn)
    }
}
