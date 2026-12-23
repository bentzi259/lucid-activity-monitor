import AppKit
import QuartzCore
import SwiftUI
import LucidCore
import LucidDesign

// Imperative "live" layer: values that change on every 2 s sample never go through the SwiftUI graph. The model writes
// them into a `Live<T>`; small Core Animation backed views subscribe and update their layers directly (no body, no
// layout, no display-list diff). SwiftUI re-evaluates a card only when its structure changes.

/// One value with weak subscribers. `set` notifies only when the value actually changed.
@MainActor
final class Live<T: Equatable> {
    private(set) var value: T
    private var subs: [(alive: () -> Bool, fn: (T) -> Void)] = []
    init(_ v: T) { value = v }

    func set(_ v: T) {
        guard v != value else { return }
        value = v
        var dead = false
        for s in subs { if s.alive() { s.fn(v) } else { dead = true } }
        if dead { subs.removeAll { !$0.alive() } }
    }

    /// `fn` receives the owner and the new value; the owner is held weakly.
    func subscribe<O: AnyObject>(_ owner: O, _ fn: @escaping (O, T) -> Void) {
        subs.append((alive: { [weak owner] in owner != nil }, fn: { [weak owner] v in if let o = owner { fn(o, v) } }))
    }
}

/// Motion flags read by the live views at update time (set by the Overview host from the window and the motion setting, for every page).
@MainActor
enum OVFlags {
    /// Short transitions after a new value (Full and Calm).
    static var animates = true
    /// Endless animations such as the spinning fan glyph (Full only).
    static var spins = true
}

/// Diagnostic hook (env LUCID_OV_COUNT=1): prints "ovcount publish #n" at each model publish and, every 0.5 s, the
/// SwiftUI body evaluations (and representable updates) since the last print. On a plain value tick nothing is printed
/// between two "publish" lines.
@MainActor
enum OVCount {
    static let on = ProcessInfo.processInfo.environment["LUCID_OV_COUNT"] != nil
    private static var counts: [String: Int] = [:]
    private static var started = false
    private static var publishes = 0
    private static var t0 = Date()

    @discardableResult static func hit(_ name: String) -> Bool {
        guard on else { return false }
        counts[name, default: 0] += 1
        return true
    }
    static func publish() {
        guard on else { return }
        start()
        publishes += 1
        flush()
        FileHandle.standardError.write(Data(String(format: "ovcount t=%.1f publish #%d\n", Date().timeIntervalSince(t0), publishes).utf8))
    }
    private static func flush() {
        guard !counts.isEmpty else { return }
        let s = counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        counts.removeAll()
        FileHandle.standardError.write(Data(String(format: "ovcount t=%.1f bodies: %@\n", Date().timeIntervalSince(t0), s).utf8))
    }
    private static func start() {
        guard !started else { return }
        started = true; t0 = Date()
        let t = Timer(timeInterval: 0.5, repeats: true) { _ in MainActor.assumeIsolated { flush() } }
        RunLoop.main.add(t, forMode: .common)
    }
}

// MARK: - text

struct OVTextStyle {
    var size: CGFloat
    var weight: NSFont.Weight = .regular
    var mono = false
    var alpha: CGFloat = 1
    var tracking: CGFloat = 0
    var align: NSTextAlignment = .left

    var font: NSFont { mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight) }
    var lineHeight: CGFloat { let f = font; return ceil(f.ascender - f.descender) }
    /// The dynamic ink colour of this style (white on dark, indigo on light).
    @MainActor var ink: NSColor { Palette.ink(alpha) }
    /// `color` must be resolved for the view that draws the text (see NSColor.resolved(in:)).
    func attributes(color: NSColor) -> [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle(); p.alignment = align; p.lineBreakMode = .byTruncatingTail
        var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: p]
        if tracking != 0 { a[.kern] = tracking }
        return a
    }
}

