import Testing
import AppKit
import QuartzCore
@testable import Lucid
import LucidCore

/// First-load cost of every page, offscreen (window never ordered front): the page is shown through ContentViewController at the page
/// area of a 1500x950 window, laid out and drawn, then ten sample ticks run. Prints layers (total / CATextLayer), first-build ms and
/// per-tick ms; asserts generous ceilings so a regression (labels or layers rebuilt every layout or tick) fails.
@MainActor
struct PageLoadCostTests {
    static let timeBudgets = ProcessInfo.processInfo.environment["LUCID_PERF_BUDGETS"] == "1"
    static func count(_ l: CALayer, _ total: inout Int, _ text: inout Int) {
        total += 1; if l is CATextLayer { text += 1 }
        for s in l.sublayers ?? [] { count(s, &total, &text) }
    }
    /// Layers by owning view class (debug aid, printed with LUCID_PAGELOAD_BREAKDOWN=1).
    static func breakdown(_ l: CALayer, _ d: inout [String: Int]) {
        let k = (l.delegate as? NSView).map { String(describing: type(of: $0)) } ?? String(describing: type(of: l))
        d[k, default: 0] += 1
        for s in l.sublayers ?? [] { breakdown(s, &d) }
    }
    static func ms(_ f: () -> Void) -> Double { let t = CACurrentMediaTime(); f(); return (CACurrentMediaTime() - t) * 1000 }

    /// Paints the page into a bitmap (what a shown window does each frame), so SwiftUI builds its drawing layers.
    static func paint(_ v: NSView) {
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
    }
    @Test func pagesLoadCheaply() {
        _ = NSApplication.shared
        ProcessTableController.heroFactory = { $0 == .energy ? EnergyTableHero() : MNHeroes.pane($0) ?? APHeroes.pane($0) }
        defer { ProcessTableController.heroFactory = nil }
        let snap = AppearanceRenderTests.snapshot()
        let size = CGSize(width: 1079, height: 905)
        var report = ""
        for kind in ViewKind.allCases {
            // a fresh content pane per page: the first build of that page alone (the shell builds each page once and keeps it)
            let content = ContentViewController(expandAll: false)
            let win = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            content.view.frame = CGRect(origin: .zero, size: size)
            win.contentView = content.view
            content.ingestOverview(snap)
            defer { win.contentView = nil }
            var fp = [0.0, 0]
            let first = Self.ms {
                fp[0] = Self.ms { content.show(kind, latest: snap) }
                fp[1] = Self.ms { content.updateOverview(snapshot: snap, findings: []) }
                for _ in 0..<3 { content.view.layoutSubtreeIfNeeded(); win.displayIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
            }
            report += String(format: "  first parts: show %.0f ms, updateOverview %.0f ms\n", fp[0], fp[1])
            var t0 = 0, x0 = 0; Self.count(content.view.layer!, &t0, &x0)
            var tick: [Double] = [], parts = [0.0, 0, 0, 0]
            for _ in 0..<10 {
                tick.append(Self.ms {
                    parts[0] += Self.ms { content.ingestOverview(snap); content.updateOverview(snapshot: snap, findings: []) }
                    parts[1] += Self.ms { content.currentTable?.apply(snap) }
                    parts[2] += Self.ms { content.view.layoutSubtreeIfNeeded(); win.displayIfNeeded() }
                    parts[3] += Self.ms { RunLoop.current.run(until: Date().addingTimeInterval(0.001)) }
                })
            }
            if ProcessInfo.processInfo.environment["LUCID_PAGELOAD_BREAKDOWN"] == "1" {
                var d: [String: Int] = [:]; Self.breakdown(content.view.layer!, &d)
                print("BREAKDOWN \(kind.rawValue): " + d.sorted { $0.value > $1.value }.prefix(8).map { "\($0.key)=\($0.value)" }.joined(separator: ", "))
            }
            var t1 = 0, x1 = 0; Self.count(content.view.layer!, &t1, &x1)
            report += "  tick parts (ms/tick) ingest+overview \(Int(parts[0] / 10)), table.apply \(Int(parts[1] / 10)), layout+display \(Int(parts[2] / 10)), runloop \(Int(parts[3] / 10))\n"
            let avg = tick.reduce(0, +) / Double(tick.count)
            report += String(format: "PAGELOAD %@ layers %d text %d -> after ticks %d/%d first %.0f ms tick avg %.1f max %.1f\n", kind.rawValue, t0, x0, t1, x1, first, avg, tick.max() ?? 0)
            #expect(t0 <= 3000, "\(kind): \(t0) layers on first build")
            // Wall-clock budgets depend on the machine (a CI VM, an 8 GB Mac), so they only run when asked: LUCID_PERF_BUDGETS=1.
            if Self.timeBudgets {
                #expect(first < 3000, "\(kind): first build \(first) ms")
                // the Overview's debug picture is heavy; every other page ticks in a couple of ms (the Network page read CoreWLAN each tick: 11 ms)
                #expect(avg < (kind == .overview ? 400 : 40), "\(kind): \(avg) ms per tick")
            }
            #expect(t1 <= t0 + 40, "\(kind): layers keep growing per tick (\(t0) -> \(t1))")
        }
        print(report)
    }
}
