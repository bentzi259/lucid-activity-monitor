import AppKit
import SwiftUI
import QuartzCore
import Metal
import LucidDesign

/// Full = ambient motion, display rate while something moves, about 30 fps when nothing does.
/// Calm = animate about 1 s after each sample (or a user action), then stop drawing.
/// Still = one frame per sample (also what Reduce Motion forces).
public enum CosmosMotion: String, Sendable, CaseIterable { case full, calm, still }

/// App labels (and the moon labels of a focused app) as light Core Animation layers, placed by the panel each frame: a dark pill with
/// a colour dot and the name. Each label goes right, left, above or below its body, whichever is free and inside the panel, so labels
/// never overlap each other or a glass card. No SwiftUI, no Metal text.
final class CosmosLabels: NSView {
    private final class Item { let root = CALayer(), dot = CALayer(), text = CATextLayer(); var last = ""; var cand = 0; var color = SIMD3<Double>(-1, -1, -1); var frame = CGRect.null; var opacity: Float = -1 }
    private var items: [Item] = []
    private var widths: [String: CGFloat] = [:]
    private var lastChoice: [String: Int] = [:]
    /// The rectangles of the labels shown by the last update (tests).
    private(set) var placed: [(id: String, text: String, rect: CGRect)] = []
    override var isFlipped: Bool { true }
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer?.masksToBounds = true }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Label text size follows the panel (1.0 at the 790 x 490 card): app names 14 pt semibold, processes 12.5 pt, up to 1.25x on big panels.
    private var u: CGFloat { min(1.25, max(1, min(bounds.width / 790, bounds.height / 490))) }

    private func textWidth(_ s: String, _ font: NSFont, _ size: CGFloat) -> CGFloat {
        let key = "\(s)|\(size)|\(font.fontName)"
        if let w = widths[key] { return w }
        let w = ceil((s as NSString).size(withAttributes: [.font: font]).width) + 2
        if widths.count > 300 { widths.removeAll() }
        widths[key] = w; return w
    }

    func update(_ labels: [CosmosScene.LabelInfo], obstacles: [CGRect] = []) {
        let scale = window?.backingScaleFactor ?? 2
        let u = self.u
        let safe = bounds.insetBy(dx: 8, dy: 8)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        while items.count < labels.count {
            let it = Item()
            it.text.contentsScale = scale; it.text.alignmentMode = .left; it.text.truncationMode = .end
            it.text.shadowColor = NSColor.black.cgColor; it.text.shadowOpacity = 0.85; it.text.shadowRadius = 3; it.text.shadowOffset = CGSize(width: 0, height: 1)
            it.root.addSublayer(it.dot); it.root.addSublayer(it.text); layer?.addSublayer(it.root)
            items.append(it)
        }
        placed.removeAll(keepingCapacity: true)
        var taken = obstacles
        // every visible body and moon is an obstacle for the labels of the others
        var bodyRects: [(idx: Int, rect: CGRect)] = []
        for (i, l) in labels.enumerated() where l.alpha > 0.1 { let r = CGFloat(l.rpx) * 1.05; bodyRects.append((i, CGRect(x: l.cx - r, y: l.cy - r, width: r * 2, height: r * 2))) }
        // placement order: focused and hovered first, then the big bodies
        let order = labels.indices.sorted { labels[$0].priority > labels[$1].priority }
        var slot = [Int: (CGRect, Int, CGFloat)](minimumCapacity: labels.count)   // label index -> rect, candidate, text width
        for idx in order {
            let l = labels[idx]
            guard l.alpha > 0.02 else { continue }
            let size: CGFloat = (l.big ? 15.5 : (l.moon ? 12.5 : 14)) * u
            let font = NSFont.systemFont(ofSize: size, weight: l.moon ? .medium : .semibold)
            let dotD = 6.5 * u, pad = 8 * u
            let h = ceil(size * 1.62)
            let fullW = textWidth(l.text, font, size)
            let gap = 5 * u + (l.moon ? 0 : 1)
            for cap in [CGFloat.infinity, 150 * u, 90 * u] {
                let tw = min(fullW, cap)
                let w = pad * 2 + tw + (l.moon ? 0 : dotD + 5 * u)
                let cx = CGFloat(l.cx), cy = CGFloat(l.cy), rp = CGFloat(l.rpx) + gap
                let cands: [CGRect] = [
                    CGRect(x: cx + rp, y: cy - h / 2, width: w, height: h),
                    CGRect(x: cx - rp - w, y: cy - h / 2, width: w, height: h),
                    CGRect(x: cx - w / 2, y: cy - rp - h, width: w, height: h),
                    CGRect(x: cx - w / 2, y: cy + rp, width: w, height: h),
                    CGRect(x: cx + rp * 0.7, y: cy - rp - h * 0.9, width: w, height: h),
                    CGRect(x: cx + rp * 0.7, y: cy + rp * 0.9, width: w, height: h),
                    CGRect(x: cx - rp * 0.7 - w, y: cy - rp - h * 0.9, width: w, height: h),
                    CGRect(x: cx - rp * 0.7 - w, y: cy + rp * 0.9, width: w, height: h),
                ]
                let first = lastChoice[l.id] ?? 0
                for n in 0..<cands.count {
                    let c = (first + n) % cands.count
                    let r = cands[c]
                    guard safe.contains(r) else { continue }
                    let pr = r.insetBy(dx: -3, dy: -2)
                    if taken.contains(where: { $0.intersects(pr) }) || bodyRects.contains(where: { $0.idx != idx && $0.rect.intersects(r) }) { continue }
                    taken.append(r); slot[idx] = (r, c, tw); lastChoice[l.id] = c
                    break
                }
                if slot[idx] != nil { break }
            }
        }
        for (i, it) in items.enumerated() {
            guard i < labels.count, let (r, c, tw) = slot[i] else { if it.opacity != 0 { it.opacity = 0; it.root.opacity = 0 }; continue }
            let l = labels[i]
            let size: CGFloat = (l.big ? 15.5 : (l.moon ? 12.5 : 14)) * u
            let dotD = 6.5 * u, pad = 8 * u
            let key = "\(l.text)|\(size)|\(l.moon)|\(Int(r.width))|\(Int(tw))"
            if key != it.last {
                it.last = key
                let font = NSFont.systemFont(ofSize: size, weight: l.moon ? .medium : .semibold)
                it.text.string = l.text; it.text.font = font; it.text.fontSize = size
                it.text.foregroundColor = NSColor(white: l.moon ? 0.93 : 0.98, alpha: 1).cgColor
                let lineH = ceil(size * 1.25)
                let tx = pad + (l.moon ? 0 : dotD + 5 * u)
                it.text.frame = CGRect(x: tx, y: (r.height - lineH) / 2, width: tw, height: lineH)
                it.dot.frame = CGRect(x: pad, y: (r.height - dotD) / 2, width: dotD, height: dotD); it.dot.cornerRadius = dotD / 2
                it.dot.isHidden = l.moon
                it.root.cornerRadius = r.height / 2
                it.root.backgroundColor = NSColor(srgbRed: 0.02, green: 0.025, blue: 0.07, alpha: 0.46).cgColor
                it.root.borderWidth = 0.5; it.root.borderColor = NSColor(white: 1, alpha: 0.10).cgColor
            }
            // only what really changed is written to the layers (a layer property write is a Core Animation commit item)
            if it.color != l.color {
                it.color = l.color
                it.dot.backgroundColor = NSColor(srgbRed: l.color.x, green: l.color.y, blue: l.color.z, alpha: 1).cgColor
                it.dot.shadowColor = it.dot.backgroundColor; it.dot.shadowOpacity = 0.9; it.dot.shadowRadius = 4; it.dot.shadowOffset = .zero
            }
            if it.frame != r { it.frame = r; it.root.frame = r }
            let op = Float(max(0, min(1, l.alpha)))
            if it.opacity != op { it.opacity = op; it.root.opacity = op }
            placed.append((l.id, l.text, r))
        }
        CATransaction.commit()
    }
}

