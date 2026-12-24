import LucidShared
import AppKit
import Metal
import QuartzCore
import LucidDesign

/// The Metal side of the Apps and Processes heroes (same craft as the Storage disc): one analytic full-screen pass for the
/// scene, one instanced point pass for the light that travels. Only a uniform array is written per frame; no textures.
@MainActor
final class APRenderer {
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let scene: MTLRenderPipelineState
    private let dots: MTLRenderPipelineState
    private let lines: MTLRenderPipelineState
    /// Three buffers in turn: the GPU may still read the last frame's records while the next ones are written.
    private var extras: [MTLBuffer?] = [nil, nil, nil]
    private var extraAt = 0
    private var extra: MTLBuffer? { extras[extraAt] }
    var records = 0
    let particleVertices: Int

    init?(source: String, particleVertices: Int) {
        guard let g = GPUContext.shared else { return nil }
        let d = g.device; let q = g.queue
        device = d; queue = q; self.particleVertices = particleVertices
        do {
            let src = source
            func pipe(_ vs: String, _ fs: String) throws -> MTLRenderPipelineState { try g.overPipeline(source: src, vertex: vs, fragment: fs) }
            scene = try pipe("d_vs", "d_fs"); dots = try pipe("p_vs", "p_fs"); lines = try pipe("l_vs", "l_fs")
        } catch { print("hero shaders:", error); LucidLog.error(.shaderCompileFailed, in: .app, "\(error)"); return nil }
    }

    /// Per-record data for the instanced passes (12 floats each). Rewritten only when `data` is given.
    func setRecords(_ data: [Float]?, count: Int) {
        records = count
        guard let data, !data.isEmpty else { return }
        let n = data.count * 4
        extraAt = (extraAt + 1) % extras.count
        if extras[extraAt] == nil || extras[extraAt]!.length < n { extras[extraAt] = device.makeBuffer(length: max(n, 4096), options: .storageModeShared) }
        data.withUnsafeBytes { extras[extraAt]!.contents().copyMemory(from: $0.baseAddress!, byteCount: n) }
    }

    private func encode(_ u: [Float], particles: Bool, into target: MTLTexture, cb: MTLCommandBuffer) {
        let rp = MTLRenderPassDescriptor()
        let c = rp.colorAttachments[0]!
        c.texture = target; c.loadAction = .clear; c.storeAction = .store; c.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let e = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        u.withUnsafeBytes { b in
            e.setVertexBytes(b.baseAddress!, length: b.count, index: 0); e.setFragmentBytes(b.baseAddress!, length: b.count, index: 0)
        }
        e.setRenderPipelineState(scene)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        if records > 0, let extra {
            e.setVertexBuffer(extra, offset: 0, index: 1)
            e.setRenderPipelineState(lines)
            e.drawPrimitives(type: .line, vertexStart: 0, vertexCount: records * 2)
            e.setRenderPipelineState(dots)
            e.drawPrimitives(type: .point, vertexStart: 0, vertexCount: records * 2)
        }
        if particles {
            e.setRenderPipelineState(dots)
            e.drawPrimitives(type: .point, vertexStart: 0, vertexCount: particleVertices)
        }
        e.endEncoding()
    }

