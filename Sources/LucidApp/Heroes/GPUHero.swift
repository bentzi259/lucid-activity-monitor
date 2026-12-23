import AppKit
import SwiftUI
import LucidCore
import LucidDesign
import LucidInsight

/// The GPU hero: app windows float above the shader-core array and send light down into it; the composed frame leaves for the display panel
/// (real refresh rate); graphics memory is a reservoir that fills with its real share of the Mac's memory; the clock sets the pace of a pulse
/// that runs across the array. Per frame only a uniform array is written.
@MainActor
final class GPUHeroView: ChipHeroView {
    override var radiusFactor: CGFloat { 0.64 }
    override var narrowHeightFactor: CGFloat { 0.80 }
    override var centreFactor: CGFloat { 0.53 }
    override var wideHeightFactor: CGFloat { 0.92 }
    @MainActor static weak var last: GPUHeroView?
    static let palette: [SIMD3<Float>] = [SIMD3(0.64, 0.52, 1.0), SIMD3(0.30, 0.62, 1.0), SIMD3(0.14, 0.86, 0.95), SIMD3(0.32, 0.92, 0.62), SIMD3(0.62, 0.64, 0.82)]
    static func color(_ i: Int, rest: Bool) -> SIMD3<Float> { rest ? palette[4] : palette[min(i, 3)] }

    private(set) var state = GPUState.none
    private(set) var sheets: [GPUHeroMap.Sheet] = []
    private(set) var owner: [Int] = []
    private var cur: [Double] = [], tgt: [Double] = []
    private var share = [Double](repeating: 0, count: 5), tgtShare = [Double](repeating: 0, count: 5)
    private var lift = [Double](repeating: 0, count: 5)
    private var busy = 0.0, tgtBusy = 0.0, mem = 0.0, tgtMem = 0.0, clock = 0.5, tgtClock = 0.5
    private var flowPhase = 0.0, clockPhase = 0.0
    /// Tiles, window shares, busy and memory follow their targets through a critically damped spring (about 0.6 s to settle): a new sample bends
    /// the motion smoothly instead of starting an ease-out with a snap, and nothing is ever restarted.
    private var vel = [Double]()
    static let omega = 6.5
    private(set) var hz = 120
    private var physical = ProcessInfo.processInfo.physicalMemory

    init(live: Live<GPUState>? = nil) {
        super.init(frame: .zero)
        setup()
        if let live { live.subscribe(self) { v, s in v.setState(s) }; setState(live.value, animated: false) }
        Self.last = self
    }
    required init?(coder: NSCoder) { fatalError() }

    var cores: Int { state.cores ?? 16 }
    /// The shader draws at most this many tiles. A GPU with more cores (a Max has 40, an Ultra up to 80) gets one tile per group of cores,
    /// so every core still counts towards the picture; the label keeps the real core count.
    static let maxTiles = 32
    var tileCount: Int { min(Self.maxTiles, cores) }

