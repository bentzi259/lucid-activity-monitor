import AppKit
import SwiftUI
import LucidCore
import LucidDesign

/// What a hero shows as its 60 s trend (bottom-left of the text column, where the card used to be empty).
struct HeroSparkSpec {
    let live: Live<[Double]>
    let color: NSColor
    var capacity = 30
    var fixedMax: Double? = nil
    var seconds = 60
    let label: String
}

/// Sizes shared by every hero: the card is about half of the page (50-55%, at least 360 pt) so the table below keeps its first rows; the
/// scene takes the full card height and everything the narrow text and legend columns leave.
enum HeroMetrics {
    static let textColumn: CGFloat = 288
    /// Page width from which the hero is [one side column | scene]; narrower pages stack text, scene and legend.
    static let wideMin: CGFloat = 780
    /// A sparkline needs at least this many samples before it is drawn.
    static let sparkMinSamples = 10
    /// The same horizontal inset on every page (the page title row is gone; the cards start 20 pt from the sidebar).
    static let pageInset: CGFloat = 20
    /// Card chrome around the body: label row (24) + gap (10) + inner padding 15 top and bottom.
    static let chromeTop: CGFloat = 49, chromeBottom: CGFloat = 15
    static var chrome: CGFloat { chromeTop + chromeBottom }
    /// Height of the hero body for a page of `pageHeight` points (the whole card is this plus `chrome`).
    static func sceneHeight(wide: Bool, pageHeight: CGFloat?) -> CGFloat {
        guard let h = pageHeight, h > 0 else { return wide ? 420 : 300 }
        if wide { return max(360 - chrome, min(620 - chrome, (h * 0.56).rounded() - chrome)) }
        return min(420, max(260, (h * 0.50 - 40).rounded()))
    }
    /// The least host height of a page-filling hero (a window at its minimum size): the text column and legend still fit, the scene is small.
    static let minFillHost: CGFloat = TableContainerView.minHeroHost
    /// Narrow hero: card chrome (64) + the text block above the scene (126). The scene is what is left, so a small host never overflows into the table below.
    static let narrowOverhead: CGFloat = 190
    /// Body height inside a host view of `hostHeight` (the page-filling heroes of Memory, Network, Apps, Processes).
    static func fillBody(wide: Bool, hostHeight g: CGFloat) -> CGFloat {
        wide ? min(620 - chrome, max(minFillHost - chrome, g - chrome - 4)) : min(420, max(80, g - narrowOverhead))
    }
    /// The host height of a page-filling hero: 53% of the page, 360...620 pt (narrow: at most 440).
    static func hostHeight(wide: Bool, pageHeight h: CGFloat) -> CGFloat {
        wide ? max(360, min(620, (h * 0.56).rounded())) : min(520, max(300, h * 0.45))
    }
}

extension View {
    /// The scene is bigger than its box on purpose: the decorative platter runs off the edges, so the outer ~7% fades to nothing (an
    /// alpha mask) and the cut looks intended. The subject itself is kept inside the unfaded middle.
    /// `topSafe`: height at the top (the card's label row, which the wide scene extends behind) that is cleared outright, then a 22 pt ramp,
    /// so no beam, particle or glow ever touches the header text.
    func heroFade(topSafe: CGFloat = 0) -> some View {
        mask(VStack(spacing: 0) { Color.clear.frame(height: topSafe); LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: topSafe > 0 ? 22 : 0); Color.black })
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.07), .init(color: .black, location: 0.93), .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing))
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.06), .init(color: .black, location: 0.86), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
    }
}

/// the chip the page headers name (for example "Apple M5 Max · 18 cores"), read once.
@MainActor
enum HeroHW {
    static let chip: String = { let t = CPUTopology.system; return t.brand.isEmpty ? "This Mac" : t.brand + " \u{00B7} \(t.totalCores) cores" }()
}