/// Tooltip host: rectangles with strings, via NSView tooltips (works without hit testing).
@MainActor
class OVTipView: NSView, NSViewToolTipOwner {
    var tipRects: [CGRect] = [] { didSet { if tipRects != oldValue { rebuildTips() } } }
    var tipText: ((Int) -> String?)?
    private func rebuildTips() {
        removeAllToolTips()
        for (i, r) in tipRects.enumerated() where r.width > 0 && r.height > 0 {
            addToolTip(r, owner: self, userData: UnsafeMutableRawPointer(bitPattern: i + 1))
        }
    }
    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard let d = data else { return "" }
        return tipText?(Int(bitPattern: d) - 1) ?? ""
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
final class LiveTextView<T: Equatable>: NSView {
    private let text = CATextLayer()
    private var style: OVTextStyle
    var format: (T) -> String { didSet { refresh() } }
    private weak var live: Live<T>?
    private var shown: String?
    private var color = NSColor.white   // resolved ink for this view's appearance

    init(live: Live<T>, style: OVTextStyle, format: @escaping (T) -> String) {
        self.style = style; self.format = format; self.live = live
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        text.alignmentMode = style.align == .right ? .right : (style.align == .center ? .center : .left)
        text.truncationMode = .end
        text.isWrapped = false
        text.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        text.actions = ["string": NSNull(), "contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(text)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        live.subscribe(self) { v, _ in v.refresh() }
        color = style.ink.resolved(in: self)
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    /// Appearance changed (rare, user action): re-resolve the ink and redraw the current string once.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        color = style.ink.resolved(in: self); shown = nil; refresh()
    }

    func restyle(_ s: OVTextStyle) {
        text.alignmentMode = s.align == .right ? .right : (s.align == .center ? .center : .left)
        style = s; color = s.ink.resolved(in: self); shown = nil; refresh()
    }
    func refresh() {
        guard let live else { return }
        let s = format(live.value)
        guard s != shown else { return }
        shown = s
        setAccessibilityLabel(s)   // the live value: VoiceOver reads the current text
        CATransaction.begin(); CATransaction.setDisableActions(true)
        text.string = NSAttributedString(string: s, attributes: style.attributes(color: color))
        CATransaction.commit()
    }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        text.frame = bounds
        CATransaction.commit()
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        text.contentsScale = window?.backingScaleFactor ?? 2
    }
}

/// Text that follows a `Live` value. `width` reserves the horizontal space (the text aligns inside it).
struct LiveText<T: Equatable>: NSViewRepresentable {
    let live: Live<T>
    let style: OVTextStyle
    var width: CGFloat? = nil
    let format: (T) -> String
    func makeNSView(context: Context) -> LiveTextView<T> { LiveTextView(live: live, style: style, format: format) }
    func updateNSView(_ v: LiveTextView<T>, context: Context) { OVCount.hit("upd:LiveText"); v.format = format }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LiveTextView<T>, context: Context) -> CGSize? {
        CGSize(width: width ?? proposal.width ?? 100, height: style.lineHeight)
    }
}

// MARK: - tooltip overlay