    func setState(_ s: GPUState, animated: Bool = true) {
        let oldAtlas = atlasKey
        state = s
        sheets = GPUHeroMap.sheets(apps: s.apps, busy: s.busy)
        let n = tileCount
        let t = GPUHeroMap.tiles(cores: n, busy: s.busy, sheets: sheets)
        owner = t.owner; tgt = t.level
        if cur.count != n { cur = [Double](repeating: 0, count: n) }
        for i in 0..<5 { tgtShare[i] = i < sheets.count ? sheets[i].percent / 100 : 0 }
        tgtBusy = s.busy / 100
        tgtMem = GPUHeroMap.memFill(used: s.memInUse, total: s.memTotal ?? physical) ?? 0
        tgtClock = GPUHeroMap.clockRatio(s) ?? 0.5
        if !animated { cur = tgt; share = tgtShare; busy = tgtBusy; mem = tgtMem; clock = tgtClock }
        if vel.count != pack().count { vel = [Double](repeating: 0, count: pack().count) }
        if atlasKey != oldAtlas { labelsChanged() }
        noteSample(); wake(1.4)
    }
    private var atlasKey: [String] { sheets.map(\.name) + ["\(hz)", "\(cores)", state.memInUse.map { GPUText.bytes($0) } ?? ""] }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let h = GPUHeroMap.refreshHz(maxFPS: window?.screen?.maximumFramesPerSecond ?? NSScreen.main?.maximumFramesPerSecond)
        if h != hz { hz = h; labelsChanged() }
    }
    func setRefresh(_ h: Int) { if h != hz { hz = h; labelsChanged() } }

    override func makeRenderer() -> ChipHeroRenderer? { ChipHeroRenderer(source: GPUHeroShader.source, name: "gpu") }
    override func atlas() -> HeroAtlas {
        var items: [HeroAtlas.Item] = []
        for (i, s) in sheets.prefix(5).enumerated() { items.append(.init(band: GPUHeroShader.bands[i], text: s.name.uppercased(), size: 44, kern: 0.08, bold: true)) }
        items.append(.init(band: GPUHeroShader.bands[5], text: "DISPLAY \u{00B7} \(hz) Hz", size: 44, kern: 0.10, bold: true))
        var m = "GRAPHICS MEMORY"
        if let u = state.memInUse { m += " \u{00B7} " + GPUText.bytes(u) }
        items.append(.init(band: GPUHeroShader.bands[6], text: m, size: 40, kern: 0.10, bold: true))
        items.append(.init(band: GPUHeroShader.bands[7], text: "\(cores) SHADER CORES", size: 40, kern: 0.10, bold: true))
        return HeroAtlas(items: items)
    }

    private func pack() -> [Double] { cur + share + [busy, mem] }
    override func settleNow() { cur = tgt; share = tgtShare; busy = tgtBusy; mem = tgtMem; clock = tgtClock; for i in vel.indices { vel[i] = 0 }; for i in lift.indices { lift[i] = hovered == i ? 1 : 0 } }
    override var easing: Bool {
        zip(cur, tgt).contains { abs($0 - $1) > 0.004 } || zip(share, tgtShare).contains { abs($0 - $1) > 0.004 } || abs(busy - tgtBusy) > 0.004 || abs(mem - tgtMem) > 0.002 || lift.indices.contains { abs(lift[$0] - (hovered == $0 ? 1 : 0)) > 0.004 }
    }
    override var flowing: Bool { busy > 0.005 }

    override func advance(dt: Double, ambient: Double) {
        var x = pack(); let target = tgt + tgtShare + [tgtBusy, tgtMem]
        if vel.count != x.count { vel = [Double](repeating: 0, count: x.count) }
        if x.count == target.count {
            let w = Self.omega, h = min(dt, 0.05)
            for i in x.indices {
                // exact step of x'' = -2w x' - w^2 (x - target)
                let d = x[i] - target[i], e = exp(-w * h), j = vel[i] + w * d
                x[i] = target[i] + (d + j * h) * e
                vel[i] = (vel[i] - w * j * h) * e
                if abs(x[i] - target[i]) < 0.0005, abs(vel[i]) < 0.002 { x[i] = target[i]; vel[i] = 0 }
            }
            let n = cur.count
            cur = Array(x[0..<n]); share = Array(x[n..<(n + share.count)]); busy = x[x.count - 2]; mem = x[x.count - 1]
        }
        clock += (tgtClock - clock) * min(1, dt * 2)
        let e2 = min(1, dt * 9)
        for i in lift.indices { let g: Double = hovered == i ? 1 : 0; lift[i] += (g - lift[i]) * e2; if abs(lift[i] - g) < 0.002 { lift[i] = g } }
        flowPhase += dt * (0.14 + 0.30 * Double(hz) / 120) * ambient
        clockPhase += dt * (2.5 + 9 * clock) * ambient
    }

    override func slot(at p: NSPoint) -> Int? {
        let c = discCentre, n = sheets.count
        for i in 0..<n {                         // the top window first
            let y = Self.sheetY(i, n, lift[i])
            guard let q = StorageDiscMap.unproject(dx: Double(p.x - c.x), dy: Double(p.y - c.y), R: Double(discRadius), y: y, elev: GPUHeroShader.elev, camD: GPUHeroShader.camD) else { continue }
            if Self.onSheet(q.x, q.z, i, n) { return i }
        }
        return nil
    }
    static func sheetY(_ i: Int, _ n: Int, _ lift: Double) -> Double { 0.36 + (n > 1 ? min(0.13, 0.36 / Double(n - 1)) : 0) * Double(n - 1 - i) + 0.06 * lift }
    static func onSheet(_ x: Double, _ z: Double, _ i: Int, _ n: Int) -> Bool {
        let cx = -0.06 + 0.035 * (Double(i) - 0.5 * Double(n - 1)), cz = 0.18
        return abs(x - cx) <= 0.37 && abs(z - cz) <= 0.19
    }

    private var ubuf: [Float] = []
    override func uniforms(width: Int, height: Int) -> [Float] {
        let s = Float(width) / Float(max(1, bounds.width))
        var u = takeUniforms(&ubuf, count: GPUHeroShader.uniformCount)
        u[0] = Float(width); u[1] = Float(height); u[2] = Float(discCentre.x) * s; u[3] = Float(discCentre.y) * s; u[4] = Float(discRadius) * s
        u[5] = Float(t); u[6] = dark ? 1 : 0; u[7] = s
        u[8] = Float(busy); u[9] = Float(flowPhase.truncatingRemainder(dividingBy: 1000)); u[10] = Float(busy > 0.005 ? min(1, 0.25 + busy * 1.2) : 0)
        u[11] = Float(hovered ?? -1); u[12] = Float(hovS); u[13] = Float(sheets.count); u[14] = Float(tileCount)
        u[15] = Float(clockPhase.truncatingRemainder(dividingBy: 6283)); u[16] = Float(mem); u[17] = Float(Double(hz) / 120)
        let g = GPUHeroMap.grid(tileCount); u[18] = Float(g.cols); u[19] = Float(g.rows)
        u[20] = Float((t * 0.42).truncatingRemainder(dividingBy: 1))
        for (i, sh) in sheets.prefix(5).enumerated() {
            var c = Self.color(i, rest: sh.isRest); if !dark { c *= 0.78 }
            u[24 + 8 * i] = c.x; u[25 + 8 * i] = c.y; u[26 + 8 * i] = c.z; u[27 + 8 * i] = Float(share[i]); u[28 + 8 * i] = Float(lift[i])
        }
        for k in 0..<min(Self.maxTiles, cur.count) { u[64 + 4 * k] = Float(cur[k]); u[65 + 4 * k] = Float(k < owner.count ? owner[k] : -1) }
        ubuf = u
        return u
    }
}