/// One line "big number + unit": side by side when they fit the column, the unit under the number when they do not.
struct HeroBigLine<C: View>: View {
    @ViewBuilder var content: C
    var body: some View { HeroBigLineLayout { content } }
}
struct HeroBigLineLayout: SwiftUI.Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: SwiftUI.LayoutSubviews, cache: inout ()) -> CGSize {
        let sz = subviews.map { $0.sizeThatFits(.unspecified) }
        let sum = sz.reduce(0) { $0 + $1.width } + 8 * CGFloat(max(0, sz.count - 1))
        if fits(proposal.width, sum) { return CGSize(width: sum, height: sz.map(\.height).max() ?? 0) }
        return CGSize(width: min(proposal.width ?? 0, sz.map(\.width).max() ?? 0), height: sz.reduce(0) { $0 + $1.height })
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: SwiftUI.LayoutSubviews, cache: inout ()) {
        let sz = subviews.map { $0.sizeThatFits(.unspecified) }
        let sum = sz.reduce(0) { $0 + $1.width } + 8 * CGFloat(max(0, sz.count - 1))
        if fits(proposal.width, sum) {
            let base = zip(subviews, sz).map { $0.0.dimensions(in: .unspecified)[.firstTextBaseline] }.max() ?? 0
            var x = b.minX
            for (i, v) in subviews.enumerated() {
                let d = v.dimensions(in: .unspecified)
                v.place(at: CGPoint(x: x, y: b.minY + base - d[.firstTextBaseline]), anchor: .topLeading, proposal: ProposedViewSize(sz[i]))
                x += sz[i].width + 8
            }
        } else {
            var y = b.minY
            for (i, v) in subviews.enumerated() {
                v.place(at: CGPoint(x: b.minX, y: y), anchor: .topLeading, proposal: ProposedViewSize(width: b.width, height: sz[i].height))
                y += sz[i].height
            }
        }
    }
    private func fits(_ w: CGFloat?, _ need: CGFloat) -> Bool { w == nil || need <= w! + 0.5 }
}

/// Wide: [text column | scene | legend]; the scene bleeds to the card's top, bottom and sides of the neighbours, so it has the whole card height;
/// the text hugs its content with the 60 s sparkline right under it, so text never lies over the 3D geometry. Narrow: text, scene, legend stacked.
struct HeroBody<Centre: View, SceneV: View, Legend: View>: View {
    let wide: Bool
    let sceneHeight: CGFloat
    var spark: HeroSparkSpec? = nil
    var columnWidth: CGFloat = HeroMetrics.textColumn
    /// VoiceOver description of the picture, built from the page's own numbers (the Metal view itself is not an accessibility element).
    var summary: String = ""
    @ViewBuilder var centre: Centre
    @ViewBuilder var scene: SceneV
    @ViewBuilder var legend: Legend

    var body: some View {
        if wide {
            GeometryReader { geo in
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 0) {
                        centre.padding(.top, 8)
                        sparkView.padding(.top, 14)
                        legend.padding(.top, 14)
                        Spacer(minLength: 0)
                    }
                    .frame(width: geo.size.width < 1000 - 80 ? min(columnWidth, 248) : columnWidth, height: sceneHeight, alignment: .topLeading).clipped()
                    sceneA11y.frame(maxWidth: .infinity)
                        .frame(height: sceneHeight + HeroMetrics.chrome)
                        .heroFade(topSafe: HeroMetrics.chromeTop - 12)
                        .padding(.top, -HeroMetrics.chromeTop).padding(.bottom, -HeroMetrics.chromeBottom)
                }
            }
            .frame(height: sceneHeight)
        } else {
            VStack(spacing: 8) {
                centre.frame(maxWidth: .infinity, alignment: .leading)
                sparkView
                sceneA11y.frame(height: sceneHeight).heroFade().padding(.horizontal, -15)
                legend
            }
        }
    }

    @ViewBuilder private var sceneA11y: some View {
        if summary.isEmpty { scene } else {
            scene.accessibilityElement(children: .ignore).accessibilityLabel(summary).accessibilityAddTraits(.isImage)
        }
    }

    @ViewBuilder private var sparkView: some View {
        if let s = spark { HeroSparkView(spec: s) }
    }
}

/// Re-renders only when the history crosses the 10-sample line (an empty or one-point chart is not drawn at all).
@MainActor @Observable
final class SparkGate {
    var ready: Bool
    @ObservationIgnored private var sub: AnyObject? = nil
    init(live: Live<[Double]>) {
        ready = live.value.count >= HeroMetrics.sparkMinSamples
        live.subscribe(self) { g, v in let r = v.count >= HeroMetrics.sparkMinSamples; if r != g.ready { g.ready = r } }
    }
}

/// The 60 s trend of a hero: the column's full width, 40 pt high, drawn from the model's running history (so it is full the moment the
/// page opens) and left out entirely under 10 samples.
struct HeroSparkView: View {
    let spec: HeroSparkSpec
    @State private var gate: SparkGate
    init(spec: HeroSparkSpec) { self.spec = spec; _gate = State(initialValue: SparkGate(live: spec.live)) }
    var body: some View {
        if gate.ready {
            VStack(alignment: .leading, spacing: 3) {
                LiveSparkline(live: spec.live, color: spec.color, capacity: spec.capacity, fixedMax: spec.fixedMax, label: spec.label, height: 40)
                    .frame(maxWidth: .infinity).frame(height: 40)
                Text("last \(spec.seconds == 60 ? "60 s" : "\(spec.seconds / 60) min")").font(.system(size: TypeScale.labelSize, design: .monospaced)).foregroundStyle(.ink(0.55))
            }
        }
    }
}