/// The Overview picture "Neural cosmos": the Metal view, the labels, the glass overlays and the frame pacing.
@MainActor
public final class CosmosPanelView: MetalPictureHost {
    public let ui = CosmosUIModel()
    public let scene = CosmosScene()
    public private(set) var renderer: CosmosRenderer?
    public var onSelectProcess: ((String) -> Void)?
    public var onSelectApp: ((String) -> Void)?

    private let labels = CosmosLabels()
    private var hosting: NSHostingView<CosmosOverlay>!
    private var focusHosting: NSHostingView<CosmosFocusView>!
    private var tipHosting: NSHostingView<CosmosTipView>!
    private var tipSize = CGSize(width: 240, height: 90)
    private var input = CosmosInput()

    public override init(frame: NSRect) {
        super.init(frame: frame)
        createRenderer()
        // Without a device the layer hands out no drawables, and the live panel stays black (offscreen paths never use the layer).
        metal.metalLayer.device = rendererDevice
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.012, green: 0.016, blue: 0.04, alpha: 1).cgColor
        addSubview(labels)
        hosting = NSHostingView(rootView: CosmosOverlay(model: ui))
        hosting.sizingOptions = []
        hosting.layer?.backgroundColor = .clear
        addSubview(hosting)
        focusHosting = NSHostingView(rootView: CosmosFocusView(model: ui))
        focusHosting.sizingOptions = []
        focusHosting.layer?.backgroundColor = .clear
        addSubview(focusHosting)
        tipHosting = NSHostingView(rootView: CosmosTipView(model: ui))
        tipHosting.sizingOptions = []
        tipHosting.layer?.backgroundColor = .clear
        tipHosting.frame = CGRect(x: 0, y: 0, width: 360, height: 150); tipHosting.isHidden = true
        addSubview(tipHosting)
        ui.onTipSize = { [weak self] s in self?.tipSize = s; self?.placeTip() }
        setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel("Neural cosmos, a picture of this Mac's memory and CPU")
        ui.onFocus = { [weak self] id in self?.focus(id) }
        ui.onUnfocus = { [weak self] in self?.focus(nil) }
        ui.onSelectProcess = { [weak self] id in self?.onSelectProcess?(id) }
        ui.onSelectApp = { [weak self] id in self?.onSelectApp?(id) }
        ui.onHoverChip = { [weak self] id in self?.hoverChip(id) }
    }
    public required init?(coder: NSCoder) { fatalError() }
    // MARK: the picture's side of the shared host

    public override func createRenderer() { renderer = CosmosRenderer() }
    public override func destroyRenderer() { renderer = nil }
    public override var rendererDevice: MTLDevice? { renderer?.device }
    public override func stepScene(dt: Double, calm: Double?) {
        if let c = calm { scene.step(dt: dt, motion: c, speed: 1.8, fx: 1.6) } else { scene.step(dt: dt) }
    }
    public override func settleScene() { scene.settle(seconds: 4) }
    public override var sceneEasing: Bool { scene.interactive }
    public override var sceneSettled: Bool { scene.settled }
    public override func framePhase(animating: Bool) -> Float { animating ? Float(frameNo % 97) : 0 }
    public override func renderFrame(layer: CAMetalLayer, target: MTLTexture?, phase: Float) -> Bool {
        guard let renderer else { return false }
        if let t = target { renderer.drawOffscreen(scene, target: t, seed: phase); return true }
        return renderer.draw(scene, layer: layer, seed: phase)
    }
    public override func frameDidDraw() { updateLabels() }
    public override func setScenePixelScale(_ s: Double) { scene.pixelScale = s }
    public override var calmUsesPacer: Bool { true }
    public override func motionDidChange() { if motion == .still { scene.setPointer(nx: 0.5, ny: 0.5, inside: false) } }
    public override func renderIdleStill(width: Int, height: Int) {
        scene.settle(seconds: 4)
        _ = offscreenImage(pixelsWide: width, pixelsHigh: height, seed: 3)
    }
    /// Any pointer interaction (move, hover, press, focus, unfocus): the display link runs at the display's rate in every motion mode.
    func interact() { boost(); wake(Self.boostSeconds) }

    // MARK: layout

    public override func layout() {
        super.layout()
        for v in [labels, hosting, focusHosting] as [NSView] { v.frame = bounds }
        scene.focusInset = min(300, max(220, Double(bounds.width) * 0.34)) + 28
        let sz = bounds.size
        if ui.size != sz { ui.size = sz }
        scene.setViewport(width: Double(max(sz.width, 1)), height: Double(max(sz.height, 1)))
        layoutSurface()
        drawIdleStillIfAsked()
    }

    // MARK: data in

    /// One new sample (call once per sample, only while the Overview is shown).
    public func ingest(_ i: CosmosInput) {
        input = i
        scene.ingest(i)
        refreshUI()
        sampleAt = clock()
        wake(1.1)
    }

    /// A CPU jump of a process (SampleDiffer): the light runs along the filaments to its app.
    public func pulse(processID: String) {
        guard motion != .still, let app = input.appOfProcess[processID] else { return }
        scene.spike(appID: app)
        wake(1.6)
    }

    // MARK: overlays (text) from the real numbers

    private static func pressureColor(_ level: Int) -> Color {
        level >= 4 ? Color(red: 1, green: 0.29, blue: 0.23) : (level >= 2 ? Color(red: 1, green: 0.69, blue: 0.29) : Color(red: 0.27, green: 0.88, blue: 0.63))
    }
    private static func swiftColor(_ c: SIMD3<Double>) -> Color { Color(red: c.x, green: c.y, blue: c.z) }

    func refreshUI() {
        let a = CosmosMapping.answer(input)
        let pc = Self.pressureColor(a.pressureLevel)
        var w1: [CosmosUIModel.Word] = []
        if let u = CosmosMapping.usedFraction(input) {
            w1 = [.init("Memory "), .init("\(Int((u * 100).rounded()))%", strong: true), .init(" used \u{00B7} pressure "), .init(a.pressure, strong: true, color: pc)]
        } else { w1 = [.init("Memory not readable")] }
        var w2: [CosmosUIModel.Word] = []
        if a.gpuLeads, let gp = a.gpuPercent {
            w2 = [.init("GPU "), .init("\(gp)%", strong: true), .init(" busy")]
            if let n = a.gpuApp, let s = a.gpuAppShare { w2 += [.init(" \u{00B7} "), .init(n, strong: true), .init(" is using "), .init(s, strong: true), .init(" of the GPU")] }
            if let c = input.coresUsed, input.coresTotal > 0 { w2 += [.init(" \u{00B7} CPU "), .init("\(Int(clamp(c / Double(input.coresTotal) * 100, 0, 100).rounded()))%", strong: true)] }
        } else if let c = input.coresUsed, input.coresTotal > 0 {
            w2 = [.init("CPU "), .init("\(Int(clamp(c / Double(input.coresTotal) * 100, 0, 100).rounded()))%", strong: true), .init(" busy")]
            if let n = a.topApp, let s = a.topShare { w2 += [.init(" \u{00B7} "), .init(n, strong: true), .init(" is using "), .init(s + "%", strong: true), .init(" of the Mac")] }
        } else { w2 = [.init("CPU not readable")] }
        if !a.gpuLeads, let gp = a.gpuPercent { w2 += [.init(" \u{00B7} GPU "), .init("\(gp)%", strong: true), .init(" busy")] }
        if let f = a.fans { w2 += [.init(" \u{00B7} "), .init(f, strong: a.fansStrong)] }
        if let st = input.storage { w2 += [.init(" \u{00B7} Storage "), .init("\(st.freeText)", strong: true)] }
        if ui.fans != (a.fans != nil) { ui.fans = a.fans != nil }
        let aurora = input.gpu?.available == true
        if ui.gpuAurora != aurora { ui.gpuAurora = aurora }
        if ui.storageRing != (input.storage != nil) { ui.storageRing = input.storage != nil }
        ui.line1Words = w1; ui.line2Words = w2
        ui.line1 = w1.map(\.text).joined(); ui.line2 = w2.map(\.text).joined()
        ui.pressureColor = pc
        ui.chips = scene.shownBodies.map {
            CosmosUIModel.Chip(id: $0.id, name: $0.name, color: Self.swiftColor($0.color),
                               detail: "\($0.cpuCores.map { Fmt.cores($0) } ?? Fmt.unavailable) CPU, \(Fmt.bytes($0.footprint)) memory")
        }
        refreshFocus()
        refreshTip()
        setAccessibilityValue(ui.line1 + ". " + ui.line2)
    }

    private func refreshFocus() {
        guard let id = scene.focusID, let b = scene.info(id) else { if ui.focus != nil { ui.focus = nil }; if ui.focusedID != nil { ui.focusedID = nil }; return }
        if ui.focusedID != id { ui.focusedID = id }
        let rows = CosmosMapping.moons(CosmosApp(id: b.id, name: b.name, isApp: true, footprint: 0, cpuCores: nil, processCount: b.processCount, cpuHistory: [], procs: b.procs)).prefix(8).map { p in
            CosmosUIModel.ProcRow(id: p.id, name: p.name, detail: "\(Fmt.bytes(p.footprint ?? 0)) \u{00B7} \(p.cpuCores.map { String(format: "%.2fc", $0) } ?? Fmt.unavailable)")
        }
        let nf = CosmosUIModel.Focus(id: b.id, name: b.name, color: Self.swiftColor(b.color), cpu: b.cpuCores.map { Fmt.cores($0) } ?? Fmt.unavailable,
                                       memory: Fmt.bytes(b.footprint), processes: "\(b.processCount)", rows: Array(rows))
        if ui.focus != nf { ui.focus = nf }
    }

    private var hovered: CosmosHit?
    private var ptr = NSPoint.zero
    /// The tooltip rides with the pointer as a frame change of its own small view, never a SwiftUI update.
    private func placeTip() {
        let show = ui.tip != nil
        if tipHosting.isHidden == show { tipHosting.isHidden = !show }
        guard show else { return }
        let px = ptr.x + 18 + tipSize.width > bounds.width - 8 ? ptr.x - 18 - tipSize.width : ptr.x + 18
        let py = min(max(8, ptr.y + 14), bounds.height - tipSize.height - 8)
        let o = CGPoint(x: max(8, px), y: py)
        if tipHosting.frame.origin != o { tipHosting.setFrameOrigin(o) }
    }
    private func setTip(_ t: CosmosUIModel.Tip?) { if ui.tip != t { ui.tip = t } }
    private func refreshTip() {
        defer { placeTip() }
        guard let h = hovered else { setTip(nil); return }
        switch h {
        case .body(let id):
            guard let b = scene.info(id) else { setTip(nil); return }
            let share = b.cpuCores.map { CosmosMapping.percentText(CosmosMapping.share(cores: $0, of: input.coresTotal)) }
            var cpu = "CPU " + (b.cpuCores.map { Fmt.cores($0) } ?? Fmt.unavailable)
            if let share { cpu += " \u{00B7} " + share + "% of the Mac" }
            let memPct = input.memTotal > 0 ? CosmosMapping.percentText(Double(b.footprint) / Double(input.memTotal) * 100) : nil
            var mem = "Memory " + Fmt.bytes(b.footprint)
            if let memPct { mem += " \u{00B7} " + memPct + "% of " + Fmt.bytes(input.memTotal) }
            setTip(.init(title: b.name, color: Self.swiftColor(b.color), lines: [cpu, mem, "\(b.processCount) processes"],
                           hint: scene.focusID == nil ? "Click to fly in and see its processes." : nil))
        case .moon(let id):
            guard let fid = scene.focusID, let b = scene.info(fid), let p = b.procs.first(where: { $0.id == id }) else { setTip(nil); return }
            setTip(.init(title: p.name, color: Self.swiftColor(b.color),
                           lines: ["pid \(p.pid) \u{00B7} \(p.footprint.map { Fmt.bytes($0) } ?? Fmt.unavailable) \u{00B7} \(p.cpuCores.map { String(format: "%.2f", $0) } ?? Fmt.unavailable) cores"],
                           hint: "Click to select it in the inspector."))
        }
    }

    // MARK: user actions

    public func focus(_ id: String?) {
        scene.setFocus(id)
        hovered = nil; scene.setHover(nil); setTip(nil); placeTip()
        refreshFocus()
        interact()
    }

    private func hoverChip(_ id: String?) {
        scene.setHover(id.map { .body(id: $0) })
        interact()
    }

    private func setHover(_ h: CosmosHit?) {
        if h != hovered { hovered = h; scene.setHover(h); interact(); NSCursor.pointingHand.set(); if h == nil { NSCursor.arrow.set() } }
        refreshTip()
    }

    /// The glass cards (answer, legend, chips, focus panel) are obstacles the labels are placed around.
    private func updateLabels() { labels.update(scene.labels(), obstacles: Array(ui.hot.values)) }

    private func isHot(_ p: NSPoint) -> Bool { ui.hot.values.contains { $0.contains(p) } }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard let sv = superview else { return super.hitTest(point) }
        let p = convert(point, from: sv)
        guard bounds.contains(p) else { return nil }
        // Each hosting view answers for its own hot rects only: the focus view is always full-size, so asking it first
        // swallowed every click meant for the overlay ("?" button, chips) even while it was hidden.
        if let f = ui.hot["focus"], f.contains(p), let v = focusHosting.hitTest(p) { return v }
        if ui.hot.contains(where: { $0.key != "focus" && $0.value.contains(p) }), let v = hosting.hitTest(p) { return v }
        return self
    }

    public override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if isHot(p) { setHover(nil); scene.setPointer(nx: 0.5, ny: 0.5, inside: false); return }
        ptr = p; lastPointerMove = clock()
        if motion != .still { scene.setPointer(nx: Double(p.x / max(bounds.width, 1)), ny: Double(p.y / max(bounds.height, 1)), inside: true) }
        setHover(scene.pick(x: Double(p.x), y: Double(p.y)))
        interact()
    }
    public override func mouseExited(with e: NSEvent) {
        scene.setPointer(nx: 0.5, ny: 0.5, inside: false); setHover(nil); interact()
    }
    public override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(e.locationInWindow, from: nil)
        down = p
        // immediate feedback on the press: the body dips, flashes and sends a ripple, on the very next frame
        if !isHot(p) { scene.setPressed(scene.pick(x: Double(p.x), y: Double(p.y))) }
        interact()
    }
    public override func mouseUp(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        scene.setPressed(nil); interact()
        guard let d = down else { return }
        down = nil
        if hypot(p.x - d.x, p.y - d.y) > 6 { return }
        switch scene.pick(x: Double(p.x), y: Double(p.y)) {
        case .body(let id)?: if scene.focusID != id { focus(id) }
        case .moon(let id)?: onSelectProcess?(id)
        case nil: if scene.focusID != nil { focus(nil) }
        }
    }
    public override func keyDown(with e: NSEvent) {
        if e.keyCode == 53, closeLegendOrFocus() { return }
        super.keyDown(with: e)
    }
    public override func cancelOperation(_ sender: Any?) { _ = closeLegendOrFocus() }
    /// Escape: closes the "How to read it" panel first, then leaves a focused app.
    @discardableResult private func closeLegendOrFocus() -> Bool {
        if ui.legendOn { ui.setLegend(false); return true }
        if scene.focusID != nil { focus(nil); return true }
        return false
    }

    // MARK: offscreen (tests, shots, bench): never needs a window on screen

    /// Renders the current state to an image (Metal frame, labels and the glass overlay), all offscreen.
    /// The view must sit in a window that is never ordered front.
    public func offscreenImage(pixelsWide: Int, pixelsHigh: Int, seed: Float = 0) -> CGImage? {
        acquireGPU(); guard let renderer else { return nil }
        scene.setViewport(width: Double(bounds.width), height: Double(bounds.height))
        scene.pixelScale = Double(pixelsWide) / Double(max(bounds.width, 1))
        guard let img = renderer.renderImage(scene, width: pixelsWide, height: pixelsHigh, seed: seed) else { return nil }
        showStill(img)
        updateLabels()
        layoutSubtreeIfNeeded()
        return img
    }

    // MARK: hooks for tests, shots and the bench (nothing here is used by the app)

    /// Behaves like the pointer resting on an app (or a process of the focused app) at a point.
    public func debugHover(_ h: CosmosHit?, at p: CGPoint = .zero) {
        ptr = p; hovered = h; scene.setHover(h); refreshTip()
    }
    /// The pointer position (view points) of an app's label anchor, for placing a tooltip.
    public func debugAnchor(of id: String) -> CGPoint? { scene.screenPosition(of: id).map { CGPoint(x: $0.x, y: $0.y) } }
    public func debugFrame(seed: Float = 0) { drawFrame(animating: false, phase: seed) }
    /// The rectangles of the labels as last placed (tests).
    public var debugLabelRects: [(id: String, text: String, rect: CGRect)] { labels.placed }
}