@MainActor
final class LiveTipView<T: Equatable>: OVTipView {
    var tip: (T) -> String
    private weak var live: Live<T>?
    init(live: Live<T>, tip: @escaping (T) -> String) {
        self.tip = tip; self.live = live
        super.init(frame: .zero)
        tipText = { [weak self] _ in self.flatMap { s in s.live.map { s.tip($0.value) } } }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() { super.layout(); tipRects = [bounds] }
}

/// Hover text that follows a live value (use as an overlay; it never takes clicks).
struct LiveTip<T: Equatable>: NSViewRepresentable {
    let live: Live<T>
    let tip: (T) -> String
    func makeNSView(context: Context) -> LiveTipView<T> { LiveTipView(live: live, tip: tip) }
    func updateNSView(_ v: LiveTipView<T>, context: Context) { OVCount.hit("upd:LiveTip"); v.tip = tip }
}

// MARK: - bar (ranked rows)

@MainActor
final class LiveBarView<T: Equatable>: NSView {
    private let track = CALayer(), fill = CALayer()
    var fraction: (T) -> Double
    private weak var live: Live<T>?
    private var frac = 0.0
    private var color: NSColor
    init(live: Live<T>, color: NSColor, fraction: @escaping (T) -> Double) {
        self.fraction = fraction; self.live = live; self.color = color
        super.init(frame: .zero)
        wantsLayer = true
        restyle()
        fill.anchorPoint = CGPoint(x: 0, y: 0.5)
        layer?.addSublayer(track); layer?.addSublayer(fill)
        frac = fraction(live.value)
        setAccessibilityElement(true)
        setAccessibilityRole(.levelIndicator)
        setAccessibilityLabel("Share of the top app")
        setAccessibilityValue("\(Int((frac * 100).rounded())) percent")
        live.subscribe(self) { v, x in v.apply(v.fraction(x), animated: OVFlags.animates) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func recolor(_ c: NSColor) { color = c; restyle() }
    private func restyle() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        track.backgroundColor = Palette.ink(0.08).resolvedCG(in: self)
        fill.backgroundColor = color.resolvedCG(in: self)
        CATransaction.commit()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }
    private func apply(_ f: Double, animated: Bool) {
        frac = f
        setAccessibilityValue("\(Int((f * 100).rounded())) percent")
        CATransaction.begin()
        if animated { CATransaction.setAnimationDuration(0.35); CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut)) }
        else { CATransaction.setDisableActions(true) }
        fill.bounds = CGRect(x: 0, y: 0, width: bounds.width * CGFloat(f), height: bounds.height)
        CATransaction.commit()
    }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        track.frame = bounds; track.cornerRadius = bounds.height / 2
        fill.position = CGPoint(x: 0, y: bounds.midY)
        fill.bounds = CGRect(x: 0, y: 0, width: bounds.width * CGFloat(frac), height: bounds.height)
        fill.cornerRadius = bounds.height / 2
        CATransaction.commit()
    }
}

struct LiveBar<T: Equatable>: NSViewRepresentable {
    let live: Live<T>
    let color: NSColor
    let fraction: (T) -> Double
    func makeNSView(context: Context) -> LiveBarView<T> { LiveBarView(live: live, color: color, fraction: fraction) }
    func updateNSView(_ v: LiveBarView<T>, context: Context) { OVCount.hit("upd:LiveBar"); v.fraction = fraction; v.recolor(color) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LiveBarView<T>, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 100, height: 3)
    }
}

// MARK: - flash (row moved up)

@MainActor
final class LiveFlashView<T: Equatable>: NSView {
    var token: (T) -> Int
    private weak var live: Live<T>?
    private var last: Int
    private var color: NSColor
    init(live: Live<T>, color: NSColor, token: @escaping (T) -> Int) {
        self.token = token; self.live = live; last = token(live.value); self.color = color
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8; layer?.opacity = 0
        layer?.backgroundColor = color.resolvedCG(in: self)
        live.subscribe(self) { v, x in
            let t = v.token(x)
            guard t != v.last else { return }
            v.last = t
            guard t != 0, OVFlags.animates else { return }
            let a = CABasicAnimation(keyPath: "opacity"); a.fromValue = 0.28; a.toValue = 0; a.duration = 0.6
            a.timingFunction = CAMediaTimingFunction(name: .easeOut)
            v.layer?.add(a, forKey: "flash")
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    func recolor(_ c: NSColor) { color = c; layer?.backgroundColor = c.resolvedCG(in: self) }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); layer?.backgroundColor = color.resolvedCG(in: self) }
}

struct LiveFlash<T: Equatable>: NSViewRepresentable {
    let live: Live<T>
    let color: NSColor
    let token: (T) -> Int
    func makeNSView(context: Context) -> LiveFlashView<T> { LiveFlashView(live: live, color: color, token: token) }
    func updateNSView(_ v: LiveFlashView<T>, context: Context) { OVCount.hit("upd:LiveFlash"); v.token = token; v.recolor(color) }
}

