import AppKit
import QuartzCore
import SwiftUI
import LucidCore
import LucidDesign
import LucidInsight

// Core Animation views of the GPU page and the GPU card. Per frame the app does nothing: tiles change opacity once per 2 s sample
// (the render server fades them), the shimmer is a CABasicAnimation on a layer, and nothing here is a SwiftUI repeating animation
// (those re-render the whole page on every frame: measured 24% CPU).

@MainActor enum GPUTone {
    /// The GPU's own colour (the sidebar row's green), readable on the dark page and on the light page.
    static let green = Tokens.gpu
    static let lit = NSColor(srgbRed: 0.28, green: 0.96, blue: 0.60, alpha: 1)
    static let hot = NSColor(srgbRed: 0.86, green: 1.0, blue: 0.93, alpha: 1)

    /// Tile colour for a busy share: green up to 60%, then brighter toward mint white (hot, not muddy).
    static func tile(busy: Double) -> NSColor {
        let f = CGFloat(min(1, max(0, (busy - 60) / 40)) * 0.8)
        return lit.blended(withFraction: f, of: hot) ?? lit
    }
}

// MARK: - the last 10 minutes: busy share and watts

/// Two lines on one time axis: the GPU's busy share (filled, 0 ... 100%) and its power in watts (its own scale, shown on the right).
/// A watt value of -1 means "not measured at that time" (power is read only while the Overview or this page is open): a gap, not a zero.
@MainActor
final class GPUTraceView: NSView {
    private let grid = CAShapeLayer(), fillGrad = CAGradientLayer(), fillMask = CAShapeLayer(), line = CAShapeLayer(), wattLine = CAShapeLayer()
    private var texts: [CATextLayer] = []
    private var util: [Double] = [], power: [Double] = []
    private let capacity: Int
    private weak var utilLive: Live<[Double]>?
    private weak var wattLive: Live<[Double]>?
    private var wattTop = 10.0
    private let leftMargin: CGFloat = 34, rightMargin: CGFloat = 42, bottomMargin: CGFloat = 16

    static let wattColor = Tokens.dynamic(dark: 0xFFB45C, light: 0xB45309)

    init(util uLive: Live<[Double]>, watts wLive: Live<[Double]>, capacity: Int = OverviewModel.gpuHistLen) {
        utilLive = uLive; wattLive = wLive; self.capacity = capacity
        super.init(frame: .zero)
        wantsLayer = true
        fillGrad.startPoint = CGPoint(x: 0.5, y: 1); fillGrad.endPoint = CGPoint(x: 0.5, y: 0)
        fillMask.fillColor = NSColor.white.cgColor
        fillGrad.mask = fillMask
        grid.fillColor = nil; grid.lineWidth = 0.6; grid.lineDashPattern = [2, 4]
        for l: CAShapeLayer in [line, wattLine] { l.fillColor = nil; l.lineJoin = .round; l.lineCap = .round }
        line.lineWidth = 1.8; wattLine.lineWidth = 1.4
        layer?.addSublayer(grid); layer?.addSublayer(fillGrad); layer?.addSublayer(wattLine); layer?.addSublayer(line)
        for _ in 0..<7 { let t = CATextLayer(); t.contentsScale = NSScreen.main?.backingScaleFactor ?? 2; t.actions = ["contents": NSNull(), "string": NSNull(), "position": NSNull(), "bounds": NSNull()]; layer?.addSublayer(t); texts.append(t) }
        util = uLive.value; power = wLive.value
        setAccessibilityElement(true); setAccessibilityRole(.image)
        setAccessibilityLabel("GPU busy share and power, last 10 minutes")
        uLive.subscribe(self) { v, x in v.util = x; v.redraw() }
        wLive.subscribe(self) { v, x in v.power = x; v.redraw() }
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle(); redraw() }

