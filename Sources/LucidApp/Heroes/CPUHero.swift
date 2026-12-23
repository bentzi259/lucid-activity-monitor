import AppKit
import SwiftUI
import LucidCore
import LucidDesign
import LucidInsight

/// The CPU hero: the chip package from above on the crystal floor. Every motion is a real number: the topology (clusters, cores, L2) is read from
/// sysctl, each core's glass column is as tall as that core's load, the packets on the fabric flow at a rate from the total load, the heat above
/// a cluster rises with that cluster's average load. Per frame only a uniform array is written.
@MainActor
final class CPUHeroView: ChipHeroView {
    @MainActor static weak var last: CPUHeroView?
    private(set) var topology: CPUTopology
    private(set) var layout: CPULayout
    private(set) var cur: [Double], tgt: [Double]
    private var phase = 0.0, curDens = 0.0, tgtDens = 0.0
    var link: CPUSceneLink?
    private var tween = WowTween()     // loads and packet density glide with the shared curve and duration (WowMotion)

    init(topology: CPUTopology? = nil, live: Live<[Double]>? = nil) {
        let topo = topology ?? CPUTopology.read()
        self.topology = topo; layout = CPULayout.make(topo)
        cur = [Double](repeating: 0, count: layout.cores.count); tgt = cur
        super.init(frame: .zero)
        setup()
        if let live { live.subscribe(self) { v, l in v.setLoads(host: l) }; setLoads(host: live.value, animated: false) }
        Self.last = self
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: data in

    func setLoads(host: [Double], animated: Bool = true) {
        tgt = CPUHeroMap.renderLoads(host, layout: layout)
        tgtDens = CPUHeroMap.packetDensity(tgt)
        if !animated { cur = tgt; curDens = tgtDens }
        tween.start(from: cur + [curDens], to: tgt + [tgtDens], animated: animated)
        noteSample(); wake(1.4)
    }
    var averages: [Double] { CPUHeroMap.clusterAverages(cur, layout: layout) }

    override func makeRenderer() -> ChipHeroRenderer? { ChipHeroRenderer(source: CPUHeroShader.source, name: "cpu") }
    /// No words are baked into the picture: every label is 2D text (CPUOverlay).
    override func atlas() -> HeroAtlas { HeroAtlas(items: []) }

    override func settleNow() { cur = tgt; curDens = tgtDens; tween.start(from: cur + [curDens], to: tgt + [tgtDens], animated: false) }
    override var easing: Bool { zip(cur, tgt).contains { abs($0 - $1) > 0.004 } || abs(curDens - tgtDens) > 0.004 }
    override var flowing: Bool { curDens > 0.001 }

    override func advance(dt: Double, ambient: Double) {
        if tween.active { tween.step(dt: dt); cur = Array(tween.value.dropLast()); curDens = tween.value[tween.value.count - 1] }
        phase += dt * (0.10 + 0.45 * curDens) * ambient
        let away = wow.cam.engaged || wow.cam.moving
        if let l = link, l.camActive != away { l.camActive = away }
    }

    // MARK: hit test

    /// 100 + k for core k; a cluster index when the pointer is on a cluster's slab but not on a cell; nil elsewhere.
    static let coreSlot = 100
    override var discRadius: CGFloat { wow.cam.radius(CPUGeometry.disc(bounds.size).R) }
    override var discCentre: CGPoint { wow.cam.centre(CPUGeometry.disc(bounds.size).centre, in: bounds.size) }
    override func slot(at p: NSPoint) -> Int? {
        let c = discCentre
        guard let q = StorageDiscMap.unproject(dx: Double(p.x - c.x), dy: Double(p.y - c.y), R: Double(discRadius), y: CPULayout.labelY, elev: CPUGeometry.elev, camD: CPUGeometry.camD) else { return nil }
        if let k = CPUGeometry.core(atX: q.x, z: q.z, in: layout) { return Self.coreSlot + k }
        return Self.cluster(at: q.x, q.z, layout)
    }
    static func cluster(at x: Double, _ z: Double, _ l: CPULayout) -> Int? {
        l.clusters.firstIndex { x >= $0.x0 - 0.012 && x <= $0.x1 + 0.012 && z >= $0.z0 - 0.034 && z <= $0.l2z1 + 0.014 }
    }

    // MARK: drawing

    private var ubuf: [Float] = []
    override func uniforms(width: Int, height: Int) -> [Float] {
        let s = Float(width) / Float(max(1, bounds.width))
        var u = takeUniforms(&ubuf, count: CPUHeroShader.uniformCount)
        u[0] = Float(width); u[1] = Float(height); u[2] = Float(discCentre.x) * s; u[3] = Float(discCentre.y) * s; u[4] = Float(discRadius) * s
        u[5] = Float(t); u[6] = dark ? 1 : 0; u[7] = s
        u[8] = Float(cur.isEmpty ? 0 : cur.reduce(0, +) / Double(cur.count)); u[9] = Float(phase.truncatingRemainder(dividingBy: 1000)); u[10] = Float(curDens)
        u[11] = Float(hovered.flatMap { $0 < Self.coreSlot ? $0 : nil } ?? -1); u[12] = Float(hovS); u[13] = Float(layout.clusters.count); u[14] = Float(layout.cores.count)
        u[15] = Float(hovered.flatMap { $0 >= Self.coreSlot ? $0 - Self.coreSlot : nil } ?? -1)
        let avg = CPUHeroMap.clusterAverages(cur, layout: layout)
        for (i, c) in layout.clusters.enumerated() {
            let o = 16 + 8 * i
            u[o] = Float(c.x0); u[o + 1] = Float(c.x1); u[o + 2] = Float(c.z0); u[o + 3] = Float(c.z1); u[o + 4] = Float(avg[i]); u[o + 6] = Float(c.l2z0); u[o + 7] = Float(c.l2z1)
        }
        for (k, c) in layout.cores.enumerated() {
            let o = 64 + 4 * k
            u[o] = Float(c.x); u[o + 1] = Float(c.z); u[o + 2] = Float(cur[k]); u[o + 3] = Float(c.cluster)
        }
        ubuf = u
        return u
    }

    // shots
    func shotSet(host: [Double]) { setLoads(host: host, animated: false) }
}

// MARK: - SwiftUI

struct CPUHeroRepresentable: NSViewRepresentable {
    let live: Live<[Double]>
    let hover: ChipHeroHover
    var link: CPUSceneLink? = nil
    func makeNSView(context: Context) -> CPUHeroView {
        let v = CPUHeroView(live: live)
        v.link = link
        v.onHover = { [hover] k in hover.slot = k }
        WowCenter.shared.attach(v, hero: .cpu)
        return v
    }
    func updateNSView(_ v: CPUHeroView, context: Context) { v.setHovered(hover.slot) }
}

/// Shots only: a rendered picture instead of the live Metal view (SwiftUI's ImageRenderer cannot host an NSView).
@MainActor enum HeroShot {
    @MainActor static var on = false
    @MainActor static var provider: (@MainActor (CGSize) -> CGImage?)?
}

struct ChipHeroScene<Live: View>: View {
    @ViewBuilder var live: Live
    var body: some View {
        if let p = HeroShot.provider {
            GeometryReader { g in if let img = p(g.size) { Image(decorative: img, scale: 2).resizable() } }
        } else { live }
    }
}

/// A live value as text; in shots a plain Text (ImageRenderer cannot draw the Core Animation views).
struct HeroValue<T: Equatable>: View {
    let live: Live<T>
    var size: CGFloat = 13
    var weight: NSFont.Weight = .medium
    var mono = false
    var alpha: CGFloat = 0.85
    var width: CGFloat = 80
    var align: NSTextAlignment = .right
    let format: (T) -> String
    private var fs: CGFloat { mono ? (size >= 12 ? 12 : size) : size }
    private var fa: CGFloat { mono && alpha > 0.6 ? 0.92 : alpha }
    var body: some View {
        if HeroShot.on {
            Text(format(live.value)).font(.system(size: fs, weight: Font.Weight(weight), design: mono ? .monospaced : .default)).foregroundStyle(.ink(fa)).lineLimit(mono ? 1 : nil).fixedSize(horizontal: mono, vertical: false)
                .frame(width: width, alignment: align == .right ? .trailing : .leading)
        } else {
            LiveText(live: live, style: OVTextStyle(size: fs, weight: weight, mono: mono, alpha: fa, align: align), width: width, format: format)
        }
    }
}
extension Font.Weight { init(_ w: NSFont.Weight) { self = w == .light ? .light : (w == .medium ? .medium : (w == .semibold ? .semibold : (w == .bold ? .bold : .regular))) } }

struct HeroPill<Lead: View, Trail: View>: View {
    var lit = false
    var dim = false
    @ViewBuilder var lead: Lead
    @ViewBuilder var trail: Trail
    var body: some View {
        HStack(spacing: 8) { lead; Spacer(minLength: 8); trail }
            .padding(.vertical, 4).padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.ink(lit ? 0.10 : 0)))
            .overlay(alignment: .bottom) { Rectangle().fill(Color.ink(0.07)).frame(height: 1) }
            .opacity(dim ? 0.62 : 1)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)   // hover only: no button trait
    }
}

