import AppKit
import SwiftUI
import QuartzCore
import LucidDesign
import LucidInsight

/// The Storage hero as a living glass disc. Every motion is a real number: the sectors are the disk's categories, particles leave the
/// disc for reads and flow in for writes (density and speed from the live MB/s), a sweep runs while the folders are measured.
/// Per frame only a uniform array is written; the CPU never touches a pixel. Full / Calm / Still as in the Overview pictures:
/// Full keeps a slow ambient (15 fps), Calm moves for about 1.5 s after each sample then stops, Still draws on change only.
@MainActor
final class StorageDiscView: MetalHostView {
    @MainActor static weak var last: StorageDiscView?

    var onHover: ((SegmentKind?) -> Void)?
    private(set) var hovered: SegmentKind?
    private(set) var sectors: [StorageDiscMap.Sector] = StorageDiscMap.sectors([])
    private(set) var measuring = false

    private(set) var renderer: StorageDiscRenderer?

    // animated state (all of it ends up in the uniform array)
    private var spin = 0.0, phR = 0.0, phW = 0.0, scan = 0.0
    private var tgtR = 0.0, tgtW = 0.0, curR = 0.0, curW = 0.0
    private var lift = [Double](repeating: 0, count: 8), hovS = 0.0
    private var colors = [SIMD3<Float>](repeating: .zero, count: 8)
    private var readRGB = SIMD3<Float>.zero, writeRGB = SIMD3<Float>.zero

