import AppKit
import SwiftUI
import Testing
import LucidCore
import LucidDesign
import LucidInsight
import LucidPanels
@testable import Lucid

/// Offscreen renders of the GPU page and the Overview with a GPU fixture (idle / busy). No window is ever shown. With LUCID_GPU_OUT=<dir>
/// the PNGs are saved there. Cards are flat (Liquid Glass does not render offscreen).
@MainActor
struct GPURenderTests {
    static var out: String? { ProcessInfo.processInfo.environment["LUCID_GPU_OUT"] }
    static let states: [(name: String, busy: Double)] = [("idle", 3), ("busy", 62), ("heavy", 91)]

    static func model(busy: Double, picture: OverviewPicture = .neuralCosmos, history: Bool = true) -> OverviewModel {
        let model = OverviewModel()
        model.animates = false
        model.setPicture(picture)
        // ten minutes of history: a calm start, a climb to the shown level
        let steps = 150
        for i in 0..<steps {
            var s = AppearanceRenderTests.snapshot()
            let f = Double(i) / Double(steps - 1)
            let wave = 0.5 + 0.5 * sin(Double(i) / 9)
            let b = i == steps - 1 ? busy : max(1, (busy * f * (0.55 + 0.45 * wave)))
            GPUFixture.apply(&s, busy: b)
            s.timestampNs = UInt64(i + 1) * 2_000_000_000
            model.ingest(s)
            if i == steps - 1 { model.publish(s, findings: []) }
        }
        return model
    }

    static func save(_ rep: NSBitmapImageRep, _ name: String) {
        guard let dir = out else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if let d = rep.representation(using: .png, properties: [:]) { try? d.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name)) }
    }

    @Test func pageRenders() async {
        OVDiag.flatShots = true
        defer { OVDiag.flatShots = false }
        let sizes: [(String, CGSize)] = [("page", CGSize(width: 1294, height: 830)), ("narrow", CGSize(width: 854, height: 520)), ("wide", CGSize(width: 1702, height: 1016))].reversed()
        let only = ProcessInfo.processInfo.environment["LUCID_GPU_SIZE"]   // one size per process: a long run of hosted views goes blank after about a dozen
        for (sn, size) in sizes where only == nil || only == sn {
            for (name, busy) in Self.states {
                if Self.out == nil && !(sn == "page" && name == "busy") { continue }
                for dark in [false, true] {
                    let m = Self.model(busy: busy)
                    let host = NSHostingView(rootView: GPUPage(model: m))
                    host.sizingOptions = []
                    let rep = await AppearanceRenderTests.render(host, size: size, dark: dark)
                    Self.save(rep, "gpu-page-\(sn)-\(name)-\(dark ? "dark" : "light").png")
                    if sn == "page" && name == "busy" { #expect(AppearanceRenderTests.meanLuma(rep) > (dark ? 0.0 : 0.3)) }
                }
            }
        }
    }

    @Test func overviewRenders() async {
        guard Self.out != nil else { return }
        OVDiag.flatShots = true
        defer { OVDiag.flatShots = false }
        for (pic, pname) in FitRenderTests.pictures {
            for (name, busy) in Self.states where name != "heavy" {
                let m = Self.model(busy: busy, picture: pic)
                let host = NSHostingView(rootView: OverviewPage(model: m))
                host.sizingOptions = []
                let rep = await AppearanceRenderTests.render(host, size: CGSize(width: 1294, height: 1500), dark: true)
                Self.save(rep, "gpu-overview-\(pname)-\(name).png")
            }
        }
    }
}
