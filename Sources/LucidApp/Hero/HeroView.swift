import LucidShared
import AppKit
import SwiftUI
import Metal
import QuartzCore
import LucidDesign

/// Metal side of a page hero: two pipelines (analytic full-screen pass, point pass), one render pass, one uniform array per frame.
@MainActor
final class HeroRenderer {
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let scenePipe: MTLRenderPipelineState
    private let dots: MTLRenderPipelineState?
    private let particleVerts: Int
    private(set) var presented = 0

    init?(source: String, particleVerts: Int) {
        guard let g = GPUContext.shared else { return nil }
        let d = g.device; let q = g.queue
        device = d; queue = q; self.particleVerts = particleVerts
        do {
            let src = HeroShaderKit.assemble(scene: source)
            func pipe(_ vs: String, _ fs: String) throws -> MTLRenderPipelineState { try g.overPipeline(source: src, vertex: vs, fragment: fs) }
            scenePipe = try pipe("h_vs", "h_fs")
            dots = particleVerts > 0 ? try pipe("hp_vs", "hp_fs") : nil
        } catch { print("hero shaders:", error); LucidLog.error(.shaderCompileFailed, in: .app, "\(error)"); return nil }
    }

    private func encode(_ u: [Float], particles: Bool, into target: MTLTexture, cb: MTLCommandBuffer) {
        let rp = MTLRenderPassDescriptor()
        let c = rp.colorAttachments[0]!
        c.texture = target; c.loadAction = .clear; c.storeAction = .store; c.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let e = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        u.withUnsafeBytes { b in e.setVertexBytes(b.baseAddress!, length: b.count, index: 0); e.setFragmentBytes(b.baseAddress!, length: b.count, index: 0) }
        e.setRenderPipelineState(scenePipe)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        if particles, let dots { e.setRenderPipelineState(dots); e.drawPrimitives(type: .point, vertexStart: 0, vertexCount: particleVerts) }
        e.endEncoding()
    }
    func draw(_ u: [Float], particles: Bool, layer: CAMetalLayer) {
        guard let drawable = layer.nextDrawable(), let cb = queue.makeCommandBuffer() else { return }
        encode(u, particles: particles, into: drawable.texture, cb: cb)
        HeroWatchdog.present(drawable, layer: layer); cb.present(drawable); presented += 1; cb.commit()
    }
    func image(_ u: [Float], particles: Bool, width: Int, height: Int) -> CGImage? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d), let cb = queue.makeCommandBuffer() else { return nil }
        encode(u, particles: particles, into: t, cb: cb)
        cb.commit(); cb.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        t.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return bytes.withUnsafeMutableBytes { p in
            CGContext(data: p.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: cs, bitmapInfo: info.rawValue)?.makeImage()
        }
    }
}

/// Camera of the heroes (the same maths as the shader), for the pointer hit test and the tests.
enum HeroCamera {
    static let elev = HeroShaderKit.elev, camD = HeroShaderKit.camD
    static func project(_ p: SIMD3<Double>, centre: CGPoint, R: Double, elev e: Double = elev, camD cd: Double = camD) -> CGPoint {
        let se = sin(e), ce = cos(e)
        let v = SIMD3(p.x, p.y - cd * se, p.z - cd * ce)
        let dep = -se * v.y - ce * v.z
        let upv = ce * v.y - se * v.z
        let f = R * cd
        return CGPoint(x: centre.x + v.x * f / dep, y: centre.y - upv * f / dep)
    }
}

/// A 2D label on an encoding of the picture ("GPU 2.0 W" on a cube, the watts on a flow): real text, 11.5 pt, placed with `HeroCamera.project`.
struct HeroLabel: Equatable {
    enum Anchor { case centre, leading, trailing }
    var text: String
    var p: SIMD3<Double>
    var color: NSColor = .white
    var anchor: Anchor = .centre
}