    init(model: StorageModel?) {
        super.init(frame: .zero)
        if !Self.shotMode { acquire() }
        if let model {
            model.live.rate.subscribe(self) { v, r in v.setRate(r) }
            setRate(model.live.rate.value, animated: false)
        }
        Self.last = self
        refreshColors()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: data in

    func setSegments(_ segs: [StorageSegment]) {
        let s = StorageDiscMap.sectors(segs)
        let txt = Dictionary(segs.filter { $0.bytes > 0 && $0.kind != .free }.map { ($0.kind, "\($0.kind.shortTitle) \(StorageText.size($0.bytes))") }, uniquingKeysWith: { a, _ in a })
        if txt != calloutText { calloutText = txt; calloutsDirty = true }
        guard s != sectors else { if calloutsDirty { placeCallouts() }; return }
        sectors = s; calloutsDirty = true; requestFrame(); placeCallouts()
    }

    // MARK: 2D callouts on the sectors (11.5 pt, placed with the disc's own camera; moved with the slow spin)
    private var calloutText: [SegmentKind: String] = [:]
    private var calloutsDirty = true
    private var calloutSpin = 0.0
    private static let calloutSpinStep = 0.003   // radians: about 1 pt of travel at the callout radius of a typical disc
    private var calloutViews: [SegmentKind: NSTextField] = [:]
    private func calloutView(_ k: SegmentKind) -> NSTextField {
        if let v = calloutViews[k] { return v }
        let v = NSTextField(labelWithString: "")
        v.font = .systemFont(ofSize: 11.5, weight: .semibold); v.isBezeled = false; v.drawsBackground = false; v.lineBreakMode = .byClipping
        addSubview(v); calloutViews[k] = v
        return v
    }
    /// Screen offset (points from the platter centre, y down) of the platter-plane point (x, z) in radii, at height y: the inverse of `unproject`.
    static func project(x: Double, z: Double, R: Double, y: Double = StorageDiscMap.slabH) -> CGPoint {
        let se = sin(StorageDiscMap.elev), ce = cos(StorageDiscMap.elev), f = R * StorageDiscMap.camD
        let cy = StorageDiscMap.camD * se, cz = StorageDiscMap.camD * ce
        let k = y - cy, zc = z - cz
        let dy = f * (zc * se - k * ce) / (-zc * ce - k * se)
        let ry = -se * f - ce * dy
        let t = k / ry
        return CGPoint(x: x / t, y: dy)
    }
    private func placeCallouts() {
        calloutsDirty = false; calloutSpin = spin
        let R = Double(discRadius), c = discCentre
        let light = !dark
        for sc in sectors {
            let v = calloutView(sc.kind)
            guard let txt = calloutText[sc.kind], sc.end - sc.start > 0.12, bounds.width > 520 else { v.isHidden = true; continue }
            let mid = (sc.start + sc.end) / 2 + spin
            let r = StorageDiscMap.bandOut + 0.17   // clear of the rim
            // On the near half the rim's side face hangs below the top surface: project at the slab's foot so the label sits outside it.
            let p = Self.project(x: sin(mid) * r, z: -cos(mid) * r, R: R, y: cos(mid) < 0 ? 0 : StorageDiscMap.slabH)
            let col = NSColor(srgbRed: CGFloat(colors[StorageDiscMap.kinds.firstIndex(of: sc.kind) ?? 0].x), green: CGFloat(colors[StorageDiscMap.kinds.firstIndex(of: sc.kind) ?? 0].y), blue: CGFloat(colors[StorageDiscMap.kinds.firstIndex(of: sc.kind) ?? 0].z), alpha: 1)
            let a = v.setColor(light ? col.blended(withFraction: 0.45, of: .black) ?? col : col.blended(withFraction: 0.25, of: .white) ?? col)
            v.fit(changed: v.setText(txt) || a)
            let right = sin(mid) >= 0
            var x = c.x + p.x + (right ? 4 : -4 - v.frame.width), y = c.y + p.y - v.frame.height / 2
            x = min(max(8, x), bounds.width - v.frame.width - 8); y = min(max(HeroMetrics.chromeTop + 4, y), bounds.height - HeroMetrics.chromeBottom - v.frame.height - 4)
            v.setFrameOrigin(NSPoint(x: x, y: y)); v.isHidden = false
        }
    }
    func setMeasuring(_ on: Bool) {
        guard on != measuring else { return }
        measuring = on; if !on { scan = 0 }
        requestFrame()
    }
    /// Measurement hook: LUCID_DISC_FAKE=<read MB/s>,<write MB/s> replaces the live rates (CPU cost with heavy traffic).
    private static let fake: DiskRate? = ProcessInfo.processInfo.environment["LUCID_DISC_FAKE"].flatMap { v in
        let p = v.split(separator: ",").compactMap { Double($0) }; return p.count == 2 ? DiskRate(read: p[0] * 1e6, write: p[1] * 1e6) : nil }
    func setRate(_ rate: DiskRate?, animated: Bool = true) {
        let r = Self.fake ?? rate
        tgtR = StorageDiscMap.density(r?.read ?? 0); tgtW = StorageDiscMap.density(r?.write ?? 0)
        if !animated { curR = tgtR; curW = tgtW }
        sampleAt = CACurrentMediaTime()
        if tgtR > 0 || tgtW > 0 { wake(1.8) } else { requestFrame() }   // no traffic: Calm draws only the settle to rest
    }
    /// The legend asks for a kind to be lifted (and the disc reports its own hover through `onHover`).
    func setHovered(_ k: SegmentKind?) {
        guard k != hovered else { return }
        hovered = k; wake(0.6)
    }

    private func refreshColors() {
        func rgb(_ c: NSColor) -> SIMD3<Float> {
            var o = SIMD3<Float>.zero
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let s = c.usingColorSpace(.sRGB) ?? c
                o = SIMD3(Float(s.redComponent), Float(s.greenComponent), Float(s.blueComponent))
            }
            return o
        }
        dark = Palette.isDark(effectiveAppearance)
        for (i, k) in StorageDiscMap.kinds.enumerated() { colors[i] = rgb(StorageTone.color(k)) }
        readRGB = rgb(StorageTone.read); writeRGB = rgb(StorageTone.write)
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refreshColors(); requestFrame() }

    // MARK: layout and hit test

    /// The platter: radius (points) and the screen point of its centre. Full width card: it sits mid-card; narrow: it fills the width.
    private var discRadius: CGFloat { wow.cam.radius(max(40, min(bounds.width * 0.49, bounds.height * (bounds.width < bounds.height * 1.8 ? 0.60 : 0.52)))) }
    private var discCentre: CGPoint { wow.cam.centre(CGPoint(x: bounds.midX, y: bounds.height * 0.50), in: bounds.size) }

