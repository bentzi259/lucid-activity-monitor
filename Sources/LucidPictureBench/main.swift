import AppKit
import SwiftUI
import Foundation
import QuartzCore
import LucidCosmos
import LucidInstruments
import LucidVitals
import LucidCore

// One cost harness for the three Overview pictures, built to reproduce what the live app pays. The earlier per-picture benches slept
// on the main thread, so no run-loop pass ever happened: layer changes and SwiftUI updates were never committed or laid out.
// Here the main run loop runs between frames, and after every frame the panel is laid out and its window displayed (the work the
// display cycle does for a shown window), with the window never ordered front. Metal draws into an offscreen texture of the panel's pixel size.
//   LucidPictureBench <cosmos|instruments|vitals> <full|calm|still> <seconds> [w h]      (default 1150 650 at 2x)
let args = CommandLine.arguments
guard args.count >= 4 else { print("usage: <cosmos|instruments|vitals> <full|calm|still> <seconds> [w h]"); exit(2) }
_ = NSApplication.shared
NSApplication.shared.setActivationPolicy(.prohibited)

func cpuSeconds() -> Double {
    var u = rusage(); getrusage(RUSAGE_SELF, &u)
    return Double(u.ru_utime.tv_sec) + Double(u.ru_utime.tv_usec) / 1e6 + Double(u.ru_stime.tv_sec) + Double(u.ru_stime.tv_usec) / 1e6
}

/// What the harness needs from a picture.
@MainActor struct Picture {
    let view: NSView
    let setMode: (CosmosMotion) -> Void
    let live: () -> Void
    let target: (Int, Int) -> Void
    let sample: (Int) -> Void
    let pulse: () -> Void
    let tick: (Double) -> (moving: Bool, stop: Bool)
    var debug: () -> String = { "" }
}

@MainActor func make(_ name: String, w: Int, h: Int) -> Picture? {
    let rect = CGRect(x: 0, y: 0, width: w, height: h)
    switch name {
    case "cosmos":
        let p = CosmosPanelView(frame: rect)
        return Picture(view: p, setMode: { p.motion = $0 }, live: { p.live = true },
                       target: { p.debugTarget = p.renderer?.makeTarget(width: $0, height: $1) },
                       sample: { n in p.ingest(CosmosInput(CosmosFixture.snapshot(t: Double(n) * 2, pressure: 2, usedGiB: 29.5 + Double(n % 3) * 0.2))) },
                       pulse: { p.pulse(processID: "307-1") }, tick: { p.debugTick(dt: $0) })
    case "instruments":
        let p = InstrumentsPanelView(frame: rect)
        return Picture(view: p, setMode: { p.motion = $0 }, live: { p.live = true },
                       target: { p.debugTarget = p.renderer?.makeTarget(width: $0, height: $1) },
                       sample: { n in p.ingest(InstrumentsInput(InstrumentsFixture.snapshot(t: Double(n) * 2, pressure: 2, usedGiB: 29.5 + Double(n % 3) * 0.2))) },
                       pulse: { p.pulse(processID: "307-1") }, tick: { p.debugTick(dt: $0) }, debug: { "energy \(p.scene.energy) settled \(p.scene.settled) interactive \(p.scene.interactive)" })
    case "vitals":
        let p = VitalsPanelView(frame: rect)
        return Picture(view: p, setMode: { p.motion = $0 }, live: { p.live = true },
                       target: { p.debugTarget = p.renderer?.makeTarget(width: $0, height: $1) },
                       sample: { n in let t = 120 + Double(n) * 2; p.ingest(VitalsFixture.snapshot(t: t, pressure: 2, usedGiB: 29.5 + Double(n % 3) * 0.2), history: VitalsFixture.history(upTo: t)) },
                       pulse: { p.pulse(processID: "307-1") }, tick: { p.debugTick(dt: $0) })
    default: return nil
    }
}

/// The panel inside a SwiftUI page, as the app has it: an NSViewRepresentable in a card of a ScrollView under a GeometryReader,
/// next to other cards, all in one NSHostingView. (Moving things in the panel must not make this page lay out again.)
struct PanelRepresentable: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
struct PageStandIn: View {
    let panel: NSView
    let size: CGSize
    private func card(_ h: CGFloat) -> some View { RoundedRectangle(cornerRadius: 24).fill(Color.gray.opacity(0.2)).frame(height: h) }
    private var left: some View {
        VStack(spacing: 14) {
            PanelRepresentable(view: panel).clipShape(.rect(cornerRadius: 19)).padding(5).frame(height: size.height + 10)
            HStack(spacing: 14) { card(300); card(300) }
        }.frame(maxWidth: .infinity)
    }
    private var right: some View {
        VStack(spacing: 14) { card(190); card(190); card(190); card(190); card(190) }.frame(width: 372)
    }
    var body: some View {
        GeometryReader { geo in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 14) {
                    Text("OVERVIEW").frame(maxWidth: .infinity, alignment: .leading)
                    HStack(alignment: .top, spacing: 14) { left; right }
                }
                .padding(.horizontal, 22).frame(width: geo.size.width)
            }
        }
    }
}

