import LucidShared
import AppKit
import Metal
import QuartzCore
import CoreText
import LucidDesign

/// Shared machinery of the page heroes (CPU, GPU): a text atlas for engraved labels, the renderer (one analytic full-screen pass, one
/// uniform array per frame) and `ChipHeroView`, the scene and hover layer on top of the shared `MetalHostView`.

// MARK: - text atlas

/// One r8 texture holding the words engraved into the scene (chip name, window names, ...). Bands are fixed rectangles (pixels, y from the top).
struct HeroAtlas: Equatable {
    static let width = 1536, height = 512
    struct Item: Equatable {
        var band: SIMD4<Int>            // x, y, w, h in pixels
        var text: String
        var size: CGFloat
        var kern: CGFloat = 0
        var bold = false
        var mono = false
    }
    var items: [Item]
    func bytes() -> [UInt8] {
        var px = [UInt8](repeating: 0, count: Self.width * Self.height)
        px.withUnsafeMutableBytes { p in
            guard let ctx = CGContext(data: p.baseAddress, width: Self.width, height: Self.height, bitsPerComponent: 8, bytesPerRow: Self.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.setShouldAntialias(true); ctx.setAllowsFontSmoothing(false)
            for it in items where !it.text.isEmpty {
                var size = it.size
                func line(_ s: CGFloat) -> CTLine {
                    let f: NSFont = it.mono ? NSFont.monospacedSystemFont(ofSize: s, weight: it.bold ? .bold : .medium) : NSFont.systemFont(ofSize: s, weight: it.bold ? .heavy : .semibold)
                    let a: [NSAttributedString.Key: Any] = [.font: f, .kern: it.kern * s, .foregroundColor: NSColor.white]
                    return CTLineCreateWithAttributedString(NSAttributedString(string: it.text, attributes: a))
                }
                var l = line(size)
                var w = CTLineGetTypographicBounds(l, nil, nil, nil)
                let maxW = Double(it.band.z) * 0.96
                if w > maxW { size *= CGFloat(maxW / w); l = line(size); w = CTLineGetTypographicBounds(l, nil, nil, nil) }
                var asc: CGFloat = 0, desc: CGFloat = 0
                _ = CTLineGetTypographicBounds(l, &asc, &desc, nil)
                let x = CGFloat(it.band.x) + (CGFloat(it.band.z) - CGFloat(w)) / 2
                let cy = CGFloat(Self.height) - (CGFloat(it.band.y) + CGFloat(it.band.w) / 2)
                ctx.textPosition = CGPoint(x: x, y: cy - (asc - desc) / 2)
                CTLineDraw(l, ctx)
            }
        }
        return px
    }
}

// MARK: - renderer

@MainActor
final class ChipHeroRenderer {
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let pipe: MTLRenderPipelineState
    private let atlas: MTLTexture
    private let smp: MTLSamplerState
    private(set) var presented = 0
    private var atlasKey: HeroAtlas?

    init?(source: String, name: String) {
        guard let g = GPUContext.shared else { return nil }
        let d = g.device; let q = g.queue
        device = d; queue = q
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: HeroAtlas.width, height: HeroAtlas.height, mipmapped: true)
        td.usage = .shaderRead
        let sd = MTLSamplerDescriptor(); sd.minFilter = .linear; sd.magFilter = .linear; sd.mipFilter = .linear
        sd.sAddressMode = .clampToEdge; sd.tAddressMode = .clampToEdge; sd.maxAnisotropy = 4
        guard let t = d.makeTexture(descriptor: td), let s = d.makeSamplerState(descriptor: sd) else { return nil }
        atlas = t; smp = s
        do {
            pipe = try g.overPipeline(source: source, vertex: "h_vs", fragment: "h_fs")
        } catch { print("hero shaders (\(name)):", error); LucidLog.error(.shaderCompileFailed, in: .app, "\(error)"); return nil }
    }

