import AppKit
import QuartzCore
import SwiftUI
import LucidCore
import LucidInsight
import LucidDesign

// Core Animation views of the Cooling card and the Fans page. The glyph turns by a CABasicAnimation on its layer (the render
// server runs it: the app does nothing per frame), and its speed is changed only when the rpm changes. Nothing here is a
// SwiftUI repeating animation: those re-render the whole page on every frame (measured: 24% CPU).

enum FanTone {
    /// Cool sky blue, readable on the dark page and on the light page.
    static let sky = Tokens.dynamic(dark: 0x6EB5FF, light: 0x1F63C9)
    static let hot = Tokens.dynamic(dark: 0xFF8A5C, light: 0xC2410C)
}

// MARK: - spinning fan glyph

@MainActor
final class FanGlyphView: NSView {
    private let rotor = CALayer()
    private let blades = CAShapeLayer(), hub = CAShapeLayer(), rim = CAShapeLayer()
    private weak var live: Live<CoolingState>?
    private var shownRev = -1.0
    /// Number of times the rotation was (re)started (tests).
    private(set) var restarts = 0
    var revPerSec: Double { max(0, shownRev) }

    init(live: Live<CoolingState>) {
        self.live = live
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.addSublayer(rim); layer?.addSublayer(rotor)
        rotor.addSublayer(blades); rotor.addSublayer(hub)
        rim.fillColor = nil; rim.lineWidth = 1.2
        setAccessibilityElement(true); setAccessibilityRole(.image)
        live.subscribe(self) { v, s in v.apply(s) }
        restyle()
        apply(live.value)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }

    private func restyle() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let c = FanTone.sky.resolvedCG(in: self)
        blades.fillColor = c.copy(alpha: 0.88)
        hub.fillColor = c
        rim.strokeColor = c.copy(alpha: 0.35)
        CATransaction.commit()
    }

    /// The blades as one path: five curved blades round a hub, drawn for a unit radius and scaled by the layer size.
    static func bladesPath(radius r: CGFloat, center: CGPoint = .zero, count: Int = 5) -> CGPath {
        func pt(_ rr: CGFloat, _ a: CGFloat) -> CGPoint { CGPoint(x: rr * r * cos(a), y: rr * r * sin(a)) }
        let one = CGMutablePath()
        one.move(to: pt(0.16, -0.35))
        one.addCurve(to: pt(0.93, 0.18), control1: pt(0.50, -0.62), control2: pt(0.90, -0.30))
        one.addCurve(to: pt(0.16, 0.50), control1: pt(0.98, 0.80), control2: pt(0.52, 0.98))
        one.closeSubpath()
        let all = CGMutablePath()
        for k in 0..<count { all.addPath(one, transform: CGAffineTransform(rotationAngle: CGFloat(k) * 2 * .pi / CGFloat(count)).concatenating(CGAffineTransform(translationX: center.x, y: center.y))) }
        return all
    }

    override func layout() {
        super.layout()
        let r = min(bounds.width, bounds.height) / 2
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        rim.frame = bounds; rim.path = CGPath(ellipseIn: CGRect(x: c.x - r + 0.8, y: c.y - r + 0.8, width: 2 * r - 1.6, height: 2 * r - 1.6), transform: nil)
        rotor.bounds = CGRect(x: 0, y: 0, width: 2 * r, height: 2 * r); rotor.position = c
        for l in [blades, hub] { l.bounds = rotor.bounds; l.position = CGPoint(x: r, y: r) }
        blades.path = Self.bladesPath(radius: r * 0.84, center: CGPoint(x: r, y: r))
        hub.path = CGPath(ellipseIn: CGRect(x: r - r * 0.16, y: r - r * 0.16, width: r * 0.32, height: r * 0.32), transform: nil)
        CATransaction.commit()
        shownRev = -1; apply(live?.value ?? .none)   // a new size or window: set the rotation again
    }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); shownRev = -1; apply(live?.value ?? .none) }

    func apply(_ s: CoolingState) {
        setAccessibilityLabel(s.hasFans ? "Fan, \(s.rpmText) rpm" : "No fans")
        let target = (s.hasFans && OVFlags.spins && window != nil) ? CoolingText.spinRevPerSec(rpm: s.rpm) : 0
        let tol = max(0.03, shownRev * 0.04)
        guard abs(target - shownRev) > tol || (target == 0) != (shownRev <= 0) else { return }
        shownRev = target
        restarts += 1
        // Continue from the angle the rotor shows now: no jump when the speed changes.
        var from = 0.0
        if let p = rotor.presentation()?.value(forKeyPath: "transform.rotation.z") as? Double { from = p }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        rotor.removeAnimation(forKey: "spin")
        rotor.setValue(from, forKeyPath: "transform.rotation.z")
        if target > 0 {
            let a = CABasicAnimation(keyPath: "transform.rotation.z")
            a.fromValue = from; a.toValue = from - 2 * Double.pi      // clockwise on screen
            a.duration = 1 / target; a.repeatCount = .infinity; a.isRemovedOnCompletion = false
            a.timingFunction = CAMediaTimingFunction(name: .linear)
            rotor.add(a, forKey: "spin")
        }
        CATransaction.commit()
    }
}