    private func restyle() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let g = GPUTone.green.resolvedCG(in: self)
        fillGrad.colors = [g.copy(alpha: 0.38)!, g.copy(alpha: 0.0)!]
        line.strokeColor = g
        wattLine.strokeColor = Self.wattColor.resolvedCG(in: self)
        grid.strokeColor = Palette.ink(0.14).resolvedCG(in: self)
        CATransaction.commit()
    }

    private func label(_ i: Int, _ s: String, x: CGFloat, y: CGFloat, w: CGFloat, align: CATextLayerAlignmentMode, color: NSColor) {
        let t = texts[i]
        let font = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .regular)
        t.string = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color.resolved(in: self)])
        t.alignmentMode = align
        t.frame = CGRect(x: x, y: y, width: w, height: 13)
    }

    private func redraw() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let plot = CGRect(x: leftMargin, y: bottomMargin, width: max(10, bounds.width - leftMargin - rightMargin), height: max(10, bounds.height - bottomMargin - 6))
        for l in [grid, fillMask, line, wattLine] { l.frame = bounds }
        fillGrad.frame = bounds
        let gp = CGMutablePath()
        for f in [0.0, 0.5, 1.0] { let y = plot.minY + plot.height * CGFloat(f); gp.move(to: CGPoint(x: plot.minX, y: y)); gp.addLine(to: CGPoint(x: plot.maxX, y: y)) }
        grid.path = gp
        let step = plot.width / CGFloat(capacity - 1)
        let x0 = plot.maxX - step * CGFloat(max(0, util.count - 1))
        func pt(_ i: Int, _ v: Double, _ top: Double) -> CGPoint { CGPoint(x: x0 + step * CGFloat(i), y: plot.minY + plot.height * CGFloat(min(1, max(0, v / top)))) }
        let lp = CGMutablePath(), fp = CGMutablePath()
        for (i, v) in util.enumerated() {
            let p = pt(i, v, 1)
            if i == 0 { lp.move(to: p); fp.move(to: CGPoint(x: p.x, y: plot.minY)); fp.addLine(to: p) } else { lp.addLine(to: p); fp.addLine(to: p) }
        }
        if util.count > 1 { fp.addLine(to: CGPoint(x: x0 + step * CGFloat(util.count - 1), y: plot.minY)); fp.closeSubpath() }
        line.path = util.count > 1 ? lp : nil; fillMask.path = util.count > 1 ? fp : nil
        // power: own scale, the next round number above the window's peak (at least 5 W)
        let peak = power.max() ?? 0
        wattTop = max(5, Self.niceTop(peak))
        let wp = CGMutablePath()
        var pen = false
        for (i, v) in power.enumerated() {
            if v < 0 { pen = false; continue }
            let p = pt(i, v, wattTop)
            if pen { wp.addLine(to: p) } else { wp.move(to: p); pen = true }
        }
        wattLine.path = power.contains { $0 >= 0 } ? wp : nil
        let dim = Palette.ink(0.45)
        label(0, "100%", x: 0, y: plot.maxY - 7, w: leftMargin - 5, align: .right, color: dim)
        label(1, "50%", x: 0, y: plot.midY - 7, w: leftMargin - 5, align: .right, color: dim)
        label(2, "0", x: 0, y: plot.minY - 7, w: leftMargin - 5, align: .right, color: dim)
        let wc = Self.wattColor.withAlphaComponent(0.85)
        label(3, "\(Int(wattTop)) W", x: plot.maxX + 5, y: plot.maxY - 7, w: rightMargin - 5, align: .left, color: wc)
        label(4, "0 W", x: plot.maxX + 5, y: plot.minY - 7, w: rightMargin - 5, align: .left, color: wc)
        label(5, "10 min ago", x: plot.minX, y: 0, w: 80, align: .left, color: dim)
        label(6, "now", x: plot.maxX - 40, y: 0, w: 40, align: .right, color: dim)
    }

    /// 7.3 -> 10, 12 -> 20, 33 -> 50, 70 -> 100 (1, 2, 5 steps).
    static func niceTop(_ v: Double) -> Double {
        guard v > 0 else { return 0 }
        var m = 1.0
        while m * 10 <= v { m *= 10 }
        for k in [1.0, 2.0, 5.0, 10.0] where m * k >= v * 1.05 { return m * k }
        return m * 10
    }

    override func layout() { super.layout(); redraw() }
}

struct GPUTrace: NSViewRepresentable {
    let util: Live<[Double]>, watts: Live<[Double]>
    var height: CGFloat = 150
    func makeNSView(context: Context) -> GPUTraceView { GPUTraceView(util: util, watts: watts) }
    func updateNSView(_ v: GPUTraceView, context: Context) { OVCount.hit("upd:GPUTrace") }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: GPUTraceView, context: Context) -> CGSize? { CGSize(width: proposal.width ?? 300, height: height) }
}

// MARK: - the Overview card's GPU ring (a small, quiet echo of the chip)

/// A thin ring whose lit arc is the busy share: the card's glanceable form. A single CAShapeLayer strokeEnd; nothing per frame.
@MainActor
final class GPURingView: NSView {
    private let track = CAShapeLayer(), arc = CAShapeLayer(), glow = CAShapeLayer()
    private weak var live: Live<GPUState>?
    init(live: Live<GPUState>) {
        self.live = live
        super.init(frame: .zero)
        wantsLayer = true
        for l in [track, arc, glow] { l.fillColor = nil; l.lineCap = .round }
        track.lineWidth = 5; arc.lineWidth = 5; glow.lineWidth = 11
        layer?.addSublayer(track); layer?.addSublayer(glow); layer?.addSublayer(arc)
        restyle()
        setAccessibilityElement(true); setAccessibilityRole(.image)
        live.subscribe(self) { v, s in v.apply(s) }
        apply(live.value)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }
    private func restyle() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        track.strokeColor = Palette.ink(0.10).resolvedCG(in: self)
        arc.strokeColor = arcColor(live?.value.busy ?? 0)
        glow.strokeColor = GPUTone.green.resolvedCG(in: self).copy(alpha: 0.25)
        CATransaction.commit()
    }
    /// The mint tile colour glows on the dark page but has little contrast on the light one, where the page's own green is used.
    private func arcColor(_ busy: Double) -> CGColor {
        Palette.isDark(effectiveAppearance) ? GPUTone.tile(busy: busy).cgColor : GPUTone.green.resolvedCG(in: self)
    }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let r = min(bounds.width, bounds.height) / 2 - 7
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        // start at the top, clockwise on screen
        let p = CGMutablePath(); p.addArc(center: c, radius: r, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        for l in [track, arc, glow] { l.frame = bounds; l.path = p }
        CATransaction.commit()
    }
    func apply(_ s: GPUState) {
        setAccessibilityLabel(s.available ? "GPU \(s.busyText)" : "GPU not readable")
        CATransaction.begin()
        if OVFlags.animates && window != nil { CATransaction.setAnimationDuration(0.7) } else { CATransaction.setDisableActions(true) }
        track.strokeEnd = 1
        arc.strokeEnd = CGFloat(s.available ? max(0.012, s.ratio) : 0)
        glow.strokeEnd = arc.strokeEnd
        arc.strokeColor = arcColor(s.busy)
        CATransaction.commit()
    }
}

struct GPURing: NSViewRepresentable {
    let live: Live<GPUState>
    func makeNSView(context: Context) -> GPURingView { GPURingView(live: live) }
    func updateNSView(_ v: GPURingView, context: Context) { OVCount.hit("upd:GPURing") }
}
