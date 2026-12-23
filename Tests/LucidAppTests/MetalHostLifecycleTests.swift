import AppKit
import QuartzCore
import Testing
import LucidDesign
@testable import Lucid

/// Switching pages moves hero views in and out of the window. Each move used to add one more occlusion observer that was never removed,
/// so one occlusion change ran the visibility logic N times. The host now keeps exactly one token per kind.
@MainActor
struct MetalHostLifecycleTests {
    /// A host with no GPU: only the lifecycle is under test.
    final class Probe: MetalHostView {
        var built = 0
        var have = false
        override var hasRenderer: Bool { have }
        override func buildRenderer() { built += 1 }
    }

    private func window() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        w.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        return w
    }

    @Test func pageSwitchesLeaveAConstantObserverCount() {
        let w = window()
        let probe = Probe(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        w.contentView?.addSubview(probe)
        let attached = probe.observerCount
        #expect(attached == 2, "one motion token and one occlusion token")
        for _ in 0..<20 {
            probe.removeFromSuperview()
            w.contentView?.addSubview(probe)
        }
        #expect(probe.observerCount == attached)
    }

    @Test func oneOcclusionChangeRunsTheVisibilityLogicOnce() {
        let w = window()
        let probe = Probe(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        w.contentView?.addSubview(probe)
        for _ in 0..<20 { probe.removeFromSuperview(); w.contentView?.addSubview(probe) }
        let passes = probe.visibilityPasses
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: w)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        #expect(probe.visibilityPasses == passes + 1)
    }

    @Test func aBagRemovesItsObserversWhenItIsFreed() {
        let name = Notification.Name("MetalHostLifecycleTests.ping")
        final class Counter: @unchecked Sendable { var n = 0 }
        let c = Counter()
        var bag: ObserverBag? = ObserverBag()
        bag?.set("a", name: name) { _ in c.n += 1 }
        bag?.set("a", name: name) { _ in c.n += 1 }     // same slot: replaces, never stacks
        #expect(bag?.count == 1)
        NotificationCenter.default.post(name: name, object: nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        #expect(c.n == 1)
        bag = nil
        NotificationCenter.default.post(name: name, object: nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        #expect(c.n == 1)
    }

    @Test func aMovedOrFreedOverviewHostKeepsItsTokens() {
        let c = OverviewHostController()
        _ = c.view
        let n = c.observerCount
        #expect(n == 2)
        let w = window()
        w.contentView?.addSubview(c.view)
        for _ in 0..<20 { c.viewDidAppear() }
        c.viewDidAppear()
        #expect(c.observerCount == n + 1)
    }

    @Test func historyKeepsTheNewestHundredPlaces() {
        var h = NavHistory()
        for i in 0..<250 { h.push(NavState(kind: .cpu, selectedID: "p\(i)")) }
        #expect(h.entries.count == NavHistory.limit)
        #expect(h.current?.selectedID == "p249")
        #expect(h.entries.first?.selectedID == "p150")
        #expect(h.canGoBack)
    }

    @Test func sparklineTakesAChangeInTheMiddleOfAFlatWindow() {
        let v = SparklineView(frame: NSRect(x: 0, y: 0, width: 120, height: 20))
        var a = [Float](repeating: 0, count: 60)
        v.set(a)
        a[30] = 2
        v.set(a)
        v.layoutSubtreeIfNeeded()
        #expect(v.accessibilityValue() as? String == "0.0 cores now")
        let path = (v.layer?.sublayers?.first as? CAShapeLayer)?.path
        #expect(path != nil && path!.boundingBox.height > 5, "the spike is drawn")
    }
}