    /// Uploads the labels (only when they changed) and builds the mip levels.
    func setAtlas(_ a: HeroAtlas) {
        guard a != atlasKey else { return }
        atlasKey = a
        let b = a.bytes()
        atlas.replace(region: MTLRegionMake2D(0, 0, HeroAtlas.width, HeroAtlas.height), mipmapLevel: 0, withBytes: b, bytesPerRow: HeroAtlas.width)
        if let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() { blit.generateMipmaps(for: atlas); blit.endEncoding(); cb.commit() }   // the queue runs it before any later frame: no need to block the main thread
    }

    private func encode(_ u: [Float], into target: MTLTexture, cb: MTLCommandBuffer) {
        let rp = MTLRenderPassDescriptor()
        let c = rp.colorAttachments[0]!
        c.texture = target; c.loadAction = .clear; c.storeAction = .store; c.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let e = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        u.withUnsafeBytes { b in
            e.setVertexBytes(b.baseAddress!, length: b.count, index: 0); e.setFragmentBytes(b.baseAddress!, length: b.count, index: 0)
        }
        e.setFragmentTexture(atlas, index: 0); e.setFragmentSamplerState(smp, index: 0)
        e.setRenderPipelineState(pipe)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.endEncoding()
    }
    func draw(_ u: [Float], layer: CAMetalLayer) {
        guard let drawable = layer.nextDrawable(), let cb = queue.makeCommandBuffer() else { return }
        encode(u, into: drawable.texture, cb: cb)
        HeroWatchdog.present(drawable, layer: layer); cb.present(drawable); presented += 1
        cb.commit()
    }
    /// Offscreen: one frame as an image with premultiplied alpha (shots and tests; nothing is shown).
    func image(_ u: [Float], width: Int, height: Int) -> CGImage? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d), let cb = queue.makeCommandBuffer() else { return nil }
        encode(u, into: t, cb: cb)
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

// MARK: - the view base

/// Hover, camera and uniforms for a hero. A subclass supplies the scene: shader source, labels, how it moves (`advance`), the uniforms,
/// and what the pointer is over. Per frame only a uniform array is written; the CPU never touches a pixel.
@MainActor
class ChipHeroView: MetalHostView {
    var onHover: ((Int?) -> Void)?
    private(set) var hovered: Int?
    private(set) var renderer: ChipHeroRenderer?
    var hovS = 0.0

    // MARK: subclass hooks
    func makeRenderer() -> ChipHeroRenderer? { nil }
    func atlas() -> HeroAtlas { HeroAtlas(items: []) }
    /// Advances the picture by `dt`; `ambient` (0...1) scales the motion that is only decoration or flow (Calm lets it fall to 0).
    func advance(dt: Double, ambient: Double) {}
    func uniforms(width: Int, height: Int) -> [Float] { [] }
    var easing: Bool { false }           // some value is still moving towards its target: draw at full rate
    var flowing: Bool { false }          // data is flowing: 30 fps
    func colorsChanged() {}
    func slot(at p: NSPoint) -> Int? { nil }
    var hasHover: Bool { true }

    /// Subclasses call this at the end of their init.
    func setup() {
        if !Self.shotMode { acquire() }
        dark = Palette.isDark(effectiveAppearance)
    }

    // MARK: the host's hooks
    override var hasRenderer: Bool { renderer != nil }
    override func buildRenderer() { renderer = makeRenderer(); metal.metalLayer.device = renderer?.device; renderer?.setAtlas(atlas()) }
    override func dropRenderer() { renderer = nil }
    override func stepHost(dt: Double, ambient: Double) { step(dt: dt, ambient: ambient) }
    // 60 while the pointer works the scene, 30 while data flows or values glide, 15 for the quiet ambient
    override var paceActivity: HeroPacing.Activity { (hovered != nil || hovS > 0.004) ? .interacting : ((easing || wow.cam.moving) ? .easing : .ambient) }
    override var calmMayRest: Bool { !easing && (hovS < 0.004 || hovered == nil) }
    override func pointerMoved(_ p: NSPoint?) { pointer(p.flatMap { slot(at: $0) }) }
    override func drawScene(pixels px: CGSize) { renderer?.draw(uniforms(width: Int(px.width), height: Int(px.height)), layer: metal.metalLayer) }

