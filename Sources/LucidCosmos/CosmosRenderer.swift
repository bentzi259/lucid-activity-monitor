import LucidShared
import AppKit
import Metal
import CoreGraphics
import LucidDesign

/// The Metal side: pipelines compiled from source at run time, HDR scene target, bloom pyramid, composite.
/// Draws one frame of a `CosmosScene` into any BGRA8 texture (a CAMetalLayer drawable or an offscreen texture).
@MainActor
public final class CosmosRenderer {
    public let device: MTLDevice
    lazy var frameBuffers = FrameBuffers(device: device)
    /// Share of the fabric and dust geometry drawn (see `GPUDetail`).
    lazy var detail = GPUDetail.scale(for: device)
    let queue: MTLCommandQueue
    let library: MTLLibrary
    let libraryKey: String
    enum Blend: Int { case none, add, premul }
    enum DepthMode { case none, read, write }

    var pipes: [GPUContext.PipelineKey: MTLRenderPipelineState] = [:]
    let depthStates: [DepthMode: MTLDepthStencilState]
    var scene: MTLTexture?, depth: MTLTexture?, half: MTLTexture?
    var levels: [MTLTexture] = []
    var targetSize = (w: 0, h: 0)
    var nebula: MTLTexture?
    public private(set) var lastGPUms = 0.0
    /// Drawables presented and the GPU time of the finished frames (for the cost bench).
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

    public init?() {
        guard let g = GPUContext.shared else { return nil }
        let d = g.device
        device = d; queue = g.queue
        do { (library, libraryKey) = try g.library(source: CosmosShaders.source) } catch { LucidLog.error(.shaderCompileFailed, in: .cosmos, "\(error)"); return nil }
        func ds(_ c: MTLCompareFunction, _ w: Bool) -> MTLDepthStencilState {
            let x = MTLDepthStencilDescriptor(); x.depthCompareFunction = c; x.isDepthWriteEnabled = w
            return d.makeDepthStencilState(descriptor: x)!
        }
        depthStates = [.none: ds(.always, false), .read: ds(.lessEqual, false), .write: ds(.lessEqual, true)]
        bakeNebula()
    }

    // MARK: pipelines and targets

