import AppKit
import SwiftUI
import QuartzCore
import Metal
import LucidCore
import LucidCosmos
import LucidInsight
import LucidDesign

/// The Overview picture "Holographic vitals": the Metal view, the glass overlays and the frame pacing.
/// Same motion rules as the Neural cosmos (Full / Calm / Still, `live`), the same CosmosMotion values.
@MainActor
public final class VitalsPanelView: MetalPictureHost {
    public let ui = VitalsUIModel()
    public let scene = VitalsScene()
    public private(set) var renderer: VitalsRenderer?
    public var onSelectProcess: ((String) -> Void)?
    public var onSelectApp: ((String) -> Void)?

    private var hosting: NSHostingView<VitalsOverlay>!
    private var input = VitalsInput()
    private var keeper = VitalsLaneKeeper()

    public override init(frame: NSRect) {
        super.init(frame: frame)
        createRenderer()
        scene.calm = true                                  // the default motion is Calm
        // Without a device the layer hands out no drawables, and the live panel stays black (offscreen paths never use the layer).
        metal.metalLayer.device = rendererDevice
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.008, green: 0.016, blue: 0.04, alpha: 1).cgColor
        hosting = NSHostingView(rootView: VitalsOverlay(model: ui))
        hosting.sizingOptions = []
        hosting.layer?.backgroundColor = .clear
        addSubview(hosting)
        setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel("Holographic vitals, a picture of this Mac's CPU, memory, GPU and network")
        ui.onSelectApp = { [weak self] id in self?.onSelectApp?(id) }
        ui.onSelectProcess = { [weak self] id in self?.onSelectProcess?(id) }
        ui.onUnfocus = { [weak self] in self?.focus(nil) }
        applyLayout()
    }
    public required init?(coder: NSCoder) { fatalError() }
    // MARK: the picture's side of the shared host

    public override func createRenderer() { renderer = VitalsRenderer() }
    public override func destroyRenderer() { renderer = nil }
    public override var rendererDevice: MTLDevice? { renderer?.device }
    public override func stepScene(dt: Double, calm: Double?) {
        if let c = calm { scene.step(dt: dt, motion: c) } else { scene.step(dt: dt) }
    }
    public override func settleScene() { scene.settle(seconds: 1.5) }
    public override var sceneEasing: Bool { !scene.settled }
    public override var sceneSettled: Bool { scene.settled }
    public override func renderFrame(layer: CAMetalLayer, target: MTLTexture?, phase: Float) -> Bool {
        guard let renderer else { return false }
        if let t = target { renderer.drawOffscreen(scene, target: t, time: scene.rt); return true }
        return renderer.draw(scene, layer: layer, time: scene.rt)
    }
    public override func setScenePixelScale(_ s: Double) { scene.pixelScale = s }
    public override func motionDidChange() {
        scene.calm = motion == .calm
        if motion == .still { scene.setPointer(x: 0, y: 0, inside: false); scene.prime() }
    }
    public override func renderIdleStill(width: Int, height: Int) {
        ui.flat = true                                 // materials cannot be drawn offscreen
        scene.prime()
        _ = offscreenImage(pixelsWide: width, pixelsHigh: height, time: 3)
    }

    // MARK: layout

    public override func layout() {
        super.layout()
        hosting.frame = bounds
        let sz = bounds.size
        if ui.size != sz { ui.size = sz }
        scene.setViewport(width: Double(max(sz.width, 1)), height: Double(max(sz.height, 1)))
        applyLayout()
        layoutSurface()
        drawIdleStillIfAsked()
    }

    /// Copies the layout the scene chose (design width, scale, offsets) and the rest positions of labels and cards to the overlay.
    private func applyLayout() {
        let L = scene.layout
        if ui.wd != L.wd { ui.wd = L.wd }
        if ui.k != L.k { ui.k = L.k }
        if ui.ox != L.ox { ui.ox = L.ox }
        if ui.oy != L.oy { ui.oy = L.oy }
        refreshUI()
    }

    // MARK: data in

    /// One new sample (call once per sample, only while the Overview is shown). `history` is the model's last minute of vitals.
    public func ingest(_ s: Snapshot, history: VitalsHistory, cooling: CoolingState? = nil, gpu: GPUState? = nil, storage: StoragePicture? = nil) {
        var i = VitalsInput(s, keeper: &keeper, history: history)
        i.cooling = cooling; i.storage = storage
        if let gpu { i.gpu = gpu }
        ingest(i)
    }
    public func ingest(_ i: VitalsInput) {
        input = i
        scene.ingest(i)
        if motion == .still { scene.prime() }
        refreshUI()
        sampleAt = clock()
        // 60 fps only while the new values ease in; the tail of the ease runs at the idle 30 fps (live CPU budget).
        wake(0.7)
    }

    /// A CPU jump of a process (SampleDiffer): a cascade runs from its lane to the vitals.
    public func pulse(processID: String) {
        guard motion != .still else { return }
        scene.spike(processID: processID)
        wake(motion == .calm ? 2.4 : 1.6)
    }

    // MARK: overlays (text) from the real numbers

    private static func color(_ c: SIMD3<Float>) -> Color { Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z)) }

    func refreshUI() {
        let i = input
        let a = VitalsMapping.answer(i)
        let pc = Self.color(VitalsMapping.pressureColor(i.pressureLevel))
        ui.pressureColor = pc
        var w1: [VitalsUIModel.Word] = []
        let dimSep = VitalsUIModel.Word(" \u{00B7} ", color: Color(red: 0.44, green: 0.53, blue: 0.68))
        if a.gpuLeads, let gp = a.gpuPercent {
            w1 = [.init("GPU "), .init("\(gp)% busy", strong: true)]
            if let n = a.gpuApp, let s = a.gpuShare { w1 += [dimSep, .init(n, strong: true, color: Self.color(VitalsMapping.ringColors[2])), .init(" is using "), .init(s, strong: true), .init(" of the GPU")] }
            if let c = a.cpuPercent { w1 += [dimSep, .init("CPU \(c)%")] }
        } else if let c = a.cpuPercent {
            w1 = [.init("CPU "), .init("\(c)% busy", strong: true)]
            if let n = a.topName, let s = a.topShare, let l = a.topLane {
                w1 += [.init(" \u{00B7} ", color: Color(red: 0.44, green: 0.53, blue: 0.68)), .init(n, strong: true, color: Self.color(VitalsMapping.laneColors[min(l, 5)])), .init(" is using "), .init(s + "%", strong: true), .init(" of the Mac")]
            } else { w1 += [.init(" \u{00B7} ", color: Color(red: 0.44, green: 0.53, blue: 0.68)), .init("nothing heavy right now")] }
        } else { w1 = [.init("CPU not readable")] }
        var w2: [VitalsUIModel.Word] = []
        let sep = VitalsUIModel.Word(" \u{00B7} ", color: Color(red: 0.44, green: 0.53, blue: 0.68))
        if let m = a.memPercent { w2 = [.init("Memory "), .init("\(m)% used", strong: true), sep, .init("pressure "), .init(a.pressure, strong: true, color: pc)] } else { w2 = [.init("Memory not readable")] }
        if let s = a.swapText { w2 += [sep, .init(s)] }
        if !a.gpuLeads, let gp = a.gpuPercent { w2 += [sep, .init("GPU "), .init("\(gp)% busy", strong: true)] }
        w2 += [sep, .init("\(a.processes) processes")]
        if let f = i.cooling?.shortLine { w2 += [sep, .init(f, strong: (i.cooling?.level ?? .idle) >= .hard)] }
        ui.line1 = w1; ui.line2 = w2
        ui.answerText = (w1 + [.init(". ")] + w2).map(\.text).joined()
        // lane labels at rest (static positions) and their numbers
        let fl = focus
        ui.labels = i.lanes.enumerated().map { (n, l) in
            let pct = l.cores > 0.02 ? max(1, Int(VitalsMapping.share(cores: l.cores, of: i.coresTotal).rounded())) : Int(VitalsMapping.share(cores: l.cores, of: i.coresTotal).rounded())
            let value = "\(pct)%\u{2002}\(String(format: l.cores >= 1 ? "%.1f" : "%.2f", l.cores)) cores"
            return .init(id: n, name: l.name, value: value, color: Self.color(VitalsMapping.laneColors[min(n, 5)]), appID: l.appID,
                         anchor: scene.labelAnchor(n, focused: false, isFocusedLane: false),
                         anchorFocused: scene.labelAnchor(n, focused: fl != nil, isFocusedLane: fl == n))
        }
        ui.cards = cards()
        let strip = stripModel()
        if strip != ui.strip { ui.strip = strip }
        let sw = i.storage.map { VitalsUIModel.StorageWords(free: $0.freeText, total: $0.totalText, rates: $0.arrowText ?? $0.rateText, busy: $0.busyText, busyPct: $0.busy ?? 0, used: $0.usedFraction) }
        if sw != ui.storage { ui.storage = sw }
        refreshFocus()
        refreshTip()
        setAccessibilityValue(ui.answerText)
    }

    /// The cooling strip's words (nil without fans). Strength follows the same mapping as the ring and trace in the scene.
    private func stripModel() -> VitalsUIModel.Strip? {
        guard let c = input.cooling, c.hasFans else { return nil }
        let col = VitalsMapping.fanColor(c)
        let top = c.fans.first?.max ?? FanMotion.referenceMaxRPM
        return .init(big: CoolingText.rpm(c.rpm), unit: " rpm", sub: VitalsMapping.fanSub(c), range: VitalsMapping.fanRange(input.history.fan, top: top), color: Self.color(col), origin: scene.fanStripOrigin(),
                     alpha: 0.5 + 0.5 * VitalsMapping.fanGain(c))
    }

    private func cards() -> [VitalsUIModel.Card] {
        let i = input
        let h = i.history
        let rv = VitalsMapping.ringValues(i)
        func pct(_ x: Double) -> Int { Int((x * 100).rounded()) }
        func rng(_ s: [Double], _ f: (Double) -> String) -> String {
            guard s.count >= 2, let r = VitalsMapping.range(s) else { return "" }
            let secs = max(2, (s.count - 1) * 2)
            return "\(secs) s: " + f(r.lo) + "\u{2013}" + f(r.hi)
        }
        let rc = VitalsMapping.ringColors
        let press = VitalsMapping.pressureColor(i.pressureLevel)
        var out: [VitalsUIModel.Card] = []
        // CPU
        if let c = i.coresUsed, let v = rv[0] {
            out.append(.init(id: 0, title: "CPU", big: "\(pct(v))", unit: "%", sub: String(format: "%.1f of %d cores busy", c, i.coresTotal), range: rng(h.cpu) { "\(pct($0))" } + (h.cpu.count < 2 ? "" : "%"), badge: "", color: Self.color(rc[0]), origin: scene.cardOrigin(0)))
        } else { out.append(.init(id: 0, title: "CPU", big: Fmt.unavailable, unit: "", sub: "not readable", range: "", badge: "", color: Self.color(rc[0]), origin: scene.cardOrigin(0))) }
        // Memory
        if let u = i.memUsed, let v = rv[1] {
            out.append(.init(id: 1, title: "Memory", big: "\(pct(v))", unit: "%", sub: String(format: "%.1f of %.0f GB", Double(u) / 1_073_741_824, Double(i.memTotal) / 1_073_741_824) + (i.swapUsedMiB.map { $0 >= 1 ? " \u{00B7} swap " + Fmt.mib($0) : "" } ?? ""), range: rng(h.memory) { "\(pct($0))" } + (h.memory.count < 2 ? "" : "%"),
                           badge: VitalsMapping.pressureName(i.pressureLevel), color: Self.color(press), origin: scene.cardOrigin(1)))
        } else { out.append(.init(id: 1, title: "Memory", big: Fmt.unavailable, unit: "", sub: "not readable", range: "", badge: "", color: Self.color(press), origin: scene.cardOrigin(1))) }
        // GPU (the card that used to show swap; swap is a line of the Memory card now)
        if let g = i.gpu, g.available, let v = rv[2] {
            var bits: [String] = []
            if let w = g.watts { bits.append(String(format: "%.0f W", w)) }
            if let f = g.freqMHz { bits.append(GPUText.mhz(f)) }
            if g.level >= .light, let t = g.top { bits.append(t.name) }
            let sub = bits.isEmpty ? (g.cores.map { "\($0) cores" } ?? "graphics chip") : bits.joined(separator: " \u{00B7} ")
            out.append(.init(id: 2, title: "GPU", big: "\(pct(v))", unit: "%", sub: sub, range: rng(h.gpu) { "\(pct($0))" }.isEmpty ? "" : rng(h.gpu) { "\(pct($0))" } + "%", badge: "", color: Self.color(rc[2]), origin: scene.cardOrigin(2)))
        } else { out.append(.init(id: 2, title: "GPU", big: Fmt.unavailable, unit: "", sub: "not readable", range: "", badge: "", color: Self.color(rc[2]), origin: scene.cardOrigin(2))) }
        // Network
        if i.netIn != nil || i.netOut != nil {
            let tot = (i.netIn ?? 0) + (i.netOut ?? 0)
            let t = VitalsMapping.rateText(tot)
            let parts = t.split(separator: " ", maxSplits: 1).map(String.init)
            let peak = VitalsMapping.range(h.net).map { "peak " + VitalsMapping.rateText(max($0.hi, tot)) } ?? ""
            out.append(.init(id: 3, title: "Network", big: parts.first ?? t, unit: parts.count > 1 ? " " + parts[1] : "", sub: "in \(VitalsMapping.rateText(i.netIn ?? 0)) \u{00B7} out \(VitalsMapping.rateText(i.netOut ?? 0))", range: peak, badge: "", color: Self.color(rc[3]), origin: scene.cardOrigin(3)))
        } else { out.append(.init(id: 3, title: "Network", big: Fmt.unavailable, unit: "", sub: "needs the root helper", range: "", badge: "", color: Self.color(rc[3]), origin: scene.cardOrigin(3))) }
        return out
    }

    private func laneInfoLines(_ n: Int) -> (VLane, [String], String) {
        let l = input.lanes[n]
        let share = VitalsMapping.percentText(VitalsMapping.share(cores: l.cores, of: input.coresTotal))
        let big = "\(share)% of the Mac \u{00B7} \(Fmt.cores(l.cores))"
        var lines = ["\(l.processCount) processes" + (l.footprint.map { " \u{00B7} " + Fmt.bytes($0) } ?? "")]
        let hs = l.history.map(Double.init)
        if let r = VitalsMapping.range(hs) { lines.append(String(format: "%d s: %.2f\u{2013}%.2f cores", max(1, hs.count - 1), r.lo, r.hi)) }
        if let top = l.procs.first, (top.cpuCores ?? 0) > 0.005 { lines.append("busiest: \(String(top.name.prefix(26))) " + String(format: "%.2f", top.cpuCores ?? 0)) } else { lines.append("idle") }
        return (l, lines, big)
    }

    private func refreshFocus() {
        guard let n = focus, n < input.lanes.count else { ui.focus = nil; return }
        let (l, _, _) = laneInfoLines(n)
        let top = max(0.25, l.procs.first?.cpuCores ?? 0.25)
        let rows = l.procs.prefix(6).map { p in
            VitalsUIModel.ProcRow(id: p.id, name: p.name, cores: p.cpuCores.map { String(format: "%.2f cores", $0) } ?? Fmt.unavailable, memory: p.footprint.map { Fmt.bytes($0) } ?? Fmt.unavailable, fraction: min(1, (p.cpuCores ?? 0) / top))
        }
        ui.focus = .init(lane: n, name: l.name, color: Self.color(VitalsMapping.laneColors[min(n, 5)]),
                         sub: "\(l.processCount) processes \u{00B7} \(Fmt.cores(l.cores))" + (l.footprint.map { " \u{00B7} " + Fmt.bytes($0) } ?? ""), rows: Array(rows), more: max(0, l.processCount - rows.count))
    }

    private var hovered: Int?
    private var ptr = NSPoint.zero
    private func refreshTip() {
        guard let n = hovered, n < input.lanes.count else { if ui.tip != nil { ui.tip = nil }; return }
        let (l, lines, big) = laneInfoLines(n)
        ui.tip = .init(title: l.name, color: Self.color(VitalsMapping.laneColors[min(n, 5)]), big: big, lines: lines, x: ptr.x, y: ptr.y)
    }

    // MARK: user actions

    public var focus: Int? { scene.focus }

    public func focus(_ lane: Int?) {
        scene.setFocus(lane)
        hovered = nil; scene.setHover(nil); ui.tip = nil
        refreshUI()
        boost()
        wake(1.8)
    }

    private func setHover(_ h: Int?) {
        if h != hovered { hovered = h; scene.setHover(h); boost(); wake(0.9); if h != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() } }
        refreshTip()
    }

    private func isHot(_ p: NSPoint) -> Bool { ui.hot.values.contains { $0.contains(p) } }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard let sv = superview else { return super.hitTest(point) }
        let p = convert(point, from: sv)
        guard bounds.contains(p) else { return nil }
        if isHot(p), let v = hosting.hitTest(p) { return v }
        return self
    }

    public override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if isHot(p) { setHover(nil); scene.setPointer(x: 0, y: 0, inside: false); return }
        ptr = p; lastPointerMove = clock(); boost()
        if motion != .still { scene.setPointer(x: Double(p.x), y: Double(p.y), inside: true) }
        setHover(scene.pick(x: Double(p.x), y: Double(p.y)))
        wake(motion == .full ? 0.5 : 1.0)
    }
    public override func mouseExited(with e: NSEvent) {
        scene.setPointer(x: 0, y: 0, inside: false); setHover(nil); wake(1.2)
    }
    public override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        down = convert(e.locationInWindow, from: nil)
    }
    public override func mouseUp(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard let d = down else { return }
        down = nil
        if hypot(p.x - d.x, p.y - d.y) > 6 { return }
        let h = scene.pick(x: Double(p.x), y: Double(p.y))
        if let h { focus(scene.focus == h ? nil : h) } else if scene.focus != nil { focus(nil) }
    }
    public override func keyDown(with e: NSEvent) {
        if e.keyCode == 53, closeLegendOrFocus() { return }
        super.keyDown(with: e)
    }
    public override func cancelOperation(_ sender: Any?) { _ = closeLegendOrFocus() }
    /// Escape: closes the "How to read it" panel first, then leaves a focused body.
    @discardableResult private func closeLegendOrFocus() -> Bool {
        if ui.legendOn { ui.setLegend(false); return true }
        if scene.focus != nil { focus(nil); return true }
        return false
    }

    // MARK: offscreen (tests, shots, bench): never needs a window on screen

    /// Renders the current state to an image (Metal frame and the glass overlay), all offscreen. The view must sit in a window that is never ordered front.
    public func offscreenImage(pixelsWide: Int, pixelsHigh: Int, time: Double = 0) -> CGImage? {
        acquireGPU(); guard let renderer else { return nil }
        if ui.size != bounds.size { ui.size = bounds.size }
        scene.setViewport(width: Double(bounds.width), height: Double(bounds.height))
        applyLayout()
        scene.pixelScale = Double(pixelsWide) / Double(max(bounds.width, 1))
        guard let img = renderer.renderImage(scene, width: pixelsWide, height: pixelsHigh, time: time) else { return nil }
        showStill(img)
        layoutSubtreeIfNeeded()
        return img
    }

    // MARK: hooks for tests, shots and the bench (nothing here is used by the app)

    /// Behaves like the pointer resting on a lane at a point.
    public func debugHover(_ lane: Int?, at p: CGPoint = .zero) { ptr = p; hovered = lane; scene.setHover(lane); refreshTip() }
    public func debugFocus(_ lane: Int?) { focus(lane) }
    /// Where the lane's trace sits in view points (to place a pointer), at the current camera.
    public func debugAnchor(ofLane l: Int) -> CGPoint? {
        guard l < input.lanes.count else { return nil }
        let g = scene.laneGeom(l)
        let p = scene.project(scene.vp, g.ox + g.len * 0.45, g.oy, g.oz)
        return CGPoint(x: p.x, y: p.y)
    }
    public func debugFrame() { drawFrame(animating: false) }
}

extension VitalsScene {
    /// True while the user or a cascade moves something (Full then asks for display rate).
    public var interactive: Bool { !casc.isEmpty || focus != nil || hover != nil || !springsSettled }
}
