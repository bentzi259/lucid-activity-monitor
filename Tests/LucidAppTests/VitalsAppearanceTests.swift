import AppKit
import SwiftUI
import Testing
import LucidCore
import LucidDesign
import LucidPanels
@testable import Lucid

/// Holographic vitals on the Overview page in both appearances, offscreen (no window shown). Like the cosmos, the picture is a dark panel
/// inside the page's glass frame, so a light page stays light around it. With LUCID_APPEARANCE_OUT=<dir> the PNGs are saved there.
@MainActor
extension AppearanceRenderTests {
    @Test func vitalsOverviewIsADarkPanelInsideTheAppearanceFrame() async {
        OVDiag.flatShots = true
        defer { OVDiag.flatShots = false }
        var lumas: [Bool: Double] = [:]
        for dark in [false, true] {
            let model = OverviewModel()
            let snap = Self.snapshot()
            model.animates = false
            model.setPicture(.holographicVitals)
            model.ingest(snap)
            model.publish(snap, findings: [])
            let host = NSHostingView(rootView: OverviewPage(model: model))
            host.sizingOptions = []
            let rep = await Self.render(host, size: Self.sizes.overview, dark: dark)
            Self.save(rep, "overview-vitals-\(dark ? "dark" : "light").png")
            lumas[dark] = Self.meanLuma(rep)
        }
        #expect(lumas[false]! > 0.45)
        #expect(lumas[false]! > lumas[true]! + 0.25)
    }
}