// MARK: - per-core strip

@MainActor
final class CoreStripView: OVTipView {
    private var bg: [CALayer] = [], fills: [CAGradientLayer] = []
    private var loads: [Double] = []
    private weak var live: Live<[Double]>?
    static let height: CGFloat = 32
    init(live: Live<[Double]>) {
        self.live = live
        super.init(frame: .zero)
        wantsLayer = true
        tipText = { [weak self] i in
            guard let s = self, i >= 0, i < s.loads.count else { return nil }
            return String(format: "Core %d: %.0f%% busy", i + 1, s.loads[i] * 100)
        }
        loads = live.value
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Per-core load")
        updateAX()
        live.subscribe(self) { v, x in v.apply(x, animated: OVFlags.animates) }
    }
    required init?(coder: NSCoder) { fatalError() }
    private var spacing: CGFloat { loads.count > 16 ? 2 : 3 }
    private func fillHeight(_ l: Double) -> CGFloat { max(3, Self.height * CGFloat(l)) }
    private func ensureLayers() {
        guard let root = layer else { return }
        let before = bg.count
        defer { if bg.count > before { restyle() } }
        while bg.count < loads.count {
            let b = CALayer(); b.cornerRadius = 4
            let f = CAGradientLayer()
            f.startPoint = CGPoint(x: 0.5, y: 1); f.endPoint = CGPoint(x: 0.5, y: 0)
            f.cornerRadius = 4
            f.anchorPoint = CGPoint(x: 0.5, y: 0)
            root.addSublayer(b); root.addSublayer(f)
            bg.append(b); fills.append(f)
        }
        while bg.count > loads.count { bg.removeLast().removeFromSuperlayer(); fills.removeLast().removeFromSuperlayer() }
    }
    private func restyle() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let top = Tokens.cpu.resolvedCG(in: self), bottom = Tokens.cpu.withAlphaComponent(0.6).resolvedCG(in: self), back = Palette.ink(0.10).resolvedCG(in: self)
        for b in bg { b.backgroundColor = back }
        for f in fills { f.colors = [top, bottom] }
        CATransaction.commit()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }
    private func updateAX() {
        guard !loads.isEmpty else { setAccessibilityValue("not available"); return }
        let avg = loads.reduce(0, +) / Double(loads.count), top = loads.max() ?? 0
        setAccessibilityValue(String(format: "%d cores, average %.0f%% busy, busiest %.0f%%", loads.count, avg * 100, top * 100))
    }
    private func apply(_ new: [Double], animated: Bool) {
        let relayout = new.count != loads.count
        loads = new
        updateAX()
        if relayout { needsLayout = true; return }
        CATransaction.begin()
        if animated { CATransaction.setAnimationDuration(0.35); CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut)) }
        else { CATransaction.setDisableActions(true) }
        for (i, l) in loads.enumerated() { fills[i].bounds.size.height = fillHeight(l) }
        CATransaction.commit()
    }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        ensureLayers()
        let n = loads.count
        var rects: [CGRect] = []
        if n > 0 {
            let w = (bounds.width - spacing * CGFloat(n - 1)) / CGFloat(n)
            let y0 = bounds.height - Self.height
            for i in 0..<n {
                let x = (w + spacing) * CGFloat(i)
                bg[i].frame = CGRect(x: x, y: y0, width: w, height: Self.height)
                fills[i].bounds = CGRect(x: 0, y: 0, width: w, height: fillHeight(loads[i]))
                fills[i].position = CGPoint(x: x + w / 2, y: y0)
                rects.append(CGRect(x: x, y: y0, width: w, height: Self.height))
            }
        }
        CATransaction.commit()
        tipRects = rects
    }
}

struct LiveCoreStrip: NSViewRepresentable {
    let live: Live<[Double]>
    func makeNSView(context: Context) -> CoreStripView { CoreStripView(live: live) }
    func updateNSView(_ v: CoreStripView, context: Context) { OVCount.hit("upd:LiveCoreStrip") }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CoreStripView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 200, height: CoreStripView.height)
    }
}

