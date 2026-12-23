import AppKit
import SwiftUI
import Testing
import LucidCore
import LucidDesign
@testable import LucidInsight
import LucidPanels
@testable import Lucid

/// Drives controls in-process (never shown on screen).
@MainActor
struct ControlTests {
    static func all(_ v: NSView, _ out: inout [NSView]) { out.append(v); for s in v.subviews { all(s, &out) } }

    @Test func usingMostMemoryTabShowsRows() async throws {
        OVDiag.flatShots = true
        defer { OVDiag.flatShots = false }
        let model = OverviewModel()
        let snap = AppearanceRenderTests.snapshot()
        model.animates = false
        model.ingest(snap); model.publish(snap, findings: [])
        #expect(!model.rowsMemory.isEmpty)
        let host = NSHostingView(rootView: OverviewPage(model: model))
        host.sizingOptions = []
        let size = AppearanceRenderTests.sizes.overview
        let win = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        host.frame = CGRect(origin: .zero, size: size)
        win.contentView = host
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(120)) }
        var views: [NSView] = []; Self.all(host, &views)
        let segs = views.compactMap { $0 as? NSSegmentedControl }
        let seg = try #require(segs.first { $0.segmentCount == 4 })
        seg.selectedSegment = 1
        _ = seg.sendAction(seg.action, to: seg.target)
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(150)) }
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = URL(fileURLWithPath: NSTemporaryDirectory() + "lucid-test-mem-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: png) }
        try rep.representation(using: .png, properties: [:])!.write(to: png)
        win.contentView = nil
    }

    @Test func appsPageDisclosureClickExpands() async throws {
        let c = ProcessTableController(kind: .apps, expandAll: false)
        let size = CGSize(width: 1100, height: 800)
        let win = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let root = c.root
        root.frame = CGRect(origin: .zero, size: size)
        win.contentView = root
        c.apply(AppearanceRenderTests.snapshot())
        for _ in 0..<4 { root.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(120)) }
        let o = c.outline
        let r = o.frameOfOutlineCell(atRow: 0)
        let pt = o.convert(NSPoint(x: r.midX, y: r.midY), to: nil)
        let top = win.contentView!.superview!
        let hit = top.hitTest(top.convert(pt, from: nil))
        var chain: [String] = []; var hv = hit; while let h = hv { chain.append(String(describing: type(of: h))); hv = h.superview }
        #expect(chain.first == "NSButton", "disclosure triangle is hit: \(chain)")
        func ev(_ t: NSEvent.EventType) -> NSEvent { NSEvent.mouseEvent(with: t, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
        let before = o.numberOfRows
        // route like the window would: hit view receives mouseDown (blocks in tracking loop, so post up first)
        _ = ev
        (hit as? NSButton)?.performClick(nil)
        #expect(o.numberOfRows > before)
        // later samples with a different order must keep it open
        let opened = o.numberOfRows
        for i in 0..<4 {
            var sn = AppearanceRenderTests.snapshot()
            sn.timestampNs = UInt64(2 + i)
            for k in sn.groups.indices { sn.groups[k].cpuCores = (sn.groups[k].cpuCores ?? 0) + Double((k * 7 + i * 3) % 5) }
            c.apply(sn)
            try? await Task.sleep(for: .milliseconds(200))
        }
        #expect(o.numberOfRows == opened)
        win.contentView = nil
    }

    @MainActor final class Spy: PanelsDelegate {
        var selected: [String] = []
        func panels(select id: String) { selected.append(id) }
        func panelsDidRunAction(_ result: ActionResult) {}
    }

    /// The "Show <app>" links of the Apps diagnosis card must reach the shell (its delegate was never set).
    @Test func appsCardShowLinkSelectsApp() async throws {
        let spy = Spy()
        let content = ContentViewController(expandAll: false)
        content.overviewDelegate = spy
        let table = content.table(for: .apps)
        let size = CGSize(width: 1100, height: 800)
        let win = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        let root = table.root
        root.frame = CGRect(origin: .zero, size: size)
        win.contentView = root
        table.apply(AppearanceRenderTests.snapshot())
        let f = Finding(id: "cpu-hog:xcode", severity: .warning, title: "Xcode is busy", detail: "Xcode uses 2.4 cores.", advice: ["Quit it."], relatedIDs: ["xcode"])
        table.setDiagnosis(findings: [f], visible: true)
        for _ in 0..<4 { root.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(100)) }
        let card = try #require(table.card)
        var views: [NSView] = []; Self.all(card, &views)
        let link = try #require(views.first { String(describing: type(of: $0)) == "LinkLabel" })
        let pt = link.convert(NSPoint(x: link.bounds.midX, y: link.bounds.midY), to: nil)
        let top = win.contentView!.superview!
        let hit = top.hitTest(top.convert(pt, from: nil))
        #expect(hit === link)
        let e = NSEvent.mouseEvent(with: .leftMouseDown, location: pt, modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        hit?.mouseDown(with: e)
        #expect(spy.selected == ["xcode"])
        win.contentView = nil
    }
}