    func draw(_ u: [Float], particles: Bool, layer: CAMetalLayer) {
        guard let drawable = layer.nextDrawable(), let cb = queue.makeCommandBuffer() else { return }
        encode(u, particles: particles, into: drawable.texture, cb: cb)
        HeroWatchdog.present(drawable, layer: layer); cb.present(drawable); cb.commit()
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

/// Shared behaviour of the page heroes built on one analytic scene: the scene supplies its shader, uniforms, one simulation step and what
/// is moving; the Metal host, pacing, Reduce Motion and giving the GPU back are in `MetalHostView`.
@MainActor
class APHeroMetalView: MetalHostView {
    var renderer: APRenderer?
    private var buf: [Float] = []

    // subclass hooks
    var shaderSource: String { "" }
    var particleVertices: Int { 0 }
    var uniformCount: Int { 0 }
    func fillUniforms(_ u: inout [Float], width: Int, height: Int, scale s: Float) {}
    func stepScene(dt: Double, ambient: Double) {}
    var sceneAnimating: Bool { false }
    var sceneFlow: Bool { false }
    var sceneParticles: Bool { false }
    func settleScene() {}
    func refreshTheme() {}
    override func pointerMoved(_ p: NSPoint?) {}
    func pointerClicked(_ p: NSPoint) {}
    /// Instanced records (12 floats each: a.xyz b.xyz rgb alpha pulse tip pad): a subclass fills these and sets `recordsDirty`.
    var recordData: [Float] = []
    var recordCount = 0
    var recordsDirty = true

    init() { super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }

    /// Called by the subclass at the end of its init (the shader source is a subclass property).
    func startGPU() {
        if !Self.shotMode { acquire() }
        dark = Palette.isDark(effectiveAppearance); refreshTheme()
    }
    /// A new sample arrived: Calm moves for about 1.5 s after it.
    func sampled(flow: Bool) { sampleAt = CACurrentMediaTime(); if flow { wake(1.8) } else { requestFrame() } }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); dark = Palette.isDark(effectiveAppearance); refreshTheme(); requestFrame() }

    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(convert(point, from: superview)) ? self : nil }
    override func mouseDown(with e: NSEvent) { pointerClicked(convert(e.locationInWindow, from: nil)) }

    // MARK: the host's hooks
    override var hasRenderer: Bool { renderer != nil }
    override func buildRenderer() {
        renderer = APRenderer(source: shaderSource, particleVertices: particleVertices); metal.metalLayer.device = renderer?.device; recordsDirty = true
    }
    override func dropRenderer() { renderer = nil }
    override func stepHost(dt: Double, ambient: Double) { advance(dt: dt, ambient: ambient) }
    override var paceActivity: HeroPacing.Activity { (sceneAnimating || wow.cam.moving) ? .easing : .ambient }
    override var calmMayRest: Bool { !sceneAnimating }
    override func settleNow() { settleScene() }
    override func drawScene(pixels px: CGSize) {
        guard let renderer else { return }
        renderer.setRecords(recordsDirty ? recordData : nil, count: recordCount); recordsDirty = false
        renderer.draw(uniforms(width: Int(px.width), height: Int(px.height)), particles: sceneParticles, layer: metal.metalLayer)
    }

    func advance(dt: Double, ambient: Double) { wow.cam.step(dt: dt); t += dt * ambient; stepScene(dt: dt, ambient: ambient) }

    // MARK: drawing

    private func uniforms(width: Int, height: Int) -> [Float] {
        if buf.count != uniformCount { buf = [Float](repeating: 0, count: uniformCount) }
        fillUniforms(&buf, width: width, height: height, scale: Float(width) / Float(max(1, bounds.width)))
        return buf
    }
    /// Offscreen render of the current state (shots and tests; nothing is shown).
    @discardableResult func shot(scale s: Int = 2) -> CGImage? {
        if renderer == nil { renderer = APRenderer(source: shaderSource, particleVertices: particleVertices); recordsDirty = true }
        renderer?.setRecords(recordsDirty ? recordData : nil, count: recordCount); recordsDirty = false
        let w = Int(bounds.width) * s, h = Int(bounds.height) * s
        guard w > 8, h > 8, let img = renderer?.image(uniforms(width: w, height: h), particles: sceneParticles, width: w, height: h) else { return nil }
        showStill(img)
        return img
    }
    var labelViews: [NSTextField] { [] }
    /// The GPU picture with the AppKit labels drawn over it (what the user sees), for shots.
    func shotWithLabels(scale s: Int = 2) -> CGImage? {
        guard let img = shot(scale: s) else { return nil }
        layout()
        let w = img.width, h = img.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return img }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let g = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = g
        ctx.scaleBy(x: CGFloat(s), y: CGFloat(s))
        for l in labelViews where !l.stringValue.isEmpty && !l.isHidden { l.attributedStringValue.draw(at: NSPoint(x: l.frame.minX, y: bounds.height - l.frame.maxY)) }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }
    func shotAdvance(seconds: Double, ambient: Double = 1) { for _ in 0..<max(1, Int(seconds * 30)) { advance(dt: 1.0 / 30, ambient: ambient) } }
}
