import AppKit
import Metal
import os
import CoreGraphics
import LucidDesign

/// The Metal side of "Glass instruments": pipelines compiled from source at run time, an HDR scene target, a blur for depth of
/// field, a bloom pyramid and the composite. Draws one frame of an `InstrumentsScene` into any BGRA8 texture
/// (a CAMetalLayer drawable or an offscreen texture).
@MainActor
public final class InstrumentsRenderer {
    public let device: MTLDevice
    let queue: MTLCommandQueue
    let library: MTLLibrary
    let libraryKey: String
    enum Blend: Int { case none, add, premul, cut }

    var pipes: [GPUContext.PipelineKey: MTLRenderPipelineState] = [:]
    var texA: MTLTexture?, texS: MTLTexture?, texB1: MTLTexture?, texB2: MTLTexture?
    var levels: [MTLTexture] = []
    var targetSize = (w: 0, h: 0)
    public private(set) var lastGPUms = 0.0
    public private(set) var presented = 0
    /// Frames that really got a drawable from the layer / frames that got none (a blank picture).
    public private(set) var drawablesGot = 0, drawablesMissed = 0
    public final class GPUStats: @unchecked Sendable {
        private let lock = NSLock(); private var n = 0; private var total = 0.0, worst = 0.0
        func add(_ ms: Double) { lock.lock(); n += 1; total += ms; worst = max(worst, ms); lock.unlock() }
        public var snapshot: (n: Int, mean: Double, worst: Double) { lock.lock(); defer { lock.unlock() }; return (n, n > 0 ? total / Double(n) : 0, worst) }
    }
    public let gpuStats = GPUStats()
    /// Off in the app: a completion handler per frame costs a thread wake-up. The bench turns it on for its GPU pass only.
    public var collectGPUStats = false
    private let bokehBuffer: MTLBuffer
    lazy var frameBuffers = FrameBuffers(device: device)

    public init?() {
        guard let g = GPUContext.shared else { return nil }
        let d = g.device
        device = d; queue = g.queue
        do { (library, libraryKey) = try g.library(source: InstrumentsShaders.source + InstrumentsDiskShader.source) } catch { Logger(subsystem: "app.lucid", category: "instruments").error("shader compile failed: \(String(describing: error), privacy: .public)"); return nil }
        let bk = InstrumentsScene.bokeh
        guard let b = d.makeBuffer(bytes: bk, length: bk.count * 4, options: .storageModeShared) else { return nil }
        bokehBuffer = b
    }

    // MARK: pipelines and targets

    func pipe(_ vs: String, _ fs: String, format: MTLPixelFormat = .rgba16Float, blend: Blend) -> MTLRenderPipelineState {
        let key = GPUContext.PipelineKey(library: libraryKey, vertex: vs, fragment: fs, colorFormat: format, blend: blend.rawValue)
        if let p = pipes[key] { return p }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: vs); d.fragmentFunction = library.makeFunction(name: fs)
        let c = d.colorAttachments[0]!
        c.pixelFormat = format
        if blend != .none {
            c.isBlendingEnabled = true
            switch blend {
            case .cut:
                c.sourceRGBBlendFactor = .zero; c.sourceAlphaBlendFactor = .zero
                c.destinationRGBBlendFactor = .oneMinusSourceColor; c.destinationAlphaBlendFactor = .one
            case .add:
                c.sourceRGBBlendFactor = .one; c.sourceAlphaBlendFactor = .one; c.destinationRGBBlendFactor = .one; c.destinationAlphaBlendFactor = .one
            default:
                c.sourceRGBBlendFactor = .one; c.sourceAlphaBlendFactor = .one
                c.destinationRGBBlendFactor = .oneMinusSourceAlpha; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
        }
        do { let p = try GPUContext.shared!.pipeline(key) { try device.makeRenderPipelineState(descriptor: d) }; pipes[key] = p; return p }
        catch { fatalError("instruments pipeline \(vs)/\(fs): \(error)") }
    }

    /// Bloom pyramid format: no alpha is needed, and 32 bits a pixel instead of 64.
    static let bloomFormat: MTLPixelFormat = .rg11b10Float

