import AppKit
import SwiftUI
import Testing
import LucidCore
import LucidCosmos
import LucidInstruments
import LucidVitals
@testable import Lucid

/// Cost of each picture inside the real Overview page (NSHostingView of OverviewPage at the app's content size), offscreen: the window is
/// never ordered front. The run loop runs between frames and the page is laid out after each, like a shown window. Debug build: compare
/// pictures and before/after only, the absolute numbers are higher than a release build (LucidPictureBench). Runs only with
/// LUCID_PAGE_COST=<seconds> (and LUCID_PAGE_COST_PICTURE=cosmos|instruments|vitals, LUCID_PAGE_COST_MODE=full|calm|still).
@MainActor
struct PageCostTests {
    static func cpu() -> Double {
        var u = rusage(); getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec) + Double(u.ru_utime.tv_usec) / 1e6 + Double(u.ru_stime.tv_sec) + Double(u.ru_stime.tv_usec) / 1e6
    }

    @Test func pageCost() {
        let env = ProcessInfo.processInfo.environment
        guard let secs = env["LUCID_PAGE_COST"].flatMap(Double.init) else { return }
        let pic = env["LUCID_PAGE_COST_PICTURE"] ?? "instruments", mode = env["LUCID_PAGE_COST_MODE"] ?? "full"
        OVDiag.flatShots = false
        let model = OverviewModel()
        let snap = AppearanceRenderTests.snapshot()
        let m: CosmosMotion = mode == "still" ? .still : (mode == "calm" ? .calm : .full)
        var tick: (Double) -> (moving: Bool, stop: Bool) = { _ in (false, true) }
        var asked: () -> Double = { 30 }
        model.setPicture(pic == "cosmos" ? .neuralCosmos : (pic == "vitals" ? .holographicVitals : .glassInstruments))
        model.animates = m != .still
        model.richMotion = m == .full
        model.ingest(snap)
        model.publish(snap, findings: [])
        switch pic {
        case "cosmos":
            let p = model.cosmos; model.applyCosmos(motion: m, live: true)
            p.debugTarget = p.renderer?.makeTarget(width: 2300, height: 1400); tick = { p.debugTick(dt: $0) }; asked = { Double(p.debugFPSAsked) }
        case "vitals":
            let p = model.vitals; model.applyVitals(motion: m, live: true)
            p.debugTarget = p.renderer?.makeTarget(width: 2300, height: 1400); tick = { p.debugTick(dt: $0) }; asked = { Double(p.debugFPSAsked) }
        default:
            let p = model.instruments; model.applyInstruments(motion: m, live: true)
            p.debugTarget = p.renderer?.makeTarget(width: 2300, height: 1400); tick = { p.debugTick(dt: $0) }; asked = { Double(p.debugFPSAsked) }
        }
        let size = FitRenderTests.windows[0].size
        let host = NSHostingView(rootView: OverviewPage(model: model))
        host.sizingOptions = []
        let win = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        host.frame = CGRect(origin: .zero, size: size)
        win.contentView = host
        for _ in 0..<8 { host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        for _ in 0..<30 { _ = tick(1.0 / 60); host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
        var frames = 0, n = 0
        var nextSample = 0.0, nextFrame = 0.0, moving = true, stopped = false
        var last = Date()
        let t0 = Date(), c0 = Self.cpu()
        while Date().timeIntervalSince(t0) < secs {
            let now = Date().timeIntervalSince(t0)
            if now >= nextSample {
                nextSample += 2; n += 1
                model.ingest(snap); model.publish(snap, findings: [])
                stopped = false; nextFrame = now
                if m == .still { _ = tick(1.0 / 60); frames += 1 }
            }
            var idle = true
            if m != .still && !stopped && now >= nextFrame {
                let dt = Date().timeIntervalSince(last); last = Date()
                let r = tick(dt); frames += 1; idle = false
                if m == .calm { if r.stop { stopped = true } } else { moving = r.moving }
                nextFrame = now + 1 / (m == .calm ? 30.0 : max(30, asked()))   // what the display link would be asked for (display rate while the user acts)
            }
            host.layoutSubtreeIfNeeded(); win.displayIfNeeded()
            if idle { last = Date() }
            let wake = idle ? min(0.05, max(0.001, nextSample - Date().timeIntervalSince(t0))) : max(0.001, nextFrame - Date().timeIntervalSince(t0))
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(wake))
        }
        let wall = Date().timeIntervalSince(t0), cpu = Self.cpu() - c0
        print(String(format: "PAGECOST %@ %@ page %dx%d wall %.1f s cpu %.2f s = %.1f%% of one core frames %d (%.1f fps) [debug build]", pic, mode, Int(size.width), Int(size.height), wall, cpu, cpu / wall * 100, frames, Double(frames) / wall))
        win.contentView = nil
    }
}