// MARK: - memory bar

@MainActor
final class MemBarView: OVTipView {
    private var segs: [CALayer] = []
    private let free = CALayer()
    private var m: SystemMemory?
    private weak var live: Live<SystemMemory?>?
    static let colors: [NSColor] = [Tokens.memory, Tokens.wired, Tokens.compressed, Tokens.cached]
    static let names = ["Apps", "Wired", "Compressed", "Cached files"]
    init(live: Live<SystemMemory?>) {
        self.live = live
        super.init(frame: .zero)
        wantsLayer = true
        for _ in Self.colors { let l = CALayer(); l.cornerRadius = 3; layer?.addSublayer(l); segs.append(l) }
        free.cornerRadius = 3
        layer?.addSublayer(free)
        restyle()
        m = live.value
        tipText = { [weak self] i in
            guard let m = self?.m else { return nil }
            let v = [m.app, m.wired, m.compressed, m.cached, m.free]
            return i >= 0 && i < 5 ? "\(i < 4 ? Self.names[i] : "Free"): \(Fmt.bytes(v[i]))" : nil
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Memory use")
        updateAX()
        live.subscribe(self) { v, x in v.m = x; v.updateAX(); v.needsLayout = true }
    }
    required init?(coder: NSCoder) { fatalError() }
    private func restyle() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (l, c) in zip(segs, Self.colors) { l.backgroundColor = c.resolvedCG(in: self) }
        free.backgroundColor = Palette.ink(0.10).resolvedCG(in: self)
        CATransaction.commit()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }
    private func updateAX() {
        guard let m else { setAccessibilityValue("not available"); return }
        setAccessibilityValue("Apps \(Fmt.bytes(m.app)), wired \(Fmt.bytes(m.wired)), compressed \(Fmt.bytes(m.compressed)), cached \(Fmt.bytes(m.cached)), free \(Fmt.bytes(m.free)) of \(Fmt.bytes(m.total))")
    }
    override func layout() {
        super.layout()
        guard let m else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let t = Double(max(m.total, 1))
        let vals = [m.app, m.wired, m.compressed, m.cached]
        var x: CGFloat = 0
        var rects: [CGRect] = []
        for (i, v) in vals.enumerated() {
            let w = max(0, (bounds.width - 8) * CGFloat(Double(v) / t))
            let r = CGRect(x: x, y: 0, width: w, height: bounds.height)
            segs[i].frame = r; rects.append(r)
            x += w + 2
        }
        let fr = CGRect(x: x, y: 0, width: max(0, bounds.width - x), height: bounds.height)
        free.frame = fr; rects.append(fr)
        CATransaction.commit()
        tipRects = rects
    }
}

struct LiveMemBar: NSViewRepresentable {
    let live: Live<SystemMemory?>
    func makeNSView(context: Context) -> MemBarView { MemBarView(live: live) }
    func updateNSView(_ v: MemBarView, context: Context) { OVCount.hit("upd:LiveMemBar") }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MemBarView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 200, height: 10)
    }
}

// MARK: - sparkline