struct FanGlyph: NSViewRepresentable {
    let live: Live<CoolingState>
    func makeNSView(context: Context) -> FanGlyphView { FanGlyphView(live: live) }
    func updateNSView(_ v: FanGlyphView, context: Context) { OVCount.hit("upd:FanGlyph") }
}

// MARK: - one fan's bar: minimum ... maximum, a fill at the actual speed, a tick at the target

@MainActor
final class FanBarView: OVTipView {
    private let track = CALayer(), fill = CALayer(), tick = CALayer()
    private weak var live: Live<CoolingState>?
    private let index: Int
    private(set) var fraction = 0.0
    private(set) var tickFraction: Double?

    init(live: Live<CoolingState>, index: Int) {
        self.live = live; self.index = index
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        track.cornerRadius = 3; fill.cornerRadius = 3; tick.cornerRadius = 1
        layer?.addSublayer(track); layer?.addSublayer(fill); layer?.addSublayer(tick)
        setAccessibilityElement(true); setAccessibilityRole(.levelIndicator)
        restyle()
        live.subscribe(self) { v, s in v.apply(s, animated: OVFlags.animates) }
        apply(live.value, animated: false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }

    private func restyle() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        track.backgroundColor = Palette.ink(0.14).resolvedCG(in: self)
        fill.backgroundColor = FanTone.sky.resolvedCG(in: self)
        tick.backgroundColor = Palette.ink(0.9).resolvedCG(in: self)
        CATransaction.commit()
    }

    func apply(_ s: CoolingState, animated: Bool) {
        guard index < s.fans.count else { fraction = 0; tickFraction = nil; relayout(animated: false); return }
        let f = s.fans[index]
        fraction = f.effort
        tickFraction = f.target.map { f.max > f.min ? min(1, max(0, ($0 - f.min) / (f.max - f.min))) : 0 }
        setAccessibilityLabel("Fan \(index + 1)")
        setAccessibilityValue("\(CoolingText.rpm(f.actual)) rpm, between \(CoolingText.rpm(f.min)) and \(CoolingText.rpm(f.max))")
        tipText = { [weak self] _ in
            guard let self, let st = self.live?.value, self.index < st.fans.count else { return nil }
            let f = st.fans[self.index]
            var t = "Fan \(self.index + 1): \(CoolingText.rpm(f.actual)) rpm. Idle \(CoolingText.rpm(f.min)), top \(CoolingText.rpm(f.max)) rpm."
            if let tg = f.target { t += " macOS asks for \(CoolingText.rpm(tg)) rpm (the tick)." }
            return t
        }
        relayout(animated: animated)
    }

    private func relayout(animated: Bool) {
        let w = bounds.width, h = bounds.height
        CATransaction.begin()
        if animated { CATransaction.setAnimationDuration(0.6) } else { CATransaction.setDisableActions(true) }
        track.frame = CGRect(x: 0, y: 0, width: w, height: h)
        fill.frame = CGRect(x: 0, y: 0, width: max(h, w * CGFloat(fraction)), height: h)
        tick.isHidden = tickFraction == nil
        if let t = tickFraction { tick.frame = CGRect(x: min(w - 2, max(0, w * CGFloat(t) - 1)), y: -2, width: 2, height: h + 4) }
        CATransaction.commit()
        tipRects = [bounds]
    }
    override func layout() { super.layout(); relayout(animated: false) }
}

struct FanBar: NSViewRepresentable {
    let live: Live<CoolingState>
    let index: Int
    func makeNSView(context: Context) -> FanBarView { FanBarView(live: live, index: index) }
    func updateNSView(_ v: FanBarView, context: Context) { OVCount.hit("upd:FanBar") }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FanBarView, context: Context) -> CGSize? { CGSize(width: proposal.width ?? 100, height: 6) }
}
