import AppKit
import simd
import LucidCore
import LucidDesign

struct APRootInput {
    var procs: [APProc] = []
    var born: Set<String> = [], exited: Set<String> = []
    var apps = 0
}

/// The Processes hero: a root system. kernel_task at the root, launchd, three domains; one needle per process (height = CPU, glow =
/// memory); new processes flash green, exited ones fade red, from the real pid sets of two samples.
@MainActor
final class APRootView: APSceneView {
    struct Ghost { var p: APProc; var domain: APDomain; var h: Float; var start: Double }
    private(set) var input = APRootInput()
    private(set) var domains: [String: APDomain] = [:]
    private(set) var counts = [0, 0, 0]
    private(set) var needles: [APProc] = []
    private var born: [String: Double] = [:]
    private(set) var ghosts: [Ghost] = []
    private var lastHeights: [String: (Float, APDomain)] = [:]
    private var secCur: [(Float, Float)] = APRootMap.sectors([1, 1, 1]), secTgt: [(Float, Float)] = APRootMap.sectors([1, 1, 1])
    private var feet: [(id: String, p: SIMD3<Float>)] = []
    private let labels = (0..<3).map { _ in NSTextField(labelWithString: "") }, kernelLabel = NSTextField(labelWithString: "")
    private var busy = false
    override var labelViews: [NSTextField] { labels + [kernelLabel] }

    override init() {
        super.init()
        for l in labels + [kernelLabel] { l.font = .monospacedSystemFont(ofSize: 11.5, weight: .semibold); l.isBezeled = false; l.drawsBackground = false; addSubview(l) }
        scanRGB = [0.4, 0.85, 1]
        startGPU()
    }
    required init?(coder: NSCoder) { fatalError() }