    func setHovered(_ k: Int?) {
        guard k != hovered else { return }
        hovered = k; wake(0.6)
    }
    func labelsChanged() { renderer?.setAtlas(atlas()); requestFrame() }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); dark = Palette.isDark(effectiveAppearance); colorsChanged(); requestFrame() }
    func resolve(_ c: NSColor) -> SIMD3<Float> {
        var o = SIMD3<Float>.zero
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let s = c.usingColorSpace(.sRGB) ?? c
            o = SIMD3(Float(s.redComponent), Float(s.greenComponent), Float(s.blueComponent))
        }
        return o
    }

    // MARK: layout and hit test

    /// The platter: radius (points) and the screen point of its centre. Full width card: it sits mid-card; narrow: it fills the width.
    /// Platter radius as a fraction of the scene width (the GPU scene is wider than the die and takes a little less).
    var radiusFactor: CGFloat { 0.56 }
    var centreFactor: CGFloat { 0.64 }
    /// Radius as a fraction of the scene height in the narrow (stacked) layout.
    var narrowHeightFactor: CGFloat { 0.72 }
    /// The same in the wide layout (scene wider than 1.8 x its height).
    var wideHeightFactor: CGFloat { 0.52 }
    var discRadius: CGFloat { wow.cam.radius(max(40, min(bounds.width * radiusFactor, bounds.height * (bounds.width < bounds.height * 1.8 ? narrowHeightFactor : wideHeightFactor)))) }
    var discCentre: CGPoint { wow.cam.centre(CGPoint(x: bounds.midX, y: bounds.height * centreFactor), in: bounds.size) }

    private func pointer(_ k: Int?) {
        let k = k ?? wow.pinned
        guard k != hovered else { return }
        hovered = k; wake(0.6); onHover?(k)
    }

    func step(dt: Double, ambient: Double) {
        wow.cam.step(dt: dt)
        t += dt * ambient
        hovS += ((hovered == nil ? 0 : 1) - hovS) * min(1, dt * 11)
        if abs(hovS - (hovered == nil ? 0 : 1)) < 0.002 { hovS = hovered == nil ? 0 : 1 }
        advance(dt: dt, ambient: ambient)
    }

    // MARK: shots and tests (never opens a window)

    @discardableResult func shot(scale s: Int = 2) -> CGImage? {
        if renderer == nil { renderer = makeRenderer() }
        renderer?.setAtlas(atlas())
        let w = Int(bounds.width) * s, h = Int(bounds.height) * s
        guard w > 8, h > 8, let img = renderer?.image(uniforms(width: w, height: h), width: w, height: h) else { return nil }
        showStill(img)
        return img
    }
    /// Steps the simulation as the live view would (30 steps a second).
    func shotAdvance(seconds: Double, ambient: Double = 1) { for _ in 0..<max(1, Int(seconds * 30)) { step(dt: 1.0 / 30, ambient: ambient) } }
    func shotSettle() { settleNow(); hovS = hovered == nil ? 0 : 1 }
}

/// Which slot of a hero is lit: set by the legend and by the scene, read by both.
@MainActor @Observable
final class ChipHeroHover { var slot: Int? }

/// The uniform array of a hero frame, reused from the last frame instead of allocated again (zeroed, as a new one would be).
@inline(__always) func takeUniforms(_ store: inout [Float], count: Int) -> [Float] {
    var u = store; store = []
    if u.count == count { for i in 0..<count { u[i] = 0 } } else { u = [Float](repeating: 0, count: count) }
    return u
}