    func tex(_ w: Int, _ h: Int, format: MTLPixelFormat = .rgba16Float) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(2, w), height: max(2, h), mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
        return device.makeTexture(descriptor: d)!
    }

    func ensureTargets(_ w: Int, _ h: Int) {
        guard targetSize.w != w || targetSize.h != h else { return }
        targetSize = (w, h)
        texA = tex(w, h); texS = tex(w, h)
        texB1 = tex(w >> 1, h >> 1); texB2 = tex(w >> 1, h >> 1)
        levels = (0..<6).map { tex(w >> ($0 + 1), h >> ($0 + 1), format: Self.bloomFormat) }
    }

    // MARK: frame

    static func pass(_ color: MTLTexture, clear: Bool, load: MTLLoadAction? = nil) -> MTLRenderPassDescriptor {
        let rp = MTLRenderPassDescriptor()
        let c = rp.colorAttachments[0]!
        c.texture = color; c.storeAction = .store
        c.loadAction = load ?? (clear ? .clear : .dontCare); c.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        return rp
    }
    func k(_ e: MTLRenderCommandEncoder, _ a: Float, _ b: Float = 0, _ c: Float = 0, _ d: Float = 0) {
        var v = SIMD4<Float>(a, b, c, d)
        e.setVertexBytes(&v, length: 16, index: 1); e.setFragmentBytes(&v, length: 16, index: 1)
    }
    func buf(_ stream: Int, _ a: [Float], count: Int) -> MTLBuffer? { frameBuffers.buffer(stream: stream, floats: a, count: count) }

    func fsq(_ cb: MTLCommandBuffer, _ dst: MTLTexture, _ fs: String, _ src: [MTLTexture], k kv: SIMD4<Float>, blend: Blend = .none, load: Bool = false, u: [Float]? = nil) {
        let e = cb.makeRenderCommandEncoder(descriptor: Self.pass(dst, clear: false, load: load ? .load : .dontCare))!
        e.setRenderPipelineState(pipe("fsq_vs", fs, format: dst.pixelFormat, blend: blend))
        for (i, t) in src.enumerated() { e.setFragmentTexture(t, index: i) }
        var v = kv; e.setFragmentBytes(&v, length: 16, index: 1)
        if let u { u.withUnsafeBytes { e.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) } }
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); e.endEncoding()
    }

    /// Encodes one frame into `target` (BGRA8); the target's pixel size is the render size.
    public func encode(_ sc: InstrumentsScene, into target: MTLTexture, commandBuffer cb: MTLCommandBuffer, grain: Float) {
        let W = target.width, H = target.height
        ensureTargets(W, H)
        guard let A = texA, let S = texS, let B1 = texB1, let B2 = texB2 else { return }
        sc.buildFibres(); sc.fillNet()
        let u = sc.uniforms(width: W, height: H, grain: grain)
        let nF = sc.fibreCount, nW = sc.woven
        frameBuffers.beginFrame()
        guard let fibBuf = buf(0, sc.fibres, count: max(1, nF) * 16), let nodeBuf = buf(1, sc.netNodes, count: sc.netNodes.count), let linkBuf = buf(2, sc.netLinks, count: sc.netLinks.count),
              let dialBuf = buf(3, sc.dialUniforms, count: sc.dialUniforms.count) else { return }
        let ub = { (e: MTLRenderCommandEncoder) in
            u.withUnsafeBytes { p in e.setVertexBytes(p.baseAddress!, length: p.count, index: 0); e.setFragmentBytes(p.baseAddress!, length: p.count, index: 0) }
        }

        // 1) fibres into A (additive; each woven fibre first cuts a soft dark gap into the ones below it)
        var e = cb.makeRenderCommandEncoder(descriptor: Self.pass(A, clear: true))!
        e.label = "instruments fibres"
        ub(e); e.setVertexBuffer(fibBuf, offset: 0, index: 2)
        e.setRenderPipelineState(pipe("rib_vs", "rib_fs", blend: .add))
        if nF > nW { for mode: Float in [0, 1] { k(e, mode, Float(nW)); e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 98, instanceCount: nF - nW) } }
        for i in sc.fibreOrder {
            e.setRenderPipelineState(pipe("rib_vs", "rib_fs", blend: .cut)); k(e, 2, Float(i)); e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 98, instanceCount: 1)
            e.setRenderPipelineState(pipe("rib_vs", "rib_fs", blend: .add))
            for mode: Float in [0, 1] { k(e, mode, Float(i)); e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 98, instanceCount: 1) }
            e.setRenderPipelineState(pipe("pho_vs", "pho_fs", blend: .add)); k(e, 0, Float(i)); e.drawPrimitives(type: .point, vertexStart: 0, vertexCount: 9)
        }
        e.endEncoding()

        // 2) blur A at half resolution (depth of field behind the dials)
        let hw = Float(B1.width), hh = Float(B1.height)
        fsq(cb, B1, "blur_fs", [A], k: [1.6 / hw, 0, 0, 0])
        fsq(cb, B2, "blur_fs", [B1], k: [0, 1.6 / hh, 0, 0])
        fsq(cb, B1, "blur_fs", [B2], k: [2.6 / hw, 0, 0, 0])
        fsq(cb, B2, "blur_fs", [B1], k: [0, 2.6 / hh, 0, 0])

        // 3) compose: background + depth of field, then the web, bokeh and the dials
        e = cb.makeRenderCommandEncoder(descriptor: Self.pass(S, clear: false))!
        e.label = "instruments scene"
        ub(e)
        e.setRenderPipelineState(pipe("fsq_vs", "comp_fs", blend: .none))
        e.setFragmentTexture(A, index: 0); e.setFragmentTexture(B2, index: 1)
        sc.dialUniforms.withUnsafeBytes { e.setFragmentBytes($0.baseAddress!, length: 64, index: 2) }
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.setRenderPipelineState(pipe("neul_vs", "neul_fs", blend: .add)); e.setVertexBuffer(linkBuf, offset: 0, index: 2)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: sc.linkCount)
        e.setRenderPipelineState(pipe("neun_vs", "neun_fs", blend: .add)); e.setVertexBuffer(nodeBuf, offset: 0, index: 2)
        e.drawPrimitives(type: .point, vertexStart: 0, vertexCount: sc.nodeCount)
        e.setRenderPipelineState(pipe("bok_vs", "bok_fs", blend: .add)); e.setVertexBuffer(bokehBuffer, offset: 0, index: 2)
        k(e, 0); e.drawPrimitives(type: .point, vertexStart: 0, vertexCount: 58)
        // the airflow streamlines leave the fan module and pass behind the dials: drawn before them
        let fanU = sc.fanUniforms()
        if let fu = fanU {
            e.setRenderPipelineState(pipe("air_vs", "air_fs", blend: .add))
            fu.withUnsafeBytes { e.setVertexBytes($0.baseAddress!, length: $0.count, index: 2); e.setFragmentBytes($0.baseAddress!, length: $0.count, index: 2) }
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        e.setRenderPipelineState(pipe("dial_vs", "dial_fs", blend: .premul))
        e.setVertexBuffer(dialBuf, offset: 0, index: 2); e.setFragmentBuffer(dialBuf, offset: 0, index: 2)
        for d in 0..<5 { k(e, Float(d)); e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4) }
        // the fan dial: one small quad, uniforms only (nothing is created per frame but a 48-byte constant)
        if let fu = fanU {
            e.setRenderPipelineState(pipe("fan_vs", "fan_fs", blend: .premul))
            fu.withUnsafeBytes { e.setVertexBytes($0.baseAddress!, length: $0.count, index: 2); e.setFragmentBytes($0.baseAddress!, length: $0.count, index: 2) }
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        // the disk: the Storage disc in miniature (one analytic quad, then the read / write particles); uniforms only
        if let du = sc.diskUniforms(width: W, height: H) {
            e.setRenderPipelineState(pipe("disk_vs", "disk_fs", blend: .premul))
            du.withUnsafeBytes { e.setVertexBytes($0.baseAddress!, length: $0.count, index: 2); e.setFragmentBytes($0.baseAddress!, length: $0.count, index: 2) }
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            e.setRenderPipelineState(pipe("dkp_vs", "dkp_fs", blend: .premul))
            du.withUnsafeBytes { e.setVertexBytes($0.baseAddress!, length: $0.count, index: 2); e.setFragmentBytes($0.baseAddress!, length: $0.count, index: 2) }
            e.drawPrimitives(type: .point, vertexStart: 0, vertexCount: 2 * 3 * 80)
        }
        e.setRenderPipelineState(pipe("bok_vs", "bok_fs", blend: .add)); e.setVertexBuffer(bokehBuffer, offset: 0, index: 2)
        k(e, 116); e.drawPrimitives(type: .point, vertexStart: 0, vertexCount: 6)
        e.endEncoding()

        // 4) bloom pyramid
        var src: MTLTexture = S
        for (i, lv) in levels.enumerated() {
            fsq(cb, lv, "down_fs", [src], k: [1 / Float(src.width), 1 / Float(src.height), i == 0 ? 1 : 0, 0]); src = lv
        }
        for i in stride(from: levels.count - 2, through: 0, by: -1) {
            let s2 = levels[i + 1]
            fsq(cb, levels[i], "up_fs", [s2], k: [1 / Float(s2.width), 1 / Float(s2.height), 0.62, 0], blend: .add, load: true)
        }
        // 5) final: chromatic fringe, bloom 0.13, tone map, vignette, grain
        let f = cb.makeRenderCommandEncoder(descriptor: Self.pass(target, clear: false))!
        f.setRenderPipelineState(pipe("fsq_vs", "final_fs", format: target.pixelFormat, blend: .none))
        u.withUnsafeBytes { f.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
        f.setFragmentTexture(S, index: 0); f.setFragmentTexture(levels[0], index: 1)
        f.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); f.endEncoding()
    }

    /// Draws into a CAMetalLayer drawable and presents it.
    /// False when the layer gave no drawable (the picture stays blank until a later frame succeeds).
    @discardableResult
    public func draw(_ sc: InstrumentsScene, layer: CAMetalLayer, grain: Float) -> Bool {
        guard let drawable = layer.nextDrawable(), let cb = queue.makeCommandBuffer() else { drawablesMissed += 1; return false }
        drawablesGot += 1
        encode(sc, into: drawable.texture, commandBuffer: cb, grain: grain)
        HeroWatchdog.present(drawable, layer: layer); cb.present(drawable)
        presented += 1
        if collectGPUStats { let stats = gpuStats; cb.addCompletedHandler { b in stats.add((b.gpuEndTime - b.gpuStartTime) * 1000) } }
        cb.commit()
        return true
    }

    /// Same work as `draw` but into a plain texture (nothing presented): the cost bench, where no window may exist on screen.
    public func drawOffscreen(_ sc: InstrumentsScene, target: MTLTexture, grain: Float) {
        guard let cb = queue.makeCommandBuffer() else { return }
        encode(sc, into: target, commandBuffer: cb, grain: grain)
        presented += 1
        if collectGPUStats { let stats = gpuStats; cb.addCompletedHandler { b in stats.add((b.gpuEndTime - b.gpuStartTime) * 1000) } }
        cb.commit()
    }

    /// Offscreen: one frame to a texture, read back as an image. Nothing is shown on screen.
    public func renderImage(_ sc: InstrumentsScene, width: Int, height: Int, grain: Float = 0.5) -> CGImage? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d), let cb = queue.makeCommandBuffer() else { return nil }
        encode(sc, into: t, commandBuffer: cb, grain: grain)
        cb.commit(); cb.waitUntilCompleted()
        lastGPUms = (cb.gpuEndTime - cb.gpuStartTime) * 1000
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        t.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return bytes.withUnsafeMutableBytes { p in
            CGContext(data: p.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: cs, bitmapInfo: info.rawValue)?.makeImage()
        }
    }

    /// A private BGRA texture to render into (cost measurements: nothing is read back or shown).
    public func makeTarget(width: Int, height: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }
}

public extension CGImage {
    func instrumentsPNG(to path: String) {
        guard let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, self, nil); CGImageDestinationFinalize(dest)
    }
}