/// Holds the overlay model of a card across body evaluations (created on first use, once).
@MainActor private final class CPUOverlayBox { var model: CPUOverlayModel? }

struct CPUHeroCard: View {
    let model: OverviewModel
    let wide: Bool
    var topology: CPUTopology = CPUTopology.system
    var sceneHeight: CGFloat = 400
    @State private var hover = ChipHeroHover()
    @State private var link = CPUSceneLink()
    @State private var box = CPUOverlayBox()
    /// From this page width the text column sits beside the scene; narrower, the scene takes the full width (the cells must stay readable).
    static let wideMin: CGFloat = 980
    /// Wide: the shared hero height. Stacked: as tall as the scene needs for the die to fill the width (R = 0.74 w needs h >= 0.46 w).
    static func sceneHeight(width: CGFloat, pageHeight: CGFloat) -> CGFloat {
        width >= wideMin ? HeroMetrics.sceneHeight(wide: true, pageHeight: pageHeight) : max(340, min(470, ((width - 44) * 0.5).rounded()))
    }
    /// Shots only: a core or cluster slot lit as if the pointer were on it.
    @MainActor static var shotHover: Int?
    var body: some View {
        let topo = topology
        let layout = CPULayout.make(topo)
        let clusters = Array(topo.clusters.prefix(CPULayout.maxClusters))
        let hs = hover.slot
        let overlayModel: CPUOverlayModel = { if let m = box.model { return m }; let m = CPUOverlayModel(live: model.live.coreLoads, layout: layout); box.model = m; if let h = Self.shotHover { hover.slot = h }; return m }()
        StorageFrame(label: "\u{25C6} THIS MAC\u{2019}S CPU", trailing: topo.brand.isEmpty ? nil : topo.brand + " \u{00B7} \(topo.totalCores) cores") {
            let centre = VStack(alignment: .leading, spacing: 0) {
                HeroBigLine {
                    if HeroShot.on {
                        Text(model.live.coresUsed.value.map { String(format: "%.1f", $0) } ?? "\u{2013}").font(.system(size: 50, weight: .light)).foregroundStyle(.ink(0.96)).monospacedDigit()
                    } else {
                        WowLiveCount(live: model.live.coresUsed, size: 50) { $0.map { String(format: "%.1f", $0) } ?? "\u{2013}" }
                    }
                    Text("of \(topo.totalCores) cores busy").font(.system(size: 20, weight: .medium)).foregroundStyle(.ink(0.85))
                }
                Text("Each cell is one core: the fill is how busy it is, the line its last minute.").font(.system(size: 14)).foregroundStyle(.ink(0.75)).lineLimit(3).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
            }.allowsHitTesting(false)
            let scene = ZStack {
                ChipHeroScene { CPUHeroRepresentable(live: model.live.coreLoads, hover: hover, link: link) }
                CPUOverlay(topology: topo, layout: layout, model: overlayModel, hover: hover, link: link)
            }
            let legend = VStack(alignment: .leading, spacing: 0) {
                ForEach(model.rowsCPU.prefix(3)) { r in
                    HeroPill(dim: hs != nil) {
                        AppIcon(path: r.bundlePath)
                        Text(r.name).font(.system(size: 12)).foregroundStyle(.ink(0.78)).lineLimit(1)
                    } trail: {
                        HeroValue(live: model.live.rank[.cpu]!, size: 12.5, mono: true, width: 84) { find($0, r.id)?.text ?? "" }
                    }
                }
                if model.rowsCPU.isEmpty { Text("Nothing is using the CPU right now").font(.system(size: 12)).foregroundStyle(.ink(0.55)) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            HeroBody(wide: wide, sceneHeight: sceneHeight, spark: HeroSparks.cpu, columnWidth: 248, summary: "CPU: \(topo.brand) with \(topo.totalCores) cores, \(clusters.map { "\($0.name) \($0.cores)" }.joined(separator: ", ")). Each cell is one core, filled to its load.") { centre } scene: { scene } legend: { legend }
        }
        .onAppear { WowCenter.shared.bindings[.cpu] = WowBindings.cpu(live: model.live.coreLoads, topology: topo, hover: hover) }
    }
}
