import AppKit
import SwiftUI
import QuartzCore
import Metal
import LucidCosmos
import LucidDesign
import LucidInsight

/// The Overview picture "Glass instruments": the Metal view, the glass overlays, the app chips and the frame pacing.
/// Motion modes are the cosmos's (`CosmosMotion`): Full = ambient motion, Calm = move about 1 s after each sample, Still = one frame.
@MainActor
public final class InstrumentsPanelView: MetalPictureHost {
    public let ui = InstrumentsUIModel()
    public let scene = InstrumentsScene()
    public private(set) var renderer: InstrumentsRenderer?
    /// A click on an app chip: select that app (same as the cosmos's onSelectApp).
    public var onSelectApp: ((String) -> Void)?

    private var hosting: NSHostingView<InstrumentsOverlay>!
    private var chipViews: [String: InstrumentsChipLayerView] = [:]
    private var input = InstrumentsInput()

    public override init(frame: NSRect) {
        super.init(frame: frame)
        createRenderer()
        // Without a device the layer hands out no drawables, and the live panel stays black (offscreen paths never use the layer).
        metal.metalLayer.device = rendererDevice
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.012, green: 0.016, blue: 0.03, alpha: 1).cgColor
        hosting = NSHostingView(rootView: InstrumentsOverlay(model: ui))
        hosting.sizingOptions = []
        hosting.layer?.backgroundColor = .clear
        addSubview(hosting)
        setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel("Glass instruments, dials for this Mac's CPU, GPU, memory, swap and network")
    }
    public required init?(coder: NSCoder) { fatalError() }
    public var drawablesAcquired: Int { renderer?.drawablesGot ?? 0 }
    public var drawablesMissed: Int { renderer?.drawablesMissed ?? 0 }

    // MARK: the picture's side of the shared host

    public override func createRenderer() { renderer = InstrumentsRenderer() }
    public override func destroyRenderer() { renderer = nil }
    public override var rendererDevice: MTLDevice? { renderer?.device }
    public override func stepScene(dt: Double, calm: Double?) {
        if let c = calm { scene.step(dt: dt, calm: c) } else { scene.step(dt: dt) }
    }
    public override func settleScene() { scene.settle() }
    public override var sceneEasing: Bool { scene.interactive }
    public override var sceneSettled: Bool { scene.settled }
    public override func framePhase(animating: Bool) -> Float { animating ? Float(frameNo % 97) + 0.37 : 0.5 }
    public override func renderFrame(layer: CAMetalLayer, target: MTLTexture?, phase: Float) -> Bool {
        guard let renderer else { return false }
        if let t = target { renderer.drawOffscreen(scene, target: t, grain: phase); return true }
        return renderer.draw(scene, layer: layer, grain: phase)
    }
    public override func frameDidDraw() {
        layoutChips()
        if ui.event != nil && scene.simT - scene.evT > 5 { ui.event = nil }
    }
    public override func setScenePixelScale(_ s: Double) { scene.pixelScale = s }
    public override func motionDidChange() { if motion == .still { scene.setPointer(nil) } }
    public override func renderIdleStill(width: Int, height: Int) {
        scene.settle()
        _ = offscreenImage(pixelsWide: width, pixelsHigh: height)
    }

    // MARK: layout

    public override func layout() {
        super.layout()
        hosting.frame = bounds
        let sz = bounds.size
        if ui.size != sz { ui.size = sz }
        scene.setViewport(width: Double(max(sz.width, 1)), height: Double(max(sz.height, 1)))
        updateFrames()
        layoutChips()
        layoutSurface()
        drawIdleStillIfAsked()
    }

    private func updateFrames() {
        let k = scene.K
        let f = scene.dials.map { d -> InstrumentsUIModel.DialFrame in let p = scene.screen(d.cx, d.cy); return .init(x: p.x, y: p.y, r: d.R * k) }
        if f != ui.frames { ui.frames = f }
        let c = InstrumentsMapping.fanCentre, fp = scene.screen(c.x, c.y)
        let ff = InstrumentsUIModel.DialFrame(x: fp.x, y: fp.y, r: InstrumentsMapping.fanHousing * k)
        if ff != ui.fanFrame { ui.fanFrame = ff }
        let dc = InstrumentsMapping.diskCentre, dp = scene.screen(dc.x, dc.y)
        let df = InstrumentsUIModel.DialFrame(x: dp.x, y: dp.y, r: InstrumentsMapping.diskR * k)
        if df != ui.diskFrame { ui.diskFrame = df }
    }

    // MARK: chips (Core Animation layers: moved each drawn frame without touching SwiftUI; their text changes once per sample)

    /// Chip text and size follow the panel (K = panel size / the 1280 x 720 composition), never smaller than the readable minimum.
    private var chipScale: Double { min(1.15, max(0.92, scene.K)) }
    private func chipSize() -> CGSize {
        let s = chipScale, k = scene.K
        // The slot between two chip centres is 196.8 composition points wide; the chip fills it, less a gap.
        return CGSize(width: min(InstrumentsScene.chipW * s * 1.12, 196.8 * k - 6), height: (InstrumentsScene.chipH * s).rounded())
    }
    private func chipFrame(_ c: InstrumentsScene.Chip) -> CGRect {
        let sz = chipSize()
        let p = scene.screen(c.x.x, InstrumentsScene.chipTop + c.dy)
        return CGRect(x: p.x - sz.width / 2, y: p.y, width: sz.width, height: sz.height)
    }
    private func slot(for c: InstrumentsScene.Chip) -> InstrumentsChipLayerView {
        if let s = chipViews[c.id] { return s }
        let s = InstrumentsChipLayerView()
        s.flat = ui.flat
        s.onSelect = { [weak self] in if !c.isElse { self?.onSelectApp?(c.id) } }
        s.alphaValue = 0
        addSubview(s, positioned: .below, relativeTo: hosting)
        chipViews[c.id] = s
        return s
    }
    /// Where each chip view's frame was last put. Between samples a moving chip (rank swap) is moved by its layer transform only:
    /// changing an NSView frame every frame made the enclosing SwiftUI page re-lay out 60+ times a second (50% of a core live).
    private var chipHome: [String: CGRect] = [:]
    private func layoutChips(rehome: Bool = false) {
        let all = scene.allChips
        let sz = chipSize(), sc = chipScale
        let sign: CGFloat = (isFlipped && !(layer?.isGeometryFlipped ?? false)) ? -1 : 1
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for c in all {
            let s = slot(for: c)
            let f = chipFrame(c)
            if rehome || chipHome[c.id]?.size != f.size || chipHome[c.id] == nil {
                if s.frame != f { s.frame = f }
                chipHome[c.id] = f
                if s.layer?.affineTransform() != .identity { s.layer?.setAffineTransform(.identity) }
            } else if let h = chipHome[c.id] {
                let dx = f.origin.x - h.origin.x, dy = (f.origin.y - h.origin.y) * sign
                let t = (abs(dx) < 0.25 && abs(dy) < 0.25) ? CGAffineTransform.identity : CGAffineTransform(translationX: dx, y: dy)
                if s.layer?.affineTransform() != t { s.layer?.setAffineTransform(t) }
            }
            let a = Float(clampD(c.alpha.x, 0, 1))
            if s.layer?.opacity != a { s.layer?.opacity = a }
            s.setScale(sc, size: sz)
        }
        CATransaction.commit()
        for (id, s) in chipViews where !all.contains(where: { $0.id == id }) { s.removeFromSuperview(); chipViews[id] = nil; chipHome[id] = nil }
    }
    private func refreshChipModels() {
        for c in scene.allChips {
            let s = slot(for: c)
            s.flat = ui.flat
            s.set(name: c.name, detail: Self.chipDetail(c), color: Self.nsColor(c.color), selectable: !c.isElse)
        }
    }
    /// Only numbers that were read: a missing value is left out (never a dash); a chip with none shows its name alone.
    static func chipDetail(_ c: InstrumentsScene.Chip) -> String {
        // One metric per chip, so nothing is cut off with an ellipsis: the CPU share (the chips are ranked by it), else the memory.
        if c.isElse || c.cpuRead { return Fmt.cores(c.cpu) }
        if c.memRead { return Fmt.bytes(UInt64(max(0, c.mem))) }
        return ""
    }
    private static func nsColor(_ c: SIMD3<Double>) -> NSColor { NSColor(srgbRed: c.x, green: c.y, blue: c.z, alpha: 1) }
    private static func swiftColor(_ c: SIMD3<Double>) -> Color { Color(red: c.x, green: c.y, blue: c.z) }

    // MARK: data in

    /// One new sample (call once per sample, only while the Overview is shown).
    public func ingest(_ i: InstrumentsInput) {
        input = i
        scene.ingest(i)
        layoutChips(rehome: true)
        refreshUI()
        sampleAt = clock()
        // 60 fps only while the needles ease in; the tail of the ease runs at the idle 30 fps (live CPU budget).
        wake(0.7)
    }

    /// A CPU jump of a process (SampleDiffer): that app's chip and fibres flash.
    public func pulse(processID: String) {
        guard motion != .still, let app = input.appOfProcess[processID] else { return }
        let name = input.apps.first { $0.id == app }?.name ?? "an app"
        scene.spike(appID: app, name: name)
        ui.event = scene.evText
        wake(1.0)
    }

    // MARK: overlays (text) from the real numbers

    private static func pressureColor(_ level: Int) -> Color {
        level >= 4 ? Color(red: 1, green: 0.29, blue: 0.23) : (level >= 2 ? Color(red: 1, green: 0.69, blue: 0.29) : Color(red: 0.27, green: 0.88, blue: 0.63))
    }

    func refreshUI() {
        let a = InstrumentsMapping.answer(input)
        ui.line1Words = a.line1; ui.line2Words = a.line2
        ui.line1 = a.line1.map(\.text).joined(); ui.line2 = a.line2.map(\.text).joined()
        ui.pressureColor = Self.pressureColor(input.pressureLevel)
        ui.coreCount = max(input.coreLoads.count, 0)
        ui.dials = Self.dialTexts(input, netScale: scene.netScaleTarget)
        let fan = InstrumentsUIModel.FanText(readout: InstrumentsMapping.fanReadout(input.cooling), alpha: 0.4 + 0.5 * InstrumentsMapping.fanVisibility(input.cooling))
        if fan != ui.fan { ui.fan = fan }
        let st = Self.storageText(input.storage)
        if st != ui.storage { ui.storage = st }
        refreshChipModels()
        updateFrames()
        refreshTip()
        setAccessibilityValue(ui.line1 + ". " + ui.line2)
    }

    static func storageText(_ s: StoragePicture?) -> InstrumentsUIModel.StorageWords? {
        s.map { .init(free: $0.freeText, total: $0.totalText, rates: $0.rateText, arrows: $0.arrowText, busy: $0.busyText, busyPct: $0.busy ?? 0, used: $0.usedFraction) }
    }

    static func dialTexts(_ i: InstrumentsInput, netScale: Double) -> [InstrumentsUIModel.DialText] {
        let mt = InstrumentsMapping.gb(i.memTotal)
        var cpu = InstrumentsUIModel.DialText(scale: ["0", "25", "50", "75", "100"], name: "CPU")
        if let c = i.coresUsed, i.coresTotal > 0 {
            cpu.readout = "\(Int(clampD(c / Double(i.coresTotal) * 100, 0, 100).rounded()))%"; cpu.unit = String(format: "%.1f of %d cores", c, i.coresTotal)
        } else { cpu.readout = Fmt.unavailable; cpu.unit = "CPU load not read" }
        var mem = InstrumentsUIModel.DialText(scale: InstrumentsMapping.scaleLabels(max: mt), name: "MEMORY")
        if let u = i.memUsed { mem.readout = String(format: "%.1f GB", InstrumentsMapping.gb(u)); mem.unit = "\(Int((Double(u) / Double(max(i.memTotal, 1)) * 100).rounded()))% of \(Fmt.bytes(i.memTotal))" }
        else { mem.readout = Fmt.unavailable; mem.unit = "memory not read" }
        var swap = InstrumentsUIModel.DialText(scale: InstrumentsMapping.shortScale(max: i.swapTotalMiB / 1024), name: "SWAP")
        if !i.memRead { swap.readout = Fmt.unavailable; swap.unit = "swap not read" }
        else if i.swapTotalMiB > 0 { swap.readout = InstrumentsMapping.swapSize(i.swapUsedMiB); swap.unit = "\(Int((i.swapUsedMiB / i.swapTotalMiB * 100).rounded()))% of \(InstrumentsMapping.swapSize(i.swapTotalMiB))" }
        else { swap.readout = "0 MB"; swap.unit = "no swap in use" }
        var net = InstrumentsUIModel.DialText(scale: InstrumentsMapping.shortScale(max: netScale / 1e6), name: "NET \u{00B7} MB/S")
        if let n = i.netTotal { net.readout = InstrumentsMapping.rate(n); let nin = i.netIn ?? 0, nout = i.netOut ?? 0
            if max(nin, nout) >= 1e6 { net.unit = String(format: "\u{2193}%.1f \u{2191}%.1f MB/s", nin / 1e6, nout / 1e6).replacingOccurrences(of: " MB/s", with: " MB") }
            else { net.unit = "\u{2193}\(Int((nin / 1e3).rounded())) \u{2191}\(Int((nout / 1e3).rounded())) KB" } }
        else { net.readout = Fmt.unavailable; net.unit = "network not read" }
        var gpu = InstrumentsUIModel.DialText(scale: ["0", "25", "50", "75", "100"], name: "GPU")
        if let g = i.gpu, g.available {
            gpu.readout = "\(Int(g.busy.rounded()))%"
            gpu.unit = [g.watts.map { String(format: "%.0f W", $0) }, g.freqMHz.map { String(format: "%.1f GHz", $0 / 1000) }].compactMap { $0 }.joined(separator: " \u{00B7} ")
            if gpu.unit.isEmpty { gpu.unit = "busy" }
        } else { gpu.readout = Fmt.unavailable; gpu.unit = "GPU not read" }
        return [cpu, mem, swap, net, gpu]
    }

    // MARK: tooltip

    private var hoveredDial: DialKind?
    private var hoveredFan = false
    private var hoveredChip: InstrumentsScene.Chip?
    private var ptr = NSPoint.zero

    private func row(_ id: Int, _ c: InstrumentsScene.Chip, _ value: String, _ frac: Double) -> InstrumentsUIModel.Row {
        .init(id: id, color: Self.swiftColor(c.color), name: c.name, value: value, frac: frac)
    }
    private func refreshTip() {
        let tot = scene.totals
        let k = scene.K
        if let c = hoveredChip, scene.allChips.contains(where: { $0 === c }) {
            let fr = chipFrame(c)
            let notRead = Fmt.unavailable
            let cpu = c.isElse || c.cpuRead ? "\(Fmt.cores(c.cpu)) \u{00B7} \(Int((InstrumentsMapping.share(c.cpu, of: tot.cpu) * 100).rounded()))%" : notRead
            let mem = c.isElse || c.memRead ? "\(Fmt.bytes(UInt64(max(0, c.mem)))) \u{00B7} \(Int((InstrumentsMapping.share(c.mem, of: tot.mem) * 100).rounded()))%" : notRead
            let net = tot.net > 0 && (c.isElse || c.netRead) ? "\(InstrumentsMapping.rate(c.net)) \u{00B7} \(Int((InstrumentsMapping.share(c.net, of: tot.net) * 100).rounded()))%" : notRead
            let gpuV = tot.gpu > 0 && (c.isElse || c.gpuRead) ? "\(GPUText.percent(c.gpu)) \u{00B7} \(Int((InstrumentsMapping.share(c.gpu, of: tot.gpu) * 100).rounded()))%" : (c.gpuRead || c.isElse ? "none" : notRead)
            let rows = [
                InstrumentsUIModel.Row(id: 0, color: Color(red: 0.43, green: 0.86, blue: 1), name: "CPU", value: cpu, frac: InstrumentsMapping.share(c.cpu, of: tot.cpu)),
                .init(id: 3, color: Color(red: 1, green: 0.42, blue: 0.74), name: "GPU", value: gpuV, frac: InstrumentsMapping.share(c.gpu, of: tot.gpu)),
                .init(id: 1, color: Color(red: 1, green: 0.63, blue: 0.24), name: "Memory", value: mem, frac: InstrumentsMapping.share(c.mem, of: tot.mem)),
                .init(id: 2, color: Color(red: 0.36, green: 1, blue: 0.63), name: "Network now", value: net, frac: InstrumentsMapping.share(c.net, of: tot.net)),
            ]
            ui.tip = .init(title: c.name, sub: "Share of each dial right now", rows: rows, foot: "Swap per app is not measured, so Swap has no fibre from apps.",
                           hint: c.isElse ? nil : "Click to select it in the inspector.", x: fr.midX, y: fr.minY - 8, below: false)
        } else if let d = hoveredDial {
            ui.tip = dialTip(d)
        } else if hoveredFan, let cool = input.cooling, cool.hasFans {
            let tip = InstrumentsMapping.fanTip(cool)
            let fa = scene.screen(InstrumentsMapping.fanCentre.x, InstrumentsMapping.fanCentre.y + InstrumentsMapping.fanHousing + 6)
            let blue = Color(red: 0.36, green: 0.80, blue: 1)
            ui.tip = .init(title: tip.title, sub: "Fans of this Mac, one rotor each", rows: tip.rows.enumerated().map { .init(id: $0.offset, color: blue, name: $0.element.name, value: $0.element.value, frac: nil) },
                           foot: tip.foot, hint: nil, x: fa.x, y: fa.y, below: true)
        } else if ui.tip != nil { ui.tip = nil }
    }

    /// What the pointer on a dial shows: who drives it. VoiceOver reads the same text (see `accessibilityChildren`).
    private func dialTip(_ d: DialKind) -> InstrumentsUIModel.Tip {
        let tot = scene.totals
        let dial = scene.dial(d)
        let anchor = scene.screen(dial.cx, dial.cy + dial.R + 22)
        let i = input
        let shown = scene.shownChips
        func top(_ v: (InstrumentsScene.Chip) -> Double, _ total: Double, _ text: (InstrumentsScene.Chip) -> String) -> [InstrumentsUIModel.Row] {
            shown.sorted { v($0) > v($1) }.prefix(5).enumerated().map { (n, c) in row(n, c, "\(text(c)) \u{00B7} \(Int((InstrumentsMapping.share(v(c), of: total) * 100).rounded()))%", InstrumentsMapping.share(v(c), of: total)) }
        }
        var t = InstrumentsUIModel.Tip(title: "", sub: "Who drives it", rows: [], foot: nil, hint: nil, x: anchor.x, y: anchor.y, below: true)
        switch d {
        case .cpu:
            t.title = i.coresUsed.map { String(format: "CPU \u{00B7} %.1f of %d cores busy", $0, i.coresTotal) } ?? "CPU \u{00B7} not readable"
            t.rows = top({ $0.cpu }, tot.cpu) { Fmt.cores($0.cpu) }
            let hot = i.coreLoads.max().map { "hottest core \(Int(($0 * 100).rounded()))%" } ?? "per-core load not read"
            let ticks = i.coreLoads.count > InstrumentsScene.ringTicks ? "the \(i.coreLoads.count) cores in \(InstrumentsScene.ringTicks) groups (each tick shows its busiest core)" : "the \(i.coreLoads.count > 0 ? "\(i.coreLoads.count)" : "logical") cores"
            t.foot = "Rim ticks are \(ticks), lit by load; \(hot). Sub-dial: hottest core."
        case .mem:
            t.title = i.memUsed.map { "Memory \u{00B7} \(Fmt.bytes($0)) of \(Fmt.bytes(i.memTotal)) used" } ?? "Memory \u{00B7} not readable"
            t.rows = top({ $0.mem }, tot.mem) { Fmt.bytes(UInt64(max(0, $0.mem))) }
            t.foot = "App sizes are memory footprints. Used = app \(Fmt.bytes(i.memApp)) + wired \(Fmt.bytes(i.memWired)) + compressed \(Fmt.bytes(i.memCompressed)); cached files (\(Fmt.bytes(i.memCached))) are not counted. Sub-dial: cached."
        case .net:
            t.title = i.netTotal.map { "Network \u{00B7} \(InstrumentsMapping.rate($0)) now" } ?? "Network \u{00B7} not readable"
            t.rows = top({ $0.net }, tot.net) { InstrumentsMapping.rate($0.net) }
            t.foot = "In \(InstrumentsMapping.rate(i.netIn ?? 0)), out \(InstrumentsMapping.rate(i.netOut ?? 0)), summed over the apps that report traffic. Sub-dial: upload."
        case .gpu:
            if let g = i.gpu, g.available {
                t.title = "GPU \u{00B7} \(g.busyText)" + (g.cores.map { " \u{00B7} \($0) cores" } ?? "")
                t.rows = top({ $0.gpu }, tot.gpu) { GPUText.percent($0.gpu) }
                var bits: [String] = []
                if let w = g.watts { bits.append(String(format: "%.1f W", w)) }
                if let f = g.freqMHz { bits.append(GPUText.mhz(f)) }
                if let m = g.memoryText { bits.append(m) }
                t.foot = (bits.isEmpty ? "" : bits.joined(separator: " \u{00B7} ") + ". ") + "App shares are their GPU time as a part of the whole GPU. Sub-dial: the clock as a share of its top speed."
            } else { t.title = "GPU \u{00B7} not readable" }
        case .swap:
            t.title = i.memRead ? "Swap \u{00B7} \(Fmt.mib(i.swapUsedMiB)) of \(Fmt.mib(i.swapTotalMiB)) used" : "Swap \u{00B7} not readable"
            t.sub = "Memory pushed out to disk"
            let green = Color(red: 0.27, green: 0.88, blue: 0.63)
            t.rows = [.init(id: 0, color: Color(red: 1, green: 0.63, blue: 0.24), name: "Memory pressure", value: CosmosMapping.pressureName(i.pressureLevel), frac: nil),
                      .init(id: 1, color: green, name: "Compressed in RAM", value: Fmt.bytes(i.memCompressed), frac: nil)]
            t.foot = "Swap per app and the page-out rate are not measured. The violet bridge from Memory is thicker the fuller swap is. Sub-dial: compressed memory."
        }
        return t
    }

    /// Keyboard and VoiceOver access to the detail that otherwise shows only when the pointer rests on a dial.
    public override func accessibilityChildren() -> [Any]? {
        return zip(scene.dials.map(\.kind), ui.frames).compactMap { kind, f -> NSAccessibilityElement? in
            let tip = dialTip(kind)
            let e = NSAccessibilityElement()
            e.setAccessibilityRole(.staticText)
            e.setAccessibilityParent(self)
            e.setAccessibilityLabel(tip.title)
            let rows = tip.rows.map { "\($0.name) \($0.value)" }.joined(separator: ", ")
            e.setAccessibilityHelp([tip.sub, rows, tip.foot].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ". "))
            let rect = NSRect(x: f.x - f.r, y: f.y - f.r, width: f.r * 2, height: f.r * 2)
            e.setAccessibilityFrameInParentSpace(rect)
            return e
        }
    }

    // MARK: pointer

    private func isHot(_ p: NSPoint) -> Bool { ui.hot.values.contains { $0.contains(p) } }

    private func chipAt(_ p: NSPoint) -> InstrumentsScene.Chip? {
        for c in scene.shownChips.reversed() where c.alpha.x > 0.4 { if chipFrame(c).insetBy(dx: -4, dy: -4).contains(p) { return c } }
        return nil
    }

    private func updateHover(_ p: NSPoint?) {
        var d: DialKind?, c: InstrumentsScene.Chip?, fan = false
        if let p, !isHot(p) {
            c = chipAt(p)
            if c == nil { d = scene.hitDial(scene.world(p)) }
            if c == nil && d == nil { fan = scene.hitFan(scene.world(p)) }
        }
        if d != hoveredDial || c !== hoveredChip || fan != hoveredFan {
            hoveredDial = d; hoveredChip = c; hoveredFan = fan
            scene.setHover(dial: d, chip: c)
            if c != nil && c?.isElse == false { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
            wake(0.9)
        }
        refreshTip()
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard let sv = superview else { return super.hitTest(point) }
        let p = convert(point, from: sv)
        guard bounds.contains(p) else { return nil }
        if isHot(p), let v = hosting.hitTest(p) { return v }
        return self
    }

    public override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if isHot(p) { updateHover(nil); scene.setPointer(nil); return }
        ptr = p; lastPointerMove = clock(); boostUntil = lastPointerMove + 1.0
        if motion != .still { scene.setPointer(p) }
        updateHover(p)
        wake(motion == .full ? 0.5 : 1.0)
    }
    public override func mouseExited(with e: NSEvent) { scene.setPointer(nil); updateHover(nil); wake(1.2) }
    public override func mouseDown(with e: NSEvent) { window?.makeFirstResponder(self); down = convert(e.locationInWindow, from: nil) }
    public override func mouseUp(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard let d = down else { return }
        down = nil
        if hypot(p.x - d.x, p.y - d.y) > 6 { return }
        if let c = chipAt(p), !c.isElse { onSelectApp?(c.id) }
    }

    public override func keyDown(with e: NSEvent) {
        if e.keyCode == 53, ui.legendOn { ui.setLegend(false) } else { super.keyDown(with: e) }
    }
    public override func cancelOperation(_ sender: Any?) { if ui.legendOn { ui.setLegend(false) } }

    // MARK: offscreen (tests, shots, bench): never needs a window on screen

    /// Renders the current state to an image (Metal frame, chips and the glass overlay), all offscreen.
    /// The view must sit in a window that is never ordered front.
    public func offscreenImage(pixelsWide: Int, pixelsHigh: Int, grain: Float = 0.5) -> CGImage? {
        acquireGPU(); guard let renderer else { return nil }
        scene.setViewport(width: Double(bounds.width), height: Double(bounds.height))
        scene.pixelScale = Double(pixelsWide) / Double(max(bounds.width, 1))
        guard let img = renderer.renderImage(scene, width: pixelsWide, height: pixelsHigh, grain: grain) else { return nil }
        showStill(img)
        updateFrames(); layoutChips(rehome: true)
        layoutSubtreeIfNeeded()
        return img
    }

    // MARK: hooks for tests, shots and the bench (nothing here is used by the app)

    public func debugHover(dial: DialKind?) { hoveredDial = dial; hoveredChip = nil; scene.setHover(dial: dial, chip: nil); refreshTip() }
    public func debugHover(chipID: String?) {
        hoveredDial = nil; hoveredChip = chipID.flatMap { id in scene.allChips.first { $0.id == id } }
        scene.setHover(dial: nil, chip: hoveredChip); refreshTip()
    }
    /// Click on a point (view coordinates) as the mouse would: selects an app chip.
    public func debugClick(at p: CGPoint) { if let c = chipAt(p), !c.isElse { onSelectApp?(c.id) } }
    public func debugChipFrame(id: String) -> CGRect? { scene.allChips.first { $0.id == id }.map { chipFrame($0) } }
    public func debugFrame(grain: Float = 0.5) { drawFrame(animating: false, phase: grain) }
}