    override func hostDidLayout() { placeCallouts() }
    func kind(at p: NSPoint) -> SegmentKind? {
        let R = Double(discRadius), c = discCentre
        guard let q = StorageDiscMap.unproject(dx: Double(p.x - c.x), dy: Double(p.y - c.y), R: R) else { return nil }
        return StorageDiscMap.hit(sectors, dx: q.x, dy: q.z, spin: spin)
    }
    override func pointerMoved(_ p: NSPoint?) { pointer(p.flatMap { kind(at: $0) }) }
    private func pointer(_ k: SegmentKind?) {
        let k = k ?? wow.pinned.flatMap { $0 < StorageDiscMap.kinds.count ? StorageDiscMap.kinds[$0] : nil }
        guard k != hovered else { return }
        hovered = k; wake(0.6); onHover?(k)
    }

    // MARK: pacing

    // MARK: the host's hooks
    override var hasRenderer: Bool { renderer != nil }
    override func buildRenderer() { renderer = StorageDiscRenderer(); metal.metalLayer.device = renderer?.device }
    override func dropRenderer() { renderer = nil }
    override func stepHost(dt: Double, ambient: Double) { step(dt: dt, ambient: ambient) }
    // 60 while the pointer works the disc, 30 while traffic flows or folders are measured, 15 for the quiet ambient
    override var paceActivity: HeroPacing.Activity { hovered != nil ? .interacting : ((animating || wow.cam.moving) ? .easing : .ambient) }
    override func calmDrive(now: Double) -> Double { measuring ? 1.0 : super.calmDrive(now: now) }
    override var calmMayRest: Bool { !measuring && !animating }
    override func drawScene(pixels px: CGSize) {
        renderer?.draw(uniforms(width: Int(px.width), height: Int(px.height)), particles: curR > 0.003 || curW > 0.003, layer: metal.metalLayer)
    }

    private var traffic: Bool { curR > 0.001 || curW > 0.001 || tgtR > 0 || tgtW > 0 }
    private var animating: Bool {
        let tg = hovered.flatMap { StorageDiscMap.kinds.firstIndex(of: $0) }
        for i in lift.indices where abs(lift[i] - (i == tg ? 1 : 0)) > 0.004 { return true }
        return abs(hovS - (hovered == nil ? 0 : 1)) > 0.004 || abs(curR - tgtR) > 0.004 || abs(curW - tgtW) > 0.004
    }

    override func settleNow() {
        curR = tgtR; curW = tgtW; hovS = hovered == nil ? 0 : 1
        let tg = hovered.flatMap { StorageDiscMap.kinds.firstIndex(of: $0) }
        for i in lift.indices { lift[i] = i == tg ? 1 : 0 }
    }

    /// Advances the picture by `dt`; `ambient` (0...1) scales the motions that are only decoration or flow (Calm lets it fall to 0).
    func step(dt: Double, ambient: Double) {
        wow.cam.step(dt: dt)
        t += dt * ambient; spin += dt * 0.05 * ambient
        // The callouts follow the slow spin; moving them for less than a point of travel is not visible.
        if !calloutText.isEmpty, abs(spin - calloutSpin) > Self.calloutSpinStep || wow.cam.moving { placeCallouts() }
        let ease = min(1, dt * 3)
        curR += (tgtR - curR) * ease; curW += (tgtW - curW) * ease
        if abs(curR - tgtR) < 0.002 { curR = tgtR }; if abs(curW - tgtW) < 0.002 { curW = tgtW }
        phR += dt * StorageDiscMap.speed(curR) * ambient; phW += dt * StorageDiscMap.speed(curW) * ambient
        let tg = hovered.flatMap { StorageDiscMap.kinds.firstIndex(of: $0) }
        let e2 = min(1, dt * 11)
        for i in lift.indices { lift[i] += ((i == tg ? 1 : 0) - lift[i]) * e2; if abs(lift[i] - (i == tg ? 1 : 0)) < 0.002 { lift[i] = i == tg ? 1 : 0 } }
        hovS += ((hovered == nil ? 0 : 1) - hovS) * e2
        if measuring { scan = (scan + dt * 1.6).truncatingRemainder(dividingBy: 2 * Double.pi); t += dt * (1 - ambient) }
    }

    // MARK: drawing

