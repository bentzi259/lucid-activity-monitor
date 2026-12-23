import AppKit
import SwiftUI
import Testing
import LucidCore
import LucidDesign
@testable import LucidInsight
@testable import Lucid

/// Offscreen renders of the Storage page and the Overview storage card, in both appearances, page size and narrow.
/// No window is ever shown. Space, layout, folder sizes, SSD page and snapshots are read from the Mac that runs the test
/// (the same readers the page uses); the graphs are filled with a made-up shape because a test run has no 10 minutes of history.
/// With LUCID_APPEARANCE_OUT=<dir> the PNGs are saved there.
@MainActor
struct StorageRenderTests {
    /// With LUCID_APPEARANCE_OUT set (shots) the real readers run (about 25 s of folder measuring); otherwise fixed numbers from the dev Mac.
    static let machine: StorageModel = {
        let m = StorageModel()
        if ProcessInfo.processInfo.environment["LUCID_APPEARANCE_OUT"] != nil { m.seedFromMachine(folderCap: 20); return m }
        func it(_ id: String, _ kib: UInt64, partial: Bool = false) -> StorageItem { StorageItem(id: id, title: id, path: "/x/" + id, measure: .size(kib * 1024, partial: partial)) }
        m.seed(space: StorageSpace(total: 1_995_165_736_960, free: 1_496_363_565_056, freeWithPurgeable: 1_547_287_423_167),
               layout: APFSLayout(container: "disk3", capacity: 1_995_165_736_960, free: 1_496_500_588_544, volumes: [
                .init(name: "Macintosh HD", roles: ["System"], inUse: 20_529_508_352), .init(name: "Data", roles: ["Data"], inUse: 441_817_628_672),
                .init(name: "VM", roles: ["VM"], inUse: 10_737_446_912)]),
               items: [it("docker", 63_487_076), it("downloads", 18_226_496), it("caches", 12_186_252, partial: true), it("npm", 2_740_832), it("apps", 19_267_356),
                       StorageItem(id: "trash", title: "Trash", path: "/x/t", measure: .denied)],
               snapshots: LocalSnapshots(system: 3), ssd: nil, others: [], swapUsedMiB: 0, swapTotalMiB: 0, measuredAt: nil)
        return m
    }()
    static func model() -> StorageModel {
        let m = StorageModel()
        let k = machine
        m.seed(space: k.space, layout: k.layout, items: k.items, snapshots: k.snapshots, ssd: k.ssd, others: k.others, swapUsedMiB: 0, swapTotalMiB: 0, measuredAt: nil)
        m.seed(space: m.space, layout: m.layout, items: m.items, snapshots: m.snapshots, ssd: m.ssd, others: m.others, swapUsedMiB: 8922.6, swapTotalMiB: 10240,
               measuredAt: Date().addingTimeInterval(-190))
        let rd = (0..<300).map { i in 3e6 + 2.5e7 * max(0, sin(Double(i) / 9)) + (i % 37 == 0 ? 9e7 : 0) }
        let wr = (0..<300).map { i in 1.2e6 + 9e6 * max(0, sin(Double(i) / 14 + 1)) + (i % 61 == 0 ? 6e7 : 0) }
        m.live.readHist.set(rd); m.live.writeHist.set(wr)
        m.live.rate.set(DiskRate(read: 14_300_000, write: 2_900_000))
        let top = [("Docker", 5.1e6), ("Xcode", 3.2e6), ("Google Chrome", 1.4e6), ("Code", 8.2e5), ("Slack", 2.4e5)].enumerated().map {
            DiskUser(id: "u\($0.offset)", name: $0.element.0, bundlePath: "/Applications/\($0.element.0).app", bytesPerSec: $0.element.1)
        }
        m.seedTop(top)
        return m
    }

    @Test func storagePageRendersInBothAppearances() async {
        OVDiag.flatShots = true
        defer { OVDiag.flatShots = false }
        let m = Self.model()
        let table = ProcessTableController(kind: .disk, expandAll: false)
        table.apply(AppearanceRenderTests.snapshot())
        var lumas: [Bool: Double] = [:]
        for dark in [false, true] {
            for (name, size) in [("page", CGSize(width: 1320, height: 1500)), ("narrow", CGSize(width: 700, height: 2300))] {
                let host = NSHostingView(rootView: StoragePage(model: m, table: table))
                host.sizingOptions = []
                let rep = await AppearanceRenderTests.render(host, size: size, dark: dark)
                AppearanceRenderTests.save(rep, "storage-\(name)-\(dark ? "dark" : "light").png")
                if name == "page" { lumas[dark] = AppearanceRenderTests.meanLuma(rep)
                    #expect(table.outline.numberOfRows > 0 && table.root.scroll.frame.height > 300)   // the embedded table is filled and sized (its rows are Core Animation; cacheDisplay leaves them blank)
                }
            }
        }
        #expect(lumas[false]! > lumas[true]! + 0.3)
        #expect(lumas[true]! < 0.3)
    }

    @Test func overviewShowsTheStorageCard() async {
        OVDiag.flatShots = true
        defer { OVDiag.flatShots = false }
        let m = Self.model()
        // the Overview reads the shared model
        let s = StorageModel.shared
        s.seed(space: m.space, layout: m.layout, items: m.items, snapshots: m.snapshots, ssd: m.ssd, others: m.others, swapUsedMiB: 0, swapTotalMiB: 0, measuredAt: nil)
        s.live.rate.set(m.live.rate.value); s.seedTop(m.live.top.value); s.live.readHist.set(m.live.readHist.value); s.live.writeHist.set(m.live.writeHist.value)
        defer { s.seed(space: nil, layout: nil, items: [], snapshots: nil, ssd: nil, others: [], swapUsedMiB: 0, swapTotalMiB: 0, measuredAt: nil); s.live.rate.set(nil); s.live.top.set([]) }
        for dark in [false, true] {
            for (name, size) in [("overview", CGSize(width: 1320, height: 1100)), ("overview-narrow", CGSize(width: 900, height: 1700))] {
                let model = OverviewModel()      // one model and host per shot: a host moved to a second window stays blank
                let snap = AppearanceRenderTests.snapshot()
                model.animates = false
                model.ingest(snap); model.publish(snap, findings: [])
                let host = NSHostingView(rootView: OverviewPage(model: model))
                host.sizingOptions = []
                let rep = await AppearanceRenderTests.render(host, size: size, dark: dark)
                AppearanceRenderTests.save(rep, "storage-\(name)-\(dark ? "dark" : "light").png")
            }
            let card = NSHostingView(rootView: ZStack { PageBackdrop(); StorageCard(model: s).frame(width: 372, height: 250) }.frame(width: 420, height: 300))
            card.sizingOptions = []
            let rep = await AppearanceRenderTests.render(card, size: CGSize(width: 420, height: 300), dark: dark)
            AppearanceRenderTests.save(rep, "storage-card-\(dark ? "dark" : "light").png")
        }
    }
}