// MARK: - SwiftUI

struct GPUHeroRepresentable: NSViewRepresentable {
    let live: Live<GPUState>
    let hover: ChipHeroHover
    func makeNSView(context: Context) -> GPUHeroView {
        let v = GPUHeroView(live: live)
        v.onHover = { [hover] k in hover.slot = k }
        WowCenter.shared.attach(v, hero: .gpu)
        return v
    }
    func updateNSView(_ v: GPUHeroView, context: Context) { v.setHovered(hover.slot) }
}

struct GPUHeroCard: View {
    let model: OverviewModel
    let wide: Bool
    var sceneHeight: CGFloat = 400
    @State private var hover = ChipHeroHover()
    var body: some View {
        let live = model.live.gpu
        let hs = hover.slot
        let cores = model.gpuCores
        StorageFrame(label: "\u{25C6} THIS MAC\u{2019}S GPU", trailing: cores.map { "\($0)-core GPU" }) {
            let centre = VStack(alignment: .leading, spacing: 0) {
                if HeroShot.on {
                    HeroBigLine {
                        Text(String(Int(live.value.busy.rounded()))).font(.system(size: 50, weight: .light)).foregroundStyle(.ink(0.96)).monospacedDigit()
                        Text("% busy").font(.system(size: 20, weight: .medium)).foregroundStyle(.ink(0.85))
                    }
                } else {
                    HeroBigLine {
                        WowLiveCount(live: live, size: 50) { String(Int($0.busy.rounded())) }
                        Text("% busy").font(.system(size: 20, weight: .medium)).foregroundStyle(.ink(0.85))
                    }
                }
                HeroValue(live: live, size: 14, weight: .regular, alpha: 0.65, width: 272, align: .left) { $0.verdict }.padding(.top, 2)
                HeroValue(live: live, size: 11, weight: .regular, alpha: 0.5, width: 272, align: .left) { s in
                    guard s.available, let c = s.cores else { return "" }
                    return "about \(Int(s.busy.rounded()))% of \(c) cores\u{2019} time"
                }.padding(.top, 3)
            }.allowsHitTesting(false)
            let scene = ChipHeroScene { GPUHeroRepresentable(live: live, hover: hover) }
            // The same ordered list the scene draws its sheets from, so hovering a legend row lights the matching sheet.
            let names = GPUHeroMap.sheets(apps: live.value.apps, busy: live.value.busy).filter { !$0.isRest && !$0.name.isEmpty }.map(\.name)   // never a pill without a name
            let named = names.count
            let legend = VStack(alignment: .leading, spacing: 0) {
                ForEach(0..<(named + 1), id: \.self) { i in
                    let lit = hs == i
                    HeroPill(lit: lit, dim: hs != nil && !lit) {
                        Circle().fill(Color(nsColor: Self.dot(i, rest: i == named))).frame(width: lit ? 11 : 9, height: lit ? 11 : 9)
                        Text(i == named ? "Everything else" : names[i]).font(.system(size: 12)).foregroundStyle(.ink(0.78)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    } trail: {
                        HeroValue(live: live, size: 12.5, mono: true, width: 44) { s in
                            let sh = GPUHeroMap.sheets(apps: s.apps, busy: s.busy)
                            if i == named { return sh.last?.isRest == true ? GPUText.percent(sh.last!.percent) : "" }
                            return sh.first { !$0.isRest && $0.name == names[i] }.map { GPUText.percent($0.percent) } ?? ""
                        }
                    }
                    .onHover { on in if on { hover.slot = i } else if hover.slot == i { hover.slot = nil } }
                }
                HeroValue(live: live, size: 11, weight: .regular, alpha: 0.5, width: 272, align: .left) { s in
                    [s.memInUse.map { GPUText.bytes($0) }, s.freqMHz.map { GPUText.mhz($0) } ?? (s.busy < 1 ? "resting" : nil), s.watts.map { String(format: $0 >= 10 ? "%.1f W" : "%.2f W", $0) }].compactMap { $0 }.joined(separator: " \u{00B7} ")
                }.padding(.top, 8)
            }.frame(maxWidth: .infinity, alignment: .leading)
            HeroBody(wide: wide, sceneHeight: sceneHeight, spark: HeroSparks.gpu, summary: "GPU: \(Int(live.value.busy.rounded())) percent busy\(cores.map { ", \($0) cores" } ?? ""). Tiles are GPU cores, lit by load; sheets are the apps using it.") { centre } scene: { scene } legend: { legend }
        }
        .onAppear { WowCenter.shared.bindings[.gpu] = WowBindings.gpu(live: live, hover: hover) }
    }
    static func dot(_ i: Int, rest: Bool) -> NSColor {
        let c = GPUHeroView.color(i, rest: rest)
        return NSColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
    }
}