/// What a hero draws. A subclass owns its animated numbers (they all end up in the uniform array) and its shader.
@MainActor
class HeroScene {
    var onChange: (() -> Void)?
    var source: String { "" }
    var particleVerts: Int { 0 }
    var hx: Double { 2.0 }
    var hz: Double { 1.15 }
    /// Pixels (points) per scene unit and the screen point of the plane origin.
    func geometry(size: CGSize) -> (R: Double, ctr: CGPoint) {
        let wide = size.width >= 800
        let R = min(Double(size.width) * (wide ? 0.55 : 0.80) / (2 * hx), Double(size.height) * 0.40)
        return (R, CGPoint(x: size.width * (wide ? 0.545 : 0.5), y: size.height * 0.64))
    }
    func step(dt: Double, ambient: Double) {}
    func fill(_ u: inout [Float]) {}
    var particlesOn: Bool { false }
    /// Something flows (30 fps in Full) / something is settling to a target (60 fps).
    var busy: Bool { false }
    var animating: Bool { false }
    func settle() {}
    /// Hoverable elements: slot, a point of the scene and a pick radius in points.
    func anchors() -> [(slot: Int, p: SIMD3<Double>, radius: Double)] { [] }
    func changed() { onChange?() }
    /// Text drawn over the picture, one entry per labelled encoding (updated with the samples, never per frame).
    var labels: [HeroLabel] { [] }
}

/// The Metal host view of a data-driven hero (Energy, Battery, Fans): the scene supplies geometry, uniforms and labels.
@MainActor
final class HeroMetalView: MetalHostView {
    let scene: HeroScene
    var onHover: ((Int?) -> Void)?
    private(set) var hovered: Int?
    private var renderer: HeroRenderer?
    private var hovS = 0.0

    init(scene: HeroScene) {
        self.scene = scene
        super.init(frame: .zero)
        if !Self.shotMode { acquire() }
        scene.onChange = { [weak self] in self?.dataChanged() }
        dark = Palette.isDark(effectiveAppearance)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: the host's hooks
    override var hasRenderer: Bool { renderer != nil }
    override func buildRenderer() {
        renderer = HeroRenderer(source: scene.source, particleVerts: scene.particleVerts); metal.metalLayer.device = renderer?.device
    }
    override func dropRenderer() { renderer = nil }
    override func stepHost(dt: Double, ambient: Double) { step(dt: dt, ambient: ambient) }
    override var paceActivity: HeroPacing.Activity { hovered != nil ? .interacting : ((animatingAll || wow.cam.moving) ? .easing : .ambient) }
    override var calmMayRest: Bool { !animatingAll }
    override func settleNow() { hovS = hovered == nil ? 0 : 1; scene.settle() }
    override func hostDidLayout() { syncLabels() }
    override func pointerMoved(_ p: NSPoint?) { pointer(p.flatMap { slot(at: $0) }) }
    override func drawScene(pixels px: CGSize) {
        renderer?.draw(uniforms(width: Int(px.width), height: Int(px.height)), particles: scene.particlesOn, layer: metal.metalLayer)
    }

    /// New numbers arrived: Calm moves for a moment, Still draws once.
    func dataChanged() {
        syncLabels()
        sampleAt = CACurrentMediaTime()
        if scene.busy { wake(1.8) } else { requestFrame() }
    }
    func setHovered(_ s: Int?) { guard s != hovered else { return }; hovered = s; wake(0.6) }

    // MARK: 2D labels on the encodings
    private var labelFields: [NSTextField] = []
    private func syncLabels() {
        let ls = bounds.width >= 520 ? scene.labels : []
        while labelFields.count < ls.count {
            let f = NSTextField(labelWithString: ""); f.font = .systemFont(ofSize: 11.5, weight: .semibold); f.isBezeled = false; f.drawsBackground = false
            f.lineBreakMode = .byClipping; addSubview(f); labelFields.append(f)
        }
        let g = geo()
        for (i, f) in labelFields.enumerated() {
            guard i < ls.count else { f.isHidden = true; continue }
            let l = ls[i]
            let a = f.setText(l.text)
            let b = f.setColor(dark ? l.color.blended(withFraction: 0.35, of: .white) ?? l.color : l.color.blended(withFraction: 0.45, of: .black) ?? l.color)
            f.fit(changed: a || b)
            let s = HeroCamera.project(l.p, centre: g.ctr, R: g.R)
            let x = l.anchor == .centre ? s.x - f.frame.width / 2 : (l.anchor == .leading ? s.x : s.x - f.frame.width)
            f.setFrameOrigin(NSPoint(x: min(max(8, x), max(8, bounds.width - f.frame.width - 8)), y: min(max(HeroMetrics.chromeTop + 2, s.y - f.frame.height / 2), bounds.height - f.frame.height - 6)))
            f.isHidden = false
        }
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); dark = Palette.isDark(effectiveAppearance); requestFrame() }
    /// The scene's geometry seen through the Wow camera (identity at zoom 1).
    private func geo() -> (R: Double, ctr: CGPoint) {
        var g = scene.geometry(size: bounds.size)
        g.ctr = wow.cam.centre(g.ctr, in: bounds.size); g.R = Double(wow.cam.radius(CGFloat(g.R)))
        return g
    }
    func slot(at p: NSPoint) -> Int? {
        let g = geo()
        var best: (Int, Double)?
        for a in scene.anchors() {
            let s = HeroCamera.project(a.p, centre: g.ctr, R: g.R)
            let d = hypot(Double(s.x - p.x), Double(s.y - p.y))
            if d <= a.radius, d < (best?.1 ?? 1e9) { best = (a.slot, d) }
        }
        return best?.0
    }
    private func pointer(_ s: Int?) { let s = s ?? wow.pinned; guard s != hovered else { return }; hovered = s; wake(0.6); onHover?(s) }

