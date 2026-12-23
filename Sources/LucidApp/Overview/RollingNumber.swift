import AppKit
import QuartzCore
import SwiftUI
import LucidDesign

/// Big light number whose changed characters roll (old one up and out, new one up and in), built from one CATextLayer
/// per character. The roll is a Core Animation transition: one commit, then the render server runs it, so the app
/// does no per-frame work (the SwiftUI per-digit transitions cost ~6 CPU points in Calm).
@MainActor
class RollingNumberView: NSView {
    private var chars: [Character] = []
    private var unitLayer: CATextLayer?
    private var unitShown = ""
    private var layers: [CATextLayer] = []
    private var font = NSFont.systemFont(ofSize: 46, weight: .light)
    private(set) var rolls = 0   // test/diagnostic: number of roll animations started
    let gate = RollGate()        // hero numbers: at most one roll every RollGate.gap seconds

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layerContentsRedrawPolicy = .never
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Appearance changed (rare): recolour the digits and the unit once.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let c = Palette.ink(1).resolvedCG(in: self)
        for l in layers { l.foregroundColor = c }
        if let u = unitLayer, !unitShown.isEmpty {
            u.string = NSAttributedString(string: unitShown, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: Palette.ink(0.55).resolved(in: self)])
        }
        CATransaction.commit()
    }

    static func font(_ size: CGFloat) -> NSFont {
        let f = NSFont.systemFont(ofSize: size, weight: .light)
        // monospaced digits, like SwiftUI's .monospacedDigit()
        let d = f.fontDescriptor.addingAttributes([.featureSettings: [[NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType, NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector]]])
        return NSFont(descriptor: d, size: size) ?? f
    }
    static func advance(_ ch: Character, _ f: NSFont) -> CGFloat {
        ceil((String(ch) as NSString).size(withAttributes: [.font: f]).width)
    }
    static func width(_ text: String, size: CGFloat) -> CGFloat {
        let f = font(size)
        return text.reduce(0) { $0 + advance($1, f) }
    }
    static func lineHeight(size: CGFloat) -> CGFloat { let f = font(size); return ceil(f.ascender - f.descender) }
    static func ascent(size: CGFloat) -> CGFloat { ceil(font(size).ascender) }

    func set(text: String, size: CGFloat, animated: Bool, unit: String = "") {
        let f = Self.font(size)
        let new = Array(text)
        let sizeChanged = f.pointSize != font.pointSize
        font = f
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let h = Self.lineHeight(size: size)
        var x: CGFloat = 0
        var out: [CATextLayer] = []
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, ch) in new.enumerated() {
            let w = Self.advance(ch, f)
            let frame = CGRect(x: x, y: 0, width: w, height: h)
            x += w
            if i < chars.count, chars[i] == ch, !sizeChanged {
                layers[i].frame = frame
                out.append(layers[i]); continue
            }
            let l = makeLayer(String(ch), f, frame, scale)
            layer?.addSublayer(l)
            if animated, i < chars.count, window != nil { roll(old: layers[i], new: l, dist: size * 0.5) }
            else if i < layers.count { layers[i].removeFromSuperlayer() }
            out.append(l)
        }
        // dropped trailing characters
        if layers.count > new.count { for l in layers[new.count...] { l.removeFromSuperlayer() } }
        placeUnit(unit, numberFont: f, numberHeight: h, x: x, scale: scale)
        CATransaction.commit()
        if !unit.isEmpty { setAccessibilityLabel("\(text) \(unit)") } else { setAccessibilityLabel(text) }
        layers = out; chars = new
    }

    /// Small dim unit text after the number, on the same baseline (inside the caller's disabled-actions transaction).
    private func placeUnit(_ unit: String, numberFont f: NSFont, numberHeight h: CGFloat, x: CGFloat, scale: CGFloat) {
        guard !unit.isEmpty else { unitLayer?.isHidden = true; return }
        let uf = NSFont.systemFont(ofSize: 13)
        let hu = ceil(uf.ascender - uf.descender)
        let l: CATextLayer
        if let u = unitLayer { l = u } else {
            l = CATextLayer(); l.alignmentMode = .left; l.contentsScale = scale; l.allowsFontSubpixelQuantization = true
            layer?.addSublayer(l); unitLayer = l
        }
        l.isHidden = false
        if unit != unitShown {
            unitShown = unit
            l.string = NSAttributedString(string: unit, attributes: [.font: uf, .foregroundColor: Palette.ink(0.55).resolved(in: self)])
        }
        l.frame = CGRect(x: x + 6, y: h - ceil(f.ascender) - hu + ceil(uf.ascender), width: 400, height: hu)
    }

    private func makeLayer(_ s: String, _ f: NSFont, _ frame: CGRect, _ scale: CGFloat) -> CATextLayer {
        let l = CATextLayer()
        l.string = s
        l.font = f; l.fontSize = f.pointSize
        l.foregroundColor = Palette.ink(1).resolvedCG(in: self)
        l.alignmentMode = .left
        l.contentsScale = scale
        l.frame = frame
        l.allowsFontSubpixelQuantization = true
        return l
    }

    private func roll(old: CATextLayer, new: CATextLayer, dist: CGFloat) {
        rolls += 1
        let dur = 0.28
        let curve = CAMediaTimingFunction(name: .easeOut)
        func anim(_ from: CGFloat, _ to: CGFloat, _ fo: Float, _ tf: Float) -> CAAnimationGroup {
            let p = CABasicAnimation(keyPath: "transform.translation.y"); p.fromValue = from; p.toValue = to
            let o = CABasicAnimation(keyPath: "opacity"); o.fromValue = fo; o.toValue = tf
            let g = CAAnimationGroup(); g.animations = [p, o]; g.duration = dur; g.timingFunction = curve
            return g
        }
        new.add(anim(-dist, 0, 0, 1), forKey: "roll")
        let g = anim(0, dist, 1, 0)
        old.opacity = 0
        CATransaction.begin()
        CATransaction.setCompletionBlock { old.removeFromSuperlayer() }
        old.add(g, forKey: "roll")
        CATransaction.commit()
    }
}

struct RollingNumber: NSViewRepresentable {
    let text: String
    let size: CGFloat
    var animated = true
    func makeNSView(context: Context) -> RollingNumberView { RollingNumberView() }
    func updateNSView(_ v: RollingNumberView, context: Context) {
        v.set(text: text, size: size, animated: animated && !WowMotion.snapNumbers && v.gate.roll(text))
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: RollingNumberView, context: Context) -> CGSize? {
        CGSize(width: RollingNumberView.width(text, size: size), height: RollingNumberView.lineHeight(size: size))
    }
}

/// A hero card's big number: a `RollingNumber` that lines up on its text baseline like the SwiftUI Text it replaces.
struct HeroNumber: View {
    let text: String
    var size: CGFloat = 50
    var body: some View {
        let a = RollingNumberView.ascent(size: size)
        RollingNumber(text: text, size: size)
            .alignmentGuide(.firstTextBaseline) { _ in a }
            .alignmentGuide(.lastTextBaseline) { _ in a }
    }
}