    private var ubuf: [Float] = []
    func uniforms(width: Int, height: Int) -> [Float] {
        let s = Float(width) / Float(max(1, bounds.width))
        var u = takeUniforms(&ubuf, count: StorageDiscShaders.uniformCount)
        u[0] = Float(width); u[1] = Float(height); u[2] = Float(discCentre.x) * s; u[3] = Float(discCentre.y) * s; u[4] = Float(discRadius) * s
        u[5] = Float(t); u[6] = Float(spin); u[7] = dark ? 1 : 0
        u[8] = Float(phR.truncatingRemainder(dividingBy: 1000)); u[9] = Float(phW.truncatingRemainder(dividingBy: 1000)); u[10] = Float(curR); u[11] = Float(curW)
        u[12] = measuring ? Float(scan) : -1
        u[13] = Float(hovered.flatMap { StorageDiscMap.kinds.firstIndex(of: $0) } ?? -1)
        u[14] = s; u[15] = Float(hovS)
        for i in 0..<8 {
            let sc = sectors[i]
            u[16 + 4 * i] = Float(sc.start); u[17 + 4 * i] = Float(sc.end); u[18 + 4 * i] = Float(lift[i])
            u[48 + 4 * i] = colors[i].x; u[49 + 4 * i] = colors[i].y; u[50 + 4 * i] = colors[i].z
        }
        u[112] = readRGB.x; u[113] = readRGB.y; u[114] = readRGB.z; u[116] = writeRGB.x; u[117] = writeRGB.y; u[118] = writeRGB.z
        ubuf = u
        return u
    }
    // MARK: shots and tests (never opens a window)

    /// Renders the current state offscreen into the still image and returns it.
    @discardableResult func shot(scale s: Int = 2) -> CGImage? {
        if renderer == nil { renderer = StorageDiscRenderer() }
        let w = Int(bounds.width) * s, h = Int(bounds.height) * s
        guard w > 8, h > 8, let img = renderer?.image(uniforms(width: w, height: h), particles: curR > 0.003 || curW > 0.003, width: w, height: h) else { return nil }
        showStill(img)
        return img
    }
    /// Steps the simulation as the live view would (30 steps a second).
    func shotAdvance(seconds: Double, ambient: Double = 1) { for _ in 0..<max(1, Int(seconds * 30)) { step(dt: 1.0 / 30, ambient: ambient) } }
    func shotSettle() { settleNow() }
    func shotSetRates(read: Double, write: Double) { tgtR = StorageDiscMap.density(read); tgtW = StorageDiscMap.density(write); curR = tgtR; curW = tgtW }
}

/// SwiftUI wrapper: structure goes in through `update`, the live rates reach the view through the model's `Live` values.
struct StorageDiscRepresentable: NSViewRepresentable {
    let model: StorageModel?
    let segments: [StorageSegment]
    let measuring: Bool
    let hover: StorageHover
    let hovered: SegmentKind?
    func makeNSView(context: Context) -> StorageDiscView {
        let v = StorageDiscView(model: model)
        v.onHover = { [hover] k in hover.kind = k }
        WowCenter.shared.attach(v, hero: .storage)
        return v
    }
    func updateNSView(_ v: StorageDiscView, context: Context) {
        v.setSegments(segments); v.setMeasuring(measuring); v.setHovered(hovered)
    }
}

/// The disc as the page places it. Shots only: `shotProvider` swaps the live Metal view for a rendered picture (SwiftUI's ImageRenderer cannot host an NSView).
struct StorageDiscScene: View {
    @MainActor static var shotProvider: (@MainActor (CGSize) -> CGImage?)?
    let model: StorageModel?
    let segments: [StorageSegment]
    let measuring: Bool
    let hover: StorageHover
    let hovered: SegmentKind?
    var body: some View {
        if let p = Self.shotProvider {
            GeometryReader { g in
                if let img = p(g.size) { Image(decorative: img, scale: 2).resizable() }
            }
        } else {
            StorageDiscRepresentable(model: model, segments: segments, measuring: measuring, hover: hover, hovered: hovered)
        }
    }
}

/// Which category is lit: set by the legend and by the disc, read by both and by the centre text.
@MainActor @Observable
final class StorageHover { var kind: SegmentKind? }