@MainActor
final class OVSparklineView: NSView {
    private let fillGrad = CAGradientLayer(), fillMask = CAShapeLayer(), line = CAShapeLayer()
    private var values: [Double] = []
    private weak var live: Live<[Double]>?
    private let color: NSColor
    /// Number of samples that fill the width, and a fixed top of the scale (nil = the largest value shown).
    private let capacity: Int
    private let fixedMax: Double?
    init(live: Live<[Double]>, color: NSColor, capacity: Int = OverviewModel.histLen, fixedMax: Double? = nil, label: String = "Trend, last 60 seconds") {
        self.live = live; self.color = color; self.capacity = capacity; self.fixedMax = fixedMax
        super.init(frame: .zero)
        wantsLayer = true
        restyle()
        fillGrad.startPoint = CGPoint(x: 0.5, y: 1); fillGrad.endPoint = CGPoint(x: 0.5, y: 0)
        fillMask.fillColor = NSColor.white.cgColor
        fillGrad.mask = fillMask
        line.fillColor = nil; line.lineWidth = 1.5; line.lineCap = .round; line.lineJoin = .round
        layer?.addSublayer(fillGrad); layer?.addSublayer(line)
        values = live.value
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(label)
        live.subscribe(self) { v, x in v.values = x; v.redraw() }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    private func restyle() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        fillGrad.colors = [color.withAlphaComponent(0.35).resolvedCG(in: self), color.withAlphaComponent(0).resolvedCG(in: self)]
        line.strokeColor = color.resolvedCG(in: self)
        CATransaction.commit()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }
    private func redraw() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let size = bounds.size
        guard values.count > 1, size.width > 0 else { line.path = nil; fillMask.path = nil; return }
        let mx = fixedMax ?? max(values.max() ?? 1, 1)
        let step = size.width / CGFloat(capacity - 1)
        let x0 = size.width - step * CGFloat(values.count - 1)
        let lp = CGMutablePath(), fp = CGMutablePath()
        for (i, v) in values.enumerated() {
            let p = CGPoint(x: x0 + step * CGFloat(i), y: 2 + (size.height - 4) * CGFloat(v / mx))   // y up
            if i == 0 { lp.move(to: p); fp.move(to: CGPoint(x: p.x, y: 0)); fp.addLine(to: p) }
            else { lp.addLine(to: p); fp.addLine(to: p) }
        }
        fp.addLine(to: CGPoint(x: size.width, y: 0)); fp.closeSubpath()
        line.path = lp; fillMask.path = fp
    }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        fillGrad.frame = bounds; fillMask.frame = bounds; line.frame = bounds
        CATransaction.commit()
        redraw()
    }
}

struct LiveSparkline: NSViewRepresentable {
    let live: Live<[Double]>
    let color: NSColor
    var capacity = OverviewModel.histLen
    var fixedMax: Double? = nil
    var label = "Trend, last 60 seconds"
    var height: CGFloat = 22
    func makeNSView(context: Context) -> OVSparklineView { OVSparklineView(live: live, color: color, capacity: capacity, fixedMax: fixedMax, label: label) }
    func updateNSView(_ v: OVSparklineView, context: Context) { OVCount.hit("upd:LiveSparkline") }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: OVSparklineView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 100, height: height)
    }
}

// MARK: - big rolling number

@MainActor
final class LiveRollingView<T: Equatable>: RollingNumberView {
    var format: (T) -> String
    var size: CGFloat
    var unit: String
    private weak var live: Live<T>?
    private var first = true
    init(live: Live<T>, size: CGFloat, unit: String, format: @escaping (T) -> String) {
        self.format = format; self.size = size; self.unit = unit; self.live = live
        super.init(frame: .zero)
        refresh(animated: false)
        live.subscribe(self) { v, _ in v.refresh(animated: OVFlags.animates) }
    }
    required init?(coder: NSCoder) { fatalError() }
    func refresh(animated: Bool) {
        guard let live else { return }
        set(text: format(live.value), size: size, animated: animated, unit: unit)
    }
}

struct LiveBigNumber<T: Equatable>: NSViewRepresentable {
    let live: Live<T>
    var size: CGFloat = 46
    var unit: String = ""
    let format: (T) -> String
    func makeNSView(context: Context) -> LiveRollingView<T> { LiveRollingView(live: live, size: size, unit: unit, format: format) }
    func updateNSView(_ v: LiveRollingView<T>, context: Context) {
        OVCount.hit("upd:LiveBigNumber")
        v.format = format
        if v.unit != unit || v.size != size { v.unit = unit; v.size = size; v.refresh(animated: false) }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LiveRollingView<T>, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 260, height: RollingNumberView.lineHeight(size: size))
    }
}