/// The sparklines of the page heroes, read from the app's one OverviewModel (set when it is created).
@MainActor
enum HeroSparks {
    static weak var live: OVLive?
    static var cpu: HeroSparkSpec? { live.map { HeroSparkSpec(live: $0.cpuHist, color: Tokens.cpu, fixedMax: 1, label: "CPU busy share, last 60 seconds") } }
    static var memory: HeroSparkSpec? { live.map { HeroSparkSpec(live: $0.memHist, color: Tokens.memory, fixedMax: 1, label: "Memory in use, last 60 seconds") } }
    static var energy: HeroSparkSpec? { live.map { HeroSparkSpec(live: $0.powerHist, color: Tokens.energy, label: "System power, last 60 seconds") } }
    static var gpu: HeroSparkSpec? { live.map { HeroSparkSpec(live: $0.gpuUtilHist, color: Tokens.gpu, capacity: OverviewModel.gpuHistLen, fixedMax: 1, seconds: 600, label: "GPU busy share, last 10 minutes") } }
    static var network: HeroSparkSpec? { live.map { HeroSparkSpec(live: $0.netInHist, color: Tokens.network, label: "Download rate, last 60 seconds") } }
    static var fans: HeroSparkSpec? { live.map { HeroSparkSpec(live: $0.fanHist, color: FanTone.sky, capacity: OverviewModel.fanHistLen, fixedMax: 1, seconds: 600, label: "Fan speed, last 10 minutes") } }
}

// MARK: - placeholder shimmer (before the first sample)

/// A Core Animation shimmer (one CAGradientLayer, one CABasicAnimation on the compositor): no SwiftUI repeating animation, so
/// nothing re-renders while it runs. Still (no animation) under Reduce Motion.
final class ShimmerNSView: NSView {
    private let grad = CAGradientLayer()
    private let radius: CGFloat
    init(radius: CGFloat) {
        self.radius = radius
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius; layer?.masksToBounds = true
        grad.startPoint = CGPoint(x: 0, y: 0.5); grad.endPoint = CGPoint(x: 1, y: 0.5)
        grad.locations = [0, 0.5, 1]
        layer?.addSublayer(grad)
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func restyle() {
        let c = Palette.ink(0.07).resolvedCG(in: self), h = Palette.ink(0.16).resolvedCG(in: self)
        grad.colors = [c, h, c]
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        grad.removeAllAnimations()
        guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let a = CABasicAnimation(keyPath: "locations")
        a.fromValue = [-0.6, -0.3, 0]; a.toValue = [1, 1.3, 1.6]
        a.duration = 1.2; a.repeatCount = .infinity
        grad.add(a, forKey: "shimmer")
    }
    override func layout() { super.layout(); CATransaction.begin(); CATransaction.setDisableActions(true); grad.frame = bounds; CATransaction.commit() }
}

struct ShimmerBlock: NSViewRepresentable {
    var radius: CGFloat = 8
    func makeNSView(context: Context) -> ShimmerNSView { ShimmerNSView(radius: radius) }
    func updateNSView(_ v: ShimmerNSView, context: Context) {}
}

/// "Reading the disk…" before the first sample: a quiet shimmering block with the same words for VoiceOver.
struct HeroReading: View {
    let what: String
    var body: some View {
        ShimmerBlock(radius: 12).frame(maxWidth: .infinity).frame(height: 120)
            .accessibilityLabel("Reading \(what)")
    }
}

/// The "(?)" at the top of a hero card: what the picture's encodings mean (the mono key line that used to sit under the sentence).
struct HeroKeyButton: View {
    let text: String
    @State private var shown = false
    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "questionmark.circle").font(.system(size: 12.5)).foregroundStyle(.ink(0.55))
        }
        .buttonStyle(.plain)
        .help("How to read this picture")
        .accessibilityLabel("How to read this picture")
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            Text(text).font(.system(size: 12)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true).frame(width: 240, alignment: .leading).padding(12)
        }
    }
}

/// True while the series has anything to draw: under 10 samples or flat at zero means an empty chart, which is not drawn.
@MainActor @Observable
final class HistoryActivityGate {
    var active: Bool
    @ObservationIgnored private let test: ([Double]) -> Bool
    init(live: Live<[Double]>, test: @escaping ([Double]) -> Bool) {
        self.test = test; active = test(live.value)
        live.subscribe(self) { g, v in let a = g.test(v); if a != g.active { g.active = a } }
    }
}
