import AppKit
import SwiftUI
import Testing
import LucidCore
import LucidCosmos
import LucidInstruments
import LucidVitals
@testable import Lucid

enum LayoutCounter { nonisolated(unsafe) static var n = 0 }
/// The page host counts its own layout passes.
final class CountingHost<R: View>: NSHostingView<R> {
    override func layout() { LayoutCounter.n += 1; super.layout() }
}

/// Live display cycle, no visible window: the page sits in a borderless window whose frame lies entirely outside every screen, ordered in, so
/// AppKit's display cycle, CADisplayLink and Core Animation commits run as in the app. Runs only with LUCID_RELAYOUT=<seconds>.
/// Counts the calls that dirty an NSView (frame, bounds, hidden, alpha, needsLayout, needsDisplay, constraints) per selector, by class.
enum ViewMutationCounter {
    nonisolated(unsafe) static var counts: [String: Int] = [:]
    nonisolated(unsafe) static var traces: [String: String] = [:]
    nonisolated(unsafe) static var on = false
    nonisolated(unsafe) static var installed = false
    static func install() {
        guard !installed else { return }; installed = true
        func hook(_ sel: Selector, _ body: @escaping (NSView) -> Void, kind: Int) {
            guard let m = class_getInstanceMethod(NSView.self, sel) else { return }
            let orig = method_getImplementation(m)
            let name = NSStringFromSelector(sel)
            switch kind {
            case 0:
                typealias F = @convention(c) (AnyObject, Selector) -> Void
                let o = unsafeBitCast(orig, to: F.self)
                method_setImplementation(m, imp_implementationWithBlock({ (v: NSView) in if on { note(name, v) }; o(v, sel) } as @convention(block) (NSView) -> Void))
            case 1:
                typealias F = @convention(c) (AnyObject, Selector, Bool) -> Void
                let o = unsafeBitCast(orig, to: F.self)
                method_setImplementation(m, imp_implementationWithBlock({ (v: NSView, b: Bool) in if on { note(name, v) }; o(v, sel, b) } as @convention(block) (NSView, Bool) -> Void))
            case 2:
                typealias F = @convention(c) (AnyObject, Selector, NSRect) -> Void
                let o = unsafeBitCast(orig, to: F.self)
                method_setImplementation(m, imp_implementationWithBlock({ (v: NSView, r: NSRect) in if on { note(name, v) }; o(v, sel, r) } as @convention(block) (NSView, NSRect) -> Void))
            case 3:
                typealias F = @convention(c) (AnyObject, Selector, NSPoint) -> Void
                let o = unsafeBitCast(orig, to: F.self)
                method_setImplementation(m, imp_implementationWithBlock({ (v: NSView, r: NSPoint) in if on { note(name, v) }; o(v, sel, r) } as @convention(block) (NSView, NSPoint) -> Void))
            default:
                typealias F = @convention(c) (AnyObject, Selector, NSSize) -> Void
                let o = unsafeBitCast(orig, to: F.self)
                method_setImplementation(m, imp_implementationWithBlock({ (v: NSView, r: NSSize) in if on { note(name, v) }; o(v, sel, r) } as @convention(block) (NSView, NSSize) -> Void))
            }
        }
        hook(#selector(setter: NSView.needsLayout), { _ in }, kind: 1)
        hook(#selector(setter: NSView.needsDisplay), { _ in }, kind: 1)
        hook(#selector(setter: NSView.needsUpdateConstraints), { _ in }, kind: 1)
        hook(#selector(setter: NSView.isHidden), { _ in }, kind: 1)
        hook(#selector(setter: NSView.frame), { _ in }, kind: 2)
        hook(#selector(setter: NSView.bounds), { _ in }, kind: 2)
        hook(NSSelectorFromString("setFrameOrigin:"), { _ in }, kind: 3)
        hook(NSSelectorFromString("setFrameSize:"), { _ in }, kind: 4)
        hook(#selector(NSView.invalidateIntrinsicContentSize), { _ in }, kind: 0)
    }
    static func note(_ sel: String, _ v: NSView) {
        let key = "\(sel) \(type(of: v))"
        counts[key, default: 0] += 1
        if traces[key] == nil { traces[key] = Thread.callStackSymbols.dropFirst(2).prefix(8).joined(separator: "\n      ") }
    }
}

@MainActor
struct RelayoutTests {
    static func offScreenFrame(_ size: CGSize) -> CGRect {
        let minX = NSScreen.screens.map { $0.frame.minX }.min() ?? 0
        return CGRect(x: minX - 20000 - size.width, y: -20000, width: size.width, height: size.height)
    }

    struct Result { var wall = 0.0, cpu = 0.0, layouts = 0, frames = 0, presented = 0 }

    static func run(picture pic: String, mode: String, seconds: Double) -> Result {
        OVDiag.flatShots = false
        let model = OverviewModel()
        let snap = AppearanceRenderTests.snapshot()
        let m: CosmosMotion = mode == "calm" ? .calm : .full
        model.setPicture(pic == "cosmos" ? .neuralCosmos : (pic == "vitals" ? .holographicVitals : .glassInstruments))
        model.animates = true
        model.richMotion = m == .full
        model.ingest(snap)
        model.publish(snap, findings: [])
        let size = FitRenderTests.windows[0].size
        let host = CountingHost(rootView: OverviewPage(model: model))
        host.sizingOptions = []
        let frame = offScreenFrame(size)
        let win = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.setFrame(frame, display: false)
        win.contentView = host
        win.alphaValue = 1
        for s in NSScreen.screens { precondition(!s.frame.intersects(win.frame), "window must not touch a screen") }
        win.orderFrontRegardless()
        for s in NSScreen.screens { precondition(!s.frame.intersects(win.frame)) }
        switch pic {
        case "cosmos": model.applyCosmos(motion: m, live: true)
        case "vitals": model.applyVitals(motion: m, live: true)
        default: model.applyInstruments(motion: m, live: true)
        }
        func frames() -> Int { pic == "cosmos" ? model.cosmos.framesDrawn : (pic == "vitals" ? model.vitals.framesDrawn : model.instruments.framesDrawn) }
        func spin(_ s: Double) { let t = Date(); while Date().timeIntervalSince(t) < s { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01)) } }
        spin(1.5)
        print("RELAYOUT-DIAG visible \(win.isVisible) occ \(win.occlusionState.rawValue) screen \(String(describing: win.screen)) frame \(win.frame) hostframe \(host.frame) layouts \(LayoutCounter.n) frames \(frames())")
        if ProcessInfo.processInfo.environment["LUCID_RELAYOUT_MUTATIONS"] != nil { ViewMutationCounter.install(); ViewMutationCounter.counts = [:]; ViewMutationCounter.traces = [:]; ViewMutationCounter.on = true }
        var r = Result()
        let l0 = LayoutCounter.n, f0 = frames(), c0 = PageCostTests.cpu(), t0 = Date()
        if let out = ProcessInfo.processInfo.environment["LUCID_RELAYOUT_SAMPLE"] {   // `sample` of this very process while it runs
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
            p.arguments = ["\(getpid())", "\(Int(seconds) - 2)", "-file", out]; try? p.run()
        }
        var next = 0.0, nextFrame = 0.0, last = Date(), stopped = false, asked: Float = 30
        let tick: (Double) -> (moving: Bool, stop: Bool) = { dt in
            switch pic {
            case "cosmos": let p = model.cosmos; let r = p.debugTick(dt: dt); asked = p.debugFPSAsked; return r
            case "vitals": let p = model.vitals; let r = p.debugTick(dt: dt); asked = p.debugFPSAsked; return r
            default: let p = model.instruments; let r = p.debugTick(dt: dt); asked = p.debugFPSAsked; return r
            }
        }
        while Date().timeIntervalSince(t0) < seconds {
            let now = Date().timeIntervalSince(t0)
            if now >= next { next += 2; model.ingest(snap); model.publish(snap, findings: []); stopped = false; nextFrame = now }   // a sample every 2 s, like the app
            // no screen, so no display link: this timer stands in for it (same tick, same pacing the link would ask for)
            if !stopped && now >= nextFrame {
                let dt = Date().timeIntervalSince(last); last = Date()
                let r = tick(min(0.05, dt))
                if m == .calm, r.stop { stopped = true }
                nextFrame = now + 1 / (m == .calm ? 30.0 : Double(max(30, asked)))
            } else if stopped { last = Date() }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        r.wall = Date().timeIntervalSince(t0); r.cpu = PageCostTests.cpu() - c0
        r.presented = (pic == "cosmos" ? model.cosmos.renderer?.presented : (pic == "vitals" ? model.vitals.renderer?.presented : model.instruments.renderer?.presented)) ?? -1
        r.layouts = LayoutCounter.n - l0; r.frames = frames() - f0
        if ViewMutationCounter.on {
            ViewMutationCounter.on = false
            print("MUT total \(ViewMutationCounter.counts.values.reduce(0, +))")
            do { let v = NSView(); ViewMutationCounter.on = true; v.isHidden = true; v.frame = NSRect(x: 1, y: 1, width: 2, height: 2); ViewMutationCounter.on = false; print("MUT selfcheck \(ViewMutationCounter.counts.filter { $0.key.contains("NSView") }.count)") }
            for (k, v) in ViewMutationCounter.counts.sorted(by: { $0.value > $1.value }).prefix(14) { print(String(format: "MUT %@ %@ %d (%.1f/s)\n      %@", pic, k, v, Double(v) / r.wall, ViewMutationCounter.traces[k] ?? "")) }
        }
        model.applyCosmos(motion: .still, live: false); model.applyInstruments(motion: .still, live: false); model.applyVitals(motion: .still, live: false)
        win.orderOut(nil); win.contentView = nil
        return r
    }

    @Test func relayoutCost() {
        guard let secs = ProcessInfo.processInfo.environment["LUCID_RELAYOUT"].flatMap(Double.init) else { return }
        let env = ProcessInfo.processInfo.environment
        for pic in (env["LUCID_RELAYOUT_PICTURE"].map { [$0] } ?? ["cosmos", "instruments", "vitals"]) {
            for mode in (env["LUCID_RELAYOUT_MODE"].map { [$0] } ?? ["full", "calm"]) {
                let r = Self.run(picture: pic, mode: mode, seconds: secs)
                print(String(format: "RELAYOUT %@ %@ wall %.1f cpu %.2f s = %.1f%% layouts %d (%.1f/s) frames %d (%.1f/s) presented %d", pic, mode, r.wall, r.cpu, r.cpu / r.wall * 100, r.layouts, Double(r.layouts) / r.wall, r.frames, Double(r.frames) / r.wall, r.presented))
            }
        }
    }
}