    func set(_ i: APRootInput, animated: Bool = true) {
        input = i
        domains = APRootMap.classify(i.procs); counts = APRootMap.counts(domains)
        needles = APRootMap.drawn(i.procs)
        for id in i.born { born[id] = t }
        for id in i.exited { if let (h, d) = lastHeights[id], ghosts.count < 120 { ghosts.append(Ghost(p: APProc(id: id, pid: 0, ppid: 0, uid: 0, name: "", path: "", mem: 0, cpu: 0), domain: d, h: h, start: t)) } }
        lastHeights = Dictionary(needles.map { ($0.id, (APRootMap.needleHeight($0.cpu), domains[$0.id] ?? .user)) }, uniquingKeysWith: { a, _ in a })
        secTgt = APRootMap.sectors(counts.map(Double.init))
        if !animated { secCur = secTgt; born = [:]; ghosts = [] }
        refreshTheme(); rebuild(); sampled(flow: true)
    }
    override func refreshTheme() {
        for (k, l) in labels.enumerated() { let c = APDomain(rawValue: k)!.tint
            l.setColor(dark ? NSColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 0.95) : NSColor(red: CGFloat(c.x) * 0.55, green: CGFloat(c.y) * 0.45, blue: CGFloat(c.z) * 0.45, alpha: 1)) }
        kernelLabel.setColor(dark ? NSColor(white: 1, alpha: 0.8) : NSColor(white: 0, alpha: 0.65))
        func s(_ l: NSTextField, _ t: String) { l.setAttributed(NSAttributedString(string: t, attributes: [.font: l.font!, .foregroundColor: l.textColor ?? .white, .kern: 0.4])) }
        for (k, l) in labels.enumerated() { s(l, APDomain(rawValue: k)!.hubLabel) }
        s(kernelLabel, "KERNEL_TASK \u{00B7} LAUNCHD"); needsLayout = true
    }
    override func layout() {
        super.layout()
        let wide = bounds.width >= 800
        for (k, l) in labels.enumerated() {
            l.sizeToFit(); let h = APRootMap.hub(secCur[k]); let p = project([Double(h.x), 0.03, Double(h.z) + 0.17])
            l.setFrameOrigin(NSPoint(x: p.x - l.frame.width / 2, y: p.y)); l.isHidden = !wide
        }
        kernelLabel.sizeToFit(); let p = project([0, 0.3, 0]); kernelLabel.setFrameOrigin(NSPoint(x: p.x - kernelLabel.frame.width / 2, y: p.y - 16)); kernelLabel.isHidden = !wide
    }

    private func dimFor(_ d: APDomain) -> Float { hovered.map { $0 == d.rawValue ? 1.0 : 0.3 } ?? 1 }

    override func currentBoxes() -> [MNHeroBox] {
        var out = [MNHeroBox(c: [0, 0.09, 0], h: [0.06, 0.09, 0.06], rgb: [0.55, 0.85, 1], alpha: 0.55, glow: 0.35, kind: -1, style: 3),
                   MNHeroBox(c: [0.20, 0.03, 0.0], h: [0.025, 0.03, 0.025], rgb: [0.8, 0.9, 1], alpha: 1, glow: 0.25, kind: -1, style: 6)]
        for d in APDomain.allCases { let h = APRootMap.hub(secCur[d.rawValue]); out.append(MNHeroBox(c: [h.x, 0.035, h.z], h: [0.03, 0.035, 0.03], rgb: d.tint, alpha: 1, glow: 0.3, kind: Float(d.rawValue), style: 6)) }
        return out
    }

    private func rebuild() {
        var d: [Float] = []; d.reserveCapacity((needles.count + ghosts.count) * 24 + 60)
        var f: [(String, SIMD3<Float>)] = []
        func rec(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ alpha: Float, _ pulse: Float, _ tip: Float) { d += [a.x, a.y, a.z, b.x, b.y, b.z, c.x, c.y, c.z, alpha, pulse, tip] }
        // trunks: kernel_task -> launchd -> the three domain hubs
        let launchd = SIMD3<Float>(0.20, 0.03, 0)
        rec([0, 0.05, 0], launchd, [0.85, 0.92, 1], 0.7, 1, 0)
        for dm in APDomain.allCases { let h = APRootMap.hub(secCur[dm.rawValue]); rec(launchd, [h.x, 0.035, h.z], dm.tint, 0.65 * dimFor(dm), 1, 0) }
        for p in needles {
            let dm = domains[p.id] ?? .user, sec = secCur[dm.rawValue], ft = APRootMap.foot(p.id, sector: sec), hub = APRootMap.hub(sec)
            var tint = dm.tint, grow: Float = 1, alpha: Float = 0.85, glow = APRootMap.glow(p.mem)
            if let b = born[p.id] {
                let age = Float(t - b); grow = min(1, max(0.05, age / 1.0)); let k = max(0, 1 - age / 2.6)
                tint = tint + (SIMD3<Float>(0.3, 1, 0.5) - tint) * k; glow += 4 * k
            }
            let h = APRootMap.needleHeight(p.cpu) * grow, dim = dimFor(dm)
            let busyP: Float = p.cpu > 0.02 || born[p.id] != nil ? min(1, 0.4 + Float(p.cpu)) : 0
            rec([hub.x, 0.03, hub.z], [ft.x, 0.002, ft.z], tint, 0.07 * dim + (born[p.id] != nil ? 0.15 : 0), busyP * dim, 0)
            rec([ft.x, 0.002, ft.z], [ft.x, h, ft.z], tint, alpha * dim, 0, glow * dim)
            f.append((p.id, [ft.x, h, ft.z]))
        }
        for g in ghosts {
            let age = Float(t - g.start), k = max(0, 1 - age / 1.6); if k <= 0 { continue }
            let id = g.p.id, ft = APRootMap.foot(id, sector: secCur[g.domain.rawValue])
            rec([ft.x, 0.002, ft.z], [ft.x, g.h * k, ft.z], [1, 0.25, 0.25], 0.9 * k, 0, 6 * k)
        }
        feet = f; recordData = d; recordCount = d.count / 12; recordsDirty = true
    }

    override func hoverKey(at p: NSPoint) -> Int? { nearest(p).flatMap { domains[$0] }?.rawValue }
    override func pickID(at p: NSPoint) -> String? { nearest(p) }
    private func nearest(_ p: NSPoint) -> String? {
        var best: (CGFloat, String)?
        for (id, w) in feet {
            let s = project(SIMD3<Double>(Double(w.x), Double(w.y), Double(w.z))); let d = hypot(s.x - p.x, s.y - p.y)
            if d < 14, best == nil || d < best!.0 { best = (d, id) }
        }
        return best?.1
    }
    override func hoverChanged() { }

    override func settleScene() { super.settleScene(); secCur = secTgt; born = [:]; ghosts = []; busy = false; rebuild() }
    override var sceneAnimating: Bool { busy || abs(hovS - (hovered == nil ? 0 : 1)) > 0.004 }
    override func stepScene(dt: Double, ambient: Double) {
        super.stepScene(dt: dt, ambient: ambient)
        let secDone = zip(secCur, secTgt).allSatisfy { abs($0.0 - $1.0) < 0.002 && abs($0.1 - $1.1) < 0.002 }
        born = born.filter { t - $0.value < 2.7 }; ghosts.removeAll { t - $0.start >= 1.6 }
        busy = !born.isEmpty || !ghosts.isEmpty || !secDone
        if !secDone { let e = Float(min(1, dt * 2.5)); for k in 0..<3 { secCur[k].0 += (secTgt[k].0 - secCur[k].0) * e; secCur[k].1 += (secTgt[k].1 - secCur[k].1) * e }; needsLayout = true }
        if busy { rebuild() }
    }
}