    func pipe(_ vs: String, _ fs: String, format: MTLPixelFormat = .rgba16Float, blend: Blend, depth: Bool) -> MTLRenderPipelineState {
        let key = GPUContext.PipelineKey(library: libraryKey, vertex: vs, fragment: fs, colorFormat: format, depthFormat: depth ? .depth32Float : .invalid, blend: blend.rawValue)
        if let p = pipes[key] { return p }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: vs); d.fragmentFunction = library.makeFunction(name: fs)
        let c = d.colorAttachments[0]!
        c.pixelFormat = format
        if blend != .none {
            c.isBlendingEnabled = true
            c.sourceRGBBlendFactor = .one; c.sourceAlphaBlendFactor = .one
            c.destinationRGBBlendFactor = blend == .add ? .one : .oneMinusSourceAlpha
            c.destinationAlphaBlendFactor = blend == .add ? .one : .oneMinusSourceAlpha
        }
        if depth { d.depthAttachmentPixelFormat = .depth32Float }
        do { let p = try GPUContext.shared!.pipeline(key) { try device.makeRenderPipelineState(descriptor: d) }; pipes[key] = p; return p }
        catch { fatalError("cosmos pipeline \(vs)/\(fs): \(error)") }
    }

    // Rendering the scene at 0.6 scale was tried and rejected: 1 px lines get relatively thicker and the picture washes out (mean abs diff 0.07).
    /// Bloom pyramid format: no alpha is needed, and 32 bits a pixel instead of 64.
    static let bloomFormat: MTLPixelFormat = .rg11b10Float

    func tex(_ w: Int, _ h: Int, mips: Bool = false, format: MTLPixelFormat = .rgba16Float) -> MTLTexture {
        let lv = mips ? Int(floor(log2(Double(max(w, h))))) + 1 : 1
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
        d.mipmapLevelCount = lv; d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
        return device.makeTexture(descriptor: d)!
    }

    func ensureTargets(_ w: Int, _ h: Int) {
        guard targetSize.w != w || targetSize.h != h else { return }
        targetSize = (w, h)
        scene = tex(w, h)
        let dd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: w, height: h, mipmapped: false)
        dd.usage = .renderTarget; dd.storageMode = device.supportsFamily(.apple1) ? .memoryless : .private   // depth is never stored: tile memory only
        depth = device.makeTexture(descriptor: dd)
        half = tex(max(2, w >> 1), max(2, h >> 1), mips: true, format: Self.bloomFormat)
        levels = (0..<5).map { tex(max(2, w >> ($0 + 2)), max(2, h >> ($0 + 2)), format: Self.bloomFormat) }
    }

    func bakeNebula() {
        let t = tex(1024, 512)
        nebula = t
        guard let cb = queue.makeCommandBuffer() else { return }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = t; rp.colorAttachments[0].loadAction = .dontCare; rp.colorAttachments[0].storeAction = .store
        let e = cb.makeRenderCommandEncoder(descriptor: rp)!
        e.setRenderPipelineState(pipe("fsq_vs", "bake_fs", blend: .none, depth: false))
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.endEncoding(); cb.commit(); cb.waitUntilCompleted()
    }

    // MARK: frame

    static func pass(_ color: MTLTexture, clear: Bool, depth: MTLTexture? = nil, load: MTLLoadAction? = nil) -> MTLRenderPassDescriptor {
        let rp = MTLRenderPassDescriptor()
        let c = rp.colorAttachments[0]!
        c.texture = color; c.storeAction = .store
        c.loadAction = load ?? (clear ? .clear : .dontCare); c.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        if let depth {
            rp.depthAttachment.texture = depth; rp.depthAttachment.loadAction = .clear; rp.depthAttachment.clearDepth = 1; rp.depthAttachment.storeAction = .dontCare
        }
        return rp
    }

    func k(_ e: MTLRenderCommandEncoder, _ a: Float, _ b: Float, _ c: Float, _ d: Float) {
        var v = SIMD4<Float>(a, b, c, d)
        e.setVertexBytes(&v, length: 16, index: 1); e.setFragmentBytes(&v, length: 16, index: 1)
    }

    /// Encodes one frame into `target` (BGRA8); the target's pixel size is the render size.
    public func encode(_ sc: CosmosScene, into target: MTLTexture, commandBuffer cb: MTLCommandBuffer, seed: Float) {
        frameBuffers.beginFrame()
        let W = target.width, H = target.height
        ensureTargets(W, H)
        guard let scene, let depth, let half, let nebula else { return }
        var comp = sc.composite
        comp.seed = seed
        let u = sc.uniforms

        // ---- scene (HDR)
        let e = cb.makeRenderCommandEncoder(descriptor: Self.pass(scene, clear: true, depth: depth))!
        e.label = "cosmos scene"
        u.withUnsafeBytes { p in
            e.setVertexBytes(p.baseAddress!, length: p.count, index: 0)
            e.setFragmentBytes(p.baseAddress!, length: p.count, index: 0)
        }
        e.setDepthStencilState(depthStates[.none])
        e.setRenderPipelineState(pipe("fsq_vs", "bg_fs", blend: .none, depth: true))
        e.setFragmentTexture(nebula, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        e.setDepthStencilState(depthStates[.read])
        e.setRenderPipelineState(pipe("stars_vs", "stars_fs", blend: .add, depth: true))
        e.drawPrimitives(type: .point, vertexStart: 0, vertexCount: 3600)

        // event horizon: a black occluder writes depth, then the glowing ring; then the lensing arc
        e.setDepthStencilState(depthStates[.write])
        e.setRenderPipelineState(pipe("disc_vs", "disc_fs", blend: .premul, depth: true))
        k(e, 0, 0, 0, 0); e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        e.setDepthStencilState(depthStates[.read])
        k(e, 1, 0, 0, 0); e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        e.setDepthStencilState(depthStates[.none])
        e.setRenderPipelineState(pipe("lens_vs", "lens_fs", blend: .add, depth: true))
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

        e.setDepthStencilState(depthStates[.read])
        // neural lattice beneath the fabric
        let LNX: Float = 46, LNZ: Float = 31
        e.setRenderPipelineState(pipe("lat_vs", "line_fs", blend: .add, depth: true))
        k(e, 8.2, 5.6, LNX, LNZ)
        e.drawPrimitives(type: .line, vertexStart: 0, vertexCount: Int(LNX * LNZ) * 3 * 14 * 2)
        e.setRenderPipelineState(pipe("node_vs", "node_fs", blend: .add, depth: true))
        k(e, 8.2, 5.6, LNX, LNZ)
        e.drawPrimitives(type: .point, vertexStart: 0, vertexCount: Int(LNX * LNZ))
        // spacetime fabric: fine mesh near the well, coarse across the field; dust
        e.setRenderPipelineState(pipe("fabric_vs", "line_fs", blend: .add, depth: true))
        let segsA = Int(600 * detail), segsB = Int(340 * detail)
        k(e, 9.0, 91, Float(segsA), 0.6 * sc.fabricGain); e.drawPrimitives(type: .line, vertexStart: 0, vertexCount: 91 * 2 * segsA * 2)
        k(e, 4.8, 135, Float(segsB), 0.17 * sc.fabricGain); e.drawPrimitives(type: .line, vertexStart: 0, vertexCount: 135 * 2 * segsB * 2)
        e.setRenderPipelineState(pipe("dust_vs", "dust_fs", blend: .add, depth: true))
        e.drawPrimitives(type: .point, vertexStart: 0, vertexCount: Int(36000 * detail))
        // orbits and light trails
        e.setRenderPipelineState(pipe("ring_vs", "line_fs", blend: .add, depth: true))
        k(e, 1, 0, 0, 0); e.drawPrimitives(type: .line, vertexStart: 0, vertexCount: CosmosScene.slots * 200 * 2)
        e.setRenderPipelineState(pipe("trail_vs", "trail_fs", blend: .add, depth: true))
        e.drawPrimitives(type: .point, vertexStart: 0, vertexCount: CosmosScene.slots * 170)
        // moon orbits (cool white) and the arcs of light pulses (warm white)
        for (stream, (verts, n, col)) in [(sc.lines, sc.lineCount, SIMD3<Float>(0.7, 0.78, 1.0)), (sc.pulseLines, sc.pulseLineCount, SIMD3<Float>(1.0, 0.82, 0.55))].enumerated() where n > 0 {
            verts.withUnsafeBytes { p in
                if let b = frameBuffers.buffer(stream: stream, bytes: p.baseAddress!, length: n * 16) {
                    e.setRenderPipelineState(pipe("mline_vs", "line_fs", blend: .add, depth: true))
                    k(e, col.x, col.y, col.z, 0)
                    e.setVertexBuffer(b, offset: 0, index: 2)
                    e.drawPrimitives(type: .line, vertexStart: 0, vertexCount: n)
                }
            }
        }
        // bodies, moons and pulse packets: glow, then lit spheres
        if sc.instanceCount > 0 {
            e.setRenderPipelineState(pipe("inst_vs", "inst_fs", blend: .add, depth: true))
            sc.instances.withUnsafeBytes { p in e.setVertexBytes(p.baseAddress!, length: sc.instanceCount * CosmosScene.instStride * 4, index: 2) }
            for g: Float in [6, 2.6, 0] { k(e, g, 0, 0, 0); e.drawPrimitives(type: .point, vertexStart: 0, vertexCount: sc.instanceCount) }
        }
        e.endEncoding()

        // ---- post: half-res copy with mips, bloom pyramid
        var e2 = cb.makeRenderCommandEncoder(descriptor: Self.pass(half, clear: false))!
        e2.setRenderPipelineState(pipe("post_vs", "copy_fs", format: Self.bloomFormat, blend: .none, depth: false))
        e2.setFragmentTexture(scene, index: 0); k(e2, 1 / Float(W), 1 / Float(H), 0, 0)
        e2.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); e2.endEncoding()
        if let b = cb.makeBlitCommandEncoder() { b.generateMipmaps(for: half); b.endEncoding() }
        var src: MTLTexture = half
        var first: Float = 1
        for lv in levels {
            e2 = cb.makeRenderCommandEncoder(descriptor: Self.pass(lv, clear: false))!
            e2.setRenderPipelineState(pipe("post_vs", "down_fs", format: Self.bloomFormat, blend: .none, depth: false))
            e2.setFragmentTexture(src, index: 0); k(e2, 1 / Float(src.width), 1 / Float(src.height), first, 0)
            e2.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); e2.endEncoding()
            src = lv; first = 0
        }
        for i in stride(from: levels.count - 1, to: 0, by: -1) {
            let s = levels[i], d = levels[i - 1]
            e2 = cb.makeRenderCommandEncoder(descriptor: Self.pass(d, clear: false, load: .load))!
            e2.setRenderPipelineState(pipe("post_vs", "up_fs", format: Self.bloomFormat, blend: .add, depth: false))
            e2.setFragmentTexture(s, index: 0); k(e2, 1 / Float(s.width), 1 / Float(s.height), 1.0, 0.62)
            e2.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); e2.endEncoding()
        }
        // ---- composite: depth of field, bloom, tone map, vignette, grain
        e2 = cb.makeRenderCommandEncoder(descriptor: Self.pass(target, clear: false))!
        e2.setRenderPipelineState(pipe("post_vs", "comp_fs", format: target.pixelFormat, blend: .none, depth: false))
        e2.setFragmentTexture(scene, index: 0); e2.setFragmentTexture(half, index: 1); e2.setFragmentTexture(levels[0], index: 2)
        var cp: [Float] = [comp.aspect, comp.time, comp.bloom, comp.grain, comp.seed, comp.focusAmt, comp.focusX, comp.focusY,
                           comp.pressure, comp.chroma, comp.exposure, 0,
                           comp.storageUsed, comp.storageAlpha, 0.52, comp.storageBusy]
        cp.withUnsafeMutableBytes { e2.setFragmentBytes($0.baseAddress!, length: 64, index: 1) }
        e2.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); e2.endEncoding()
    }

    /// Draws into a CAMetalLayer drawable and presents it.
    /// False when the layer gave no drawable (the picture stays blank until a later frame succeeds).
    @discardableResult
    public func draw(_ sc: CosmosScene, layer: CAMetalLayer, seed: Float) -> Bool {
        guard let drawable = layer.nextDrawable(), let cb = queue.makeCommandBuffer() else { drawablesMissed += 1; return false }
        drawablesGot += 1
        encode(sc, into: drawable.texture, commandBuffer: cb, seed: seed)
        HeroWatchdog.present(drawable, layer: layer); cb.present(drawable)
        presented += 1
        if collectGPUStats { let stats = gpuStats; cb.addCompletedHandler { b in stats.add((b.gpuEndTime - b.gpuStartTime) * 1000) } }
        cb.commit()
        return true
    }

    /// Same work as `draw` but into a plain texture (nothing presented): the cost bench, where no window may exist on screen.
    public func drawOffscreen(_ sc: CosmosScene, target: MTLTexture, seed: Float) {
        guard let cb = queue.makeCommandBuffer() else { return }
        encode(sc, into: target, commandBuffer: cb, seed: seed)
        presented += 1
        if collectGPUStats { let stats = gpuStats; cb.addCompletedHandler { b in stats.add((b.gpuEndTime - b.gpuStartTime) * 1000) } }
        cb.commit()
    }

    /// Offscreen: one frame to a texture, read back as an image. Nothing is shown on screen.
    public func renderImage(_ sc: CosmosScene, width: Int, height: Int, seed: Float = 0) -> CGImage? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d), let cb = queue.makeCommandBuffer() else { return nil }
        encode(sc, into: t, commandBuffer: cb, seed: seed)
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

    /// Submits one frame into `target`; returns the command buffer's GPU time in ms when `wait` is true.
    @discardableResult
    public func renderDiscard(_ sc: CosmosScene, target: MTLTexture, seed: Float = 0, wait: Bool = false) -> Double {
        guard let cb = queue.makeCommandBuffer() else { return 0 }
        encode(sc, into: target, commandBuffer: cb, seed: seed)
        cb.commit()
        if wait { cb.waitUntilCompleted(); lastGPUms = (cb.gpuEndTime - cb.gpuStartTime) * 1000 }
        return lastGPUms
    }
}

public extension CGImage {
    func cosmosPNG(to path: String) {
        guard let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, self, nil); CGImageDestinationFinalize(dest)
    }
}