func settle(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

@MainActor func run() {
    let name = args[1], mode = args[2]
    let secs = Double(args[3]) ?? 20
    let w = args.count > 5 ? Int(args[4]) ?? 1150 : 1150, h = args.count > 5 ? Int(args[5]) ?? 650 : 650
    guard let pic = make(name, w: w, h: h) else { print("unknown picture \(name)"); exit(2) }
    // The window (never ordered front) holds the whole page: the panel sits inside a SwiftUI page in one NSHostingView, at the size of the
    // card in a window about 1512 pt wide, like the app.
    let pageW: CGFloat = CGFloat(w) + 470
    let pageSize = CGSize(width: pageW, height: CGFloat(h) + 400)
    let host = NSHostingView(rootView: PageStandIn(panel: pic.view, size: CGSize(width: w, height: h)))
    host.sizingOptions = []
    host.frame = CGRect(origin: .zero, size: pageSize)
    let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    win.contentView = host
    host.layoutSubtreeIfNeeded()
    for _ in 0..<6 { settle(0.1); host.layoutSubtreeIfNeeded() }
    pic.view.frame = CGRect(x: 0, y: 0, width: w, height: h)
    pic.view.layoutSubtreeIfNeeded()
    pic.sample(0)
    pic.target(w * 2, h * 2)
    pic.setMode(mode == "still" ? .still : (mode == "calm" ? .calm : .full))
    pic.live()
    for _ in 0..<30 { _ = pic.tick(1.0 / 60); host.layoutSubtreeIfNeeded(); win.displayIfNeeded(); settle(0.005) }
    settle(1.5)

    var frames = 0, sampleNo = 0
    var nextSample = 0.0, nextFrame = 0.0
    var moving = true, stopped = false, idleDbg = 0
    var last = Date()
    let t0 = Date(), cpu0 = cpuSeconds()
    while true {
        let now = Date().timeIntervalSince(t0)
        if now >= secs { break }
        if now >= nextSample {                                   // a sample every 2 s, like the app
            nextSample += 2; sampleNo += 1
            pic.sample(sampleNo)
            if sampleNo % 4 == 0 { pic.pulse() }               // a CPU spike now and then, not at every sample
            stopped = false; nextFrame = now
            if mode == "still" { _ = pic.tick(1.0 / 60); frames += 1 }
        }
        if args.contains("debug") && frames % 25 == 0 && frames > 0 && idleDbg != frames { idleDbg = frames; print(String(format: "t=%.1f ", now) + pic.debug()) }
        var idle = true
        if mode != "still" && !stopped && now >= nextFrame {
            let dt = Date().timeIntervalSince(last); last = Date()
            let r = pic.tick(dt); frames += 1; idle = false
            if mode == "calm" { if r.stop { stopped = true } } else { moving = r.moving }
            let fps = mode == "calm" ? 30.0 : (moving ? 60.0 : 30.0)
            nextFrame = now + 1 / fps
        }
        // the display cycle of a shown window: layout, then display; then the run loop (SwiftUI, Core Animation commits)
        host.layoutSubtreeIfNeeded(); win.displayIfNeeded()
        if idle { last = Date() }
        // like the app's run loop: wake for the next frame, or sleep until something (a sample) is due
        let wake = idle ? min(0.05, max(0.001, nextSample - Date().timeIntervalSince(t0))) : max(0.001, nextFrame - Date().timeIntervalSince(t0))
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(wake))
    }
    let wall = Date().timeIntervalSince(t0), cpu = cpuSeconds() - cpu0
    if args.contains("debug") { print(pic.debug()) }
    print(String(format: "%@ %@  %dx%d pt @2x  wall %.1f s  cpu %.2f s = %.1f%% of one core  frames %d (%.1f fps)", name, mode, w, h, wall, cpu, cpu / wall * 100, frames, Double(frames) / wall))
    _ = win
}

MainActor.assumeIsolated { run() }