    private var animatingAll: Bool { scene.animating || abs(hovS - (hovered == nil ? 0 : 1)) > 0.004 }
    func step(dt: Double, ambient: Double) {
        wow.cam.step(dt: dt)
        t += dt * ambient
        let e2 = min(1, dt * 11)
        hovS += ((hovered == nil ? 0 : 1) - hovS) * e2
        scene.step(dt: dt, ambient: ambient)
    }

    // MARK: drawing
    func uniforms(width: Int, height: Int) -> [Float] {
        let s = Float(width) / Float(max(1, bounds.width))
        let g = geo()
        var u = [Float](repeating: 0, count: HeroShaderKit.uniformCount)
        u[0] = Float(width); u[1] = Float(height); u[2] = Float(g.ctr.x) * s; u[3] = Float(g.ctr.y) * s; u[4] = Float(g.R) * s
        u[5] = Float(t.truncatingRemainder(dividingBy: 10000)); u[6] = dark ? 1 : 0; u[7] = s
        u[8] = Float(hovered ?? -1); u[9] = Float(hovS); u[10] = Float(scene.hx); u[11] = Float(scene.hz)
        scene.fill(&u)
        return u
    }
    // MARK: shots and tests
    @discardableResult func shot(scale s: Int = 2) -> CGImage? {
        if renderer == nil { renderer = HeroRenderer(source: scene.source, particleVerts: scene.particleVerts) }
        let w = Int(bounds.width) * s, h = Int(bounds.height) * s
        guard w > 8, h > 8, let img = renderer?.image(uniforms(width: w, height: h), particles: scene.particlesOn, width: w, height: h) else { return nil }
        showStill(img)
        return img
    }
    func shotAdvance(seconds: Double) { for _ in 0..<max(1, Int(seconds * 30)) { step(dt: 1.0 / 30, ambient: 1) } }
    func shotHover(_ s: Int?) { hovered = s; hovS = s == nil ? 0 : 1 }
}

/// Hover shared by a hero's scene and its legend (slot of the lit element).
@MainActor @Observable
final class HeroHover { var slot: Int? }

/// SwiftUI wrapper. `shotProvider` (tests) swaps the live Metal view for a rendered picture (ImageRenderer cannot host an NSView).
struct HeroSceneView: View {
    @MainActor static var shotProvider: (@MainActor (CGSize) -> CGImage?)?
    let scene: HeroScene
    let hover: HeroHover
    var wowHero: WowHero? = nil
    var body: some View {
        if let p = Self.shotProvider {
            GeometryReader { g in if let img = p(g.size) { Image(decorative: img, scale: 2).resizable() } }
        } else {
            Rep(scene: scene, hover: hover, hovered: hover.slot, wowHero: wowHero)
        }
    }
    private struct Rep: NSViewRepresentable {
        let scene: HeroScene
        let hover: HeroHover
        let hovered: Int?
        let wowHero: WowHero?
        func makeNSView(context: Context) -> HeroMetalView {
            let v = HeroMetalView(scene: scene)
            v.onHover = { [hover] s in hover.slot = s }
            if let h = wowHero { WowCenter.shared.attach(v, hero: h) }
            return v
        }
        func updateNSView(_ v: HeroMetalView, context: Context) { v.setHovered(hovered) }
    }
}

// MARK: - the page card

struct HeroRow: Identifiable {
    let id: Int          // hover slot, or a negative number for a row that has no element in the picture
    let title: String
    let value: String
    let color: Color
    var slot: Int? { id >= 0 ? id : nil }
}

struct HeroVerdict { let title: String; let color: Color; let body: String }

