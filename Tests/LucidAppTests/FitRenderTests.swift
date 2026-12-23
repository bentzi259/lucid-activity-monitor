import AppKit
import SwiftUI
import Testing
import LucidCore
import LucidDesign
import LucidCosmos
import LucidInstruments
import LucidVitals
@testable import Lucid

/// How the three Overview pictures sit on real screens, offscreen only (windows are never ordered front).
/// With LUCID_FIT_OUT=<dir> the full page and each picture are saved at the real sizes of the app window (content area = window minus
/// the sidebar and toolbar): 1512x894, 1280x800 and 1920x1080. Without it the render tests only check the card shape.
@MainActor
struct FitRenderTests {
    /// Page content area of a window of the given size (sidebar about 218 pt wide, title/toolbar about 64 pt).
    static let windows: [(name: String, size: CGSize)] = [
        ("1512x894", CGSize(width: 1512 - 218, height: 894 - 64)),
        ("1280x800", CGSize(width: 1280 - 218, height: 800 - 64)),
        ("1920x1080", CGSize(width: 1920 - 218, height: 1080 - 64)),
    ]
    static let pictures: [(OverviewPicture, String)] = [(.neuralCosmos, "cosmos"), (.glassInstruments, "instruments"), (.holographicVitals, "vitals")]

    static var out: String? { ProcessInfo.processInfo.environment["LUCID_FIT_OUT"] }

    static func model(_ pic: OverviewPicture) -> OverviewModel {
        let model = OverviewModel()
        let snap = AppearanceRenderTests.snapshot()
        model.animates = false
        model.setPicture(pic)
        model.ingest(snap)
        model.publish(snap, findings: [])
        return model
    }

    static func write(_ rep: NSBitmapImageRep, _ name: String) {
        guard let dir = out else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if let d = rep.representation(using: .png, properties: [:]) { try? d.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name)) }
    }

    @Test func pictureCardHasAGoodShapeAtEveryWindowSize() {
        for (_, size) in Self.windows {
            let w = size.width
            let col = w >= 1150 ? w - 44 - 372 - 14 : w - 44
            let (lo, hi): (CGFloat, CGFloat) = w >= 1150 ? (430, 720) : (w >= 700 ? (380, 640) : (240, 440))
            let h = OverviewPage.pictureHeight(forWidth: col, min: lo, max: hi)
            #expect(h >= lo && h <= hi)
            let ratio = col / h
            #expect(ratio >= 1.3 && ratio <= 2.1, "card \(col) x \(h) is \(ratio):1")
            #expect(h <= size.height, "the card is taller than the window")
        }
    }

    @Test func rendersFullPageAndEachPictureAtRealSizes() async {
        guard Self.out != nil else { return }
        OVDiag.flatShots = true
        defer { OVDiag.flatShots = false }
        for (pic, tag) in Self.pictures {
            for (wname, size) in Self.windows {
                let model = Self.model(pic)
                let host = NSHostingView(rootView: OverviewPage(model: model))
                host.sizingOptions = []
                let rep = await AppearanceRenderTests.render(host, size: size, dark: true)
                Self.write(rep, "page-\(tag)-\(wname).png")
            }
            // the picture alone at about the size of its card in the 1512x894 window, and at 1150x650 (the cost harness size)
            let model = Self.model(pic)
            for (w, h) in [(854.0, 520.0), (1150.0, 650.0)] {
                let view: NSView
                switch pic {
                case .neuralCosmos: view = model.cosmos
                case .glassInstruments: view = model.instruments
                default: view = model.vitals
                }
                view.removeFromSuperview()
                let rep = await AppearanceRenderTests.render(view, size: CGSize(width: w, height: h), dark: true)
                Self.write(rep, "picture-\(tag)-\(Int(w))x\(Int(h)).png")
            }
        }
    }
}
