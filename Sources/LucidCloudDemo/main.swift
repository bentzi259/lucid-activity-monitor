import AppKit
import LucidCore
import LucidPanels
import LucidDesign

// LucidCloudDemo: the process cloud alone in a floating, non-key, mouse-transparent window, fed by a live Sampler.
//
//   LucidCloudDemo [--motion full|calm|still] [--seconds N] [--size WxH] [--shot /abs.png] [--shot-at S]
//                  [--select name] [--hover name] [--pulse start|exit|spike] [--sampler-only] [--plain]
// Prints "pid <n>" and "ready" on stdout. --shot-at S (default 8) saves a real window capture (WindowCapture, glass
// included) S seconds after start. --seconds N quits after N seconds (0 = run until killed).
// --sampler-only runs the same sampler loop without the cloud: the baseline to subtract when measuring CPU.

var motion = CloudMotion.calm, seconds = 0.0, size = CGSize(width: 980, height: 420), shot: String?, shotAt = 8.0
var select: String?, hover: String?, pulseKind: CloudEvent?, samplerOnly = false, plain = false
var it = CommandLine.arguments.dropFirst().makeIterator()
while let a = it.next() {
    switch a {
    case "--motion": motion = CloudMotion(rawValue: it.next() ?? "") ?? .calm
    case "--seconds": seconds = Double(it.next() ?? "") ?? 0
    case "--size": let p = (it.next() ?? "").split(separator: "x").compactMap { Double($0) }; if p.count == 2 { size = CGSize(width: p[0], height: p[1]) }
    case "--shot": shot = it.next()
    case "--shot-at": shotAt = Double(it.next() ?? "") ?? 8
    case "--select": select = it.next()
    case "--hover": hover = it.next()
    case "--pulse": pulseKind = ["start": .start, "exit": .exit, "spike": .spike][it.next() ?? ""]
    case "--sampler-only": samplerOnly = true
    case "--plain": plain = true
    default: break
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.appearance = NSAppearance(named: .darkAqua)
    print("pid \(getpid())"); fflush(stdout)

    let sampler = Sampler()
    let cloud = ProcessCloudView(frame: NSRect(origin: .zero, size: size))
    cloud.motion = motion
    if plain { cloud.drawsBackdrop = false }
    var window: NSWindow?
    if !samplerOnly {
        let w = NSWindow(contentRect: NSRect(x: 80, y: 120, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = cloud
        w.level = .floating
        w.ignoresMouseEvents = true
        w.backgroundColor = NSColor(srgbRed: 0.04, green: 0.04, blue: 0.09, alpha: 1)
        w.hasShadow = false
        w.orderFrontRegardless()
        window = w
    }
    var lastIDs: Set<String> = []
    var lastCPU: [String: Double] = [:]
    var tick = 0
    var lastShown: [String] = []

    Task { @MainActor in
        _ = await sampler.sample()
        try? await Task.sleep(for: .milliseconds(400))
        let clock = ContinuousClock()
        while true {
            let started = clock.now
            let snap = await sampler.sample()
            if !samplerOnly {
                let nodes = CloudNodes.make(from: snap, selected: select.flatMap { n in snap.processes.first { $0.name == n }?.id }) { p in
                    p.path.isEmpty ? nil : p.path
                }
                cloud.update(nodes: nodes, animated: true)
                let ids = Set(snap.processes.map(\.id))      // real start/exit = pid set difference of ALL processes
                let shown = Set(nodes.map(\.id))
                if tick > 0 {
                    for id in ids.subtracting(lastIDs) where shown.contains(id) { cloud.pulse(id: id, kind: .start) }
                    for id in lastIDs.subtracting(ids) { cloud.pulse(id: id, kind: .exit) }
                    for n in nodes { if let c = n.cpuCores, let o = lastCPU[n.id], c - o >= 0.3 { cloud.pulse(id: n.id, kind: .spike) } }
                }
                lastIDs = ids; lastShown = shown.sorted(); lastCPU = Dictionary(nodes.map { ($0.id, $0.cpuCores ?? 0) }, uniquingKeysWith: { a, _ in a })
                if tick == 1 {
                    if let s = select, let n = nodes.first(where: { $0.name == s }) { cloud.setSelected(n.id) }
                    if let h = hover, let n = nodes.first(where: { $0.name == h }) { cloud.debugHover(id: n.id) }
                }
            }
            tick += 1
            try? await Task.sleep(until: started + .seconds(2), clock: clock)
        }
    }
    if let kind = pulseKind {
        DispatchQueue.main.asyncAfter(deadline: .now() + shotAt - 0.15) {
            MainActor.assumeIsolated { if lastShown.count > 12 { cloud.pulse(id: lastShown[3], kind: kind); cloud.pulse(id: lastShown[10], kind: kind) } }
        }
    }
    if let shot, let window {
        DispatchQueue.main.asyncAfter(deadline: .now() + shotAt) {
            MainActor.assumeIsolated {
                if let png = WindowCapture.png(of: window) { try? png.write(to: URL(fileURLWithPath: shot)); print("shot \(shot)") } else { print("shot failed") }
                fflush(stdout)
            }
        }
    }
    if seconds > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { exit(0) } }
    print("ready"); fflush(stdout)
    app.run()
}