/// The hero card: big number top-left, the picture full width behind, glass legend pills right, verdict under them.
struct PageHeroCard: View {
    let label: String
    var trailing: String? = nil
    let wide: Bool
    let big: String
    let unit: String
    let sub: String
    let hint: String
    let rows: [HeroRow]
    /// One mono line of extra numbers under the legend rows (e.g. battery health, cycles, temperature).
    var stats: String? = nil
    let verdict: HeroVerdict?
    let scene: HeroScene
    let hover: HeroHover
    var height: CGFloat? = nil
    var spark: HeroSparkSpec? = nil
    /// A small pill under the sub line ("needs helper" when the number cannot be read without the root helper).
    var chip: String? = nil
    private let hudFont = TypeScale.label
    /// Click-to-explain (Wow/): the hero this card is, and what a click on one of its objects says.
    var wowHero: WowHero? = nil
    var wowDescribe: ((WowHit) -> WowCard?)? = nil
    var body: some View {
        let h = height ?? HeroMetrics.sceneHeight(wide: wide, pageHeight: nil)
        let hk = hover.slot
        let centre = VStack(alignment: .leading, spacing: 0) {
            HeroBigLine {
                HeroNumber(text: big, size: 50)
                Text(unit).font(.system(size: 20, weight: .medium)).foregroundStyle(.ink(0.85)).lineLimit(1)
            }
            Text(sub).font(.system(size: 14)).foregroundStyle(.ink(0.75)).lineLimit(2).padding(.top, 2)
            if let chip {
                Text(chip).font(.system(size: 10.5, weight: .medium, design: .monospaced)).foregroundStyle(.ink(0.7))
                    .padding(.horizontal, 9).padding(.vertical, 3).background(Capsule().fill(Color.ink(0.08))).overlay(Capsule().strokeBorder(Color.ink(0.25), lineWidth: 0.75))
                    .padding(.top, 6)
            }
        }.allowsHitTesting(false)
        let legend = VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.prefix(5))) { r in
                let lit = hk != nil && hk == r.slot
                HStack(spacing: 8) {
                    Circle().fill(r.color).frame(width: lit ? 11 : 9, height: lit ? 11 : 9)
                    Text(r.title).font(.system(size: 12)).foregroundStyle(.ink(0.78)).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(r.value).font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(.ink(0.92)).lineLimit(1)
                }
                .padding(.vertical, 4).padding(.horizontal, 4)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.ink(lit ? 0.10 : 0)))
                .overlay(alignment: .bottom) { Rectangle().fill(Color.ink(0.07)).frame(height: 1) }
                .opacity(hk == nil || lit ? 1 : 0.62)
                .contentShape(Rectangle())
                .accessibilityElement(children: .combine)   // hover only: no button trait
                .onHover { on in if let s = r.slot { if on { hover.slot = s } else if hover.slot == s { hover.slot = nil } } }
            }
            if let st = stats { Text(st).font(.system(size: 11, design: .monospaced)).foregroundStyle(.ink(0.5)).lineLimit(2).padding(.top, 8) }
            if let v = verdict {
                Color.clear.frame(height: 8)
                HStack(spacing: 7) {
                    Circle().fill(v.color).frame(width: 8, height: 8)
                    Text(v.title).font(.system(size: TypeScale.calloutSize, weight: .medium)).foregroundStyle(.ink(0.92))
                    Spacer()
                }
                Text(v.body).font(TypeScale.callout).foregroundStyle(.ink(0.65)).fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
        let sceneView = HeroSceneView(scene: scene, hover: hover, wowHero: wowHero).frame(maxWidth: .infinity)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(label).font(hudFont).tracking(1.3).foregroundStyle(.ink(0.55)).lineLimit(1)
                if !hint.isEmpty { HeroKeyButton(text: hint) }
                Spacer(minLength: 6)
                if let t = trailing { Text(t).font(.system(size: TypeScale.labelSize, design: .monospaced)).foregroundStyle(.ink(0.55)).lineLimit(1) }
            }.zIndex(2)   // the label row is always above the scene that extends behind it
            HeroBody(wide: wide, sceneHeight: h, spark: spark, summary: ([label.replacingOccurrences(of: "\u{25C6} ", with: "").capitalized + ": \(big) \(unit). \(sub)"] + rows.map { "\($0.title) \($0.value)" }).joined(separator: ", ")) { centre } scene: { sceneView } legend: { legend }
        }
        .padding(.horizontal, 18).padding(.vertical, 15)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .lucidGlassCard(24, flat: OVDiag.flatShots)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label.replacingOccurrences(of: "\u{25C6} ", with: ""))
        .onAppear { if let h = wowHero, let d = wowDescribe { WowCenter.shared.bindings[h] = WowBinding(describe: d, hover: { [hover] in hover.slot = $0 }) } }
    }
}
