import AppKit
import Metal
import os
import CoreGraphics
import LucidDesign

/// The Metal side of Holographic vitals: pipelines compiled from source at run time, HDR scene target, bloom pyramid, composite.
/// Draws one frame of a `VitalsScene` into any BGRA8 texture (a CAMetalLayer drawable or an offscreen texture).
@MainActor
public final class VitalsRenderer {
    public let device: MTLDevice
    lazy var frameBuffers = FrameBuffers(device: device)
    let queue: MTLCommandQueue
    let library: MTLLibrary
    let libraryKey: String
    var pipes: [GPUContext.PipelineKey: MTLRenderPipelineState] = [:]
    var scene: MTLTexture?
    var levels: [MTLTexture] = []
    var targetSize = (w: 0, h: 0)
    var nodeBuf: MTLBuffer?, edgeBuf: MTLBuffer?
    var tissueVersion = -1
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

    public init?() {
        guard let g = GPUContext.shared else { return nil }
        let d = g.device
        device = d; queue = g.queue
        do { (library, libraryKey) = try g.library(source: VitalsShaders.source) } catch { Logger(subsystem: "app.lucid", category: "vitals").error("shader compile failed: \(String(describing: error), privacy: .public)"); return nil }
    }

    func pipe(_ vs: String, _ fs: String, format: MTLPixelFormat = .rgba16Float, add: Bool) -> MTLRenderPipelineState {
        let key = GPUContext.PipelineKey(library: libraryKey, vertex: vs, fragment: fs, colorFormat: format, blend: add ? 1 : 0)
        if let p = pipes[key] { return p }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: vs); d.fragmentFunction = library.makeFunction(name: fs)
        let c = d.colorAttachments[0]!
        c.pixelFormat = format
        if add { c.isBlendingEnabled = true; c.sourceRGBBlendFactor = .one; c.sourceAlphaBlendFactor = .one; c.destinationRGBBlendFactor = .one; c.destinationAlphaBlendFactor = .one }
        do { let p = try GPUContext.shared!.pipeline(key) { try device.makeRenderPipelineState(descriptor: d) }; pipes[key] = p; return p }
        catch { fatalError("vitals pipeline \(vs)/\(fs): \(error)") }
    }

    /// Bloom pyramid format: no alpha is needed, and 32 bits a pixel instead of 64.
    static let bloomFormat: MTLPixelFormat = .rg11b10Float

    func tex(_ w: Int, _ h: Int, format: MTLPixelFormat = .rgba16Float) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
        return device.makeTexture(descriptor: d)!
    }

    func ensureTargets(_ w: Int, _ h: Int) {
        guard targetSize.w != w || targetSize.h != h else { return }
        targetSize = (w, h)
        scene = tex(w, h)
        levels = (0..<6).map { tex(max(2, w >> ($0 + 1)), max(2, h >> ($0 + 1)), format: Self.bloomFormat) }
    }

    func ensureTissue(_ sc: VitalsScene) {
        guard tissueVersion != sc.tissueVersion else { return }
        tissueVersion = sc.tissueVersion
        sc.nodeData.withUnsafeBytes { nodeBuf = device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        sc.edgeData.withUnsafeBytes { edgeBuf = device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
    }

    static func pass(_ color: MTLTexture, load: MTLLoadAction) -> MTLRenderPassDescriptor {
        let rp = MTLRenderPassDescriptor()
        let c = rp.colorAttachments[0]!
        c.texture = color; c.storeAction = .store; c.loadAction = load; c.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        return rp
    }
    func k(_ e: MTLRenderCommandEncoder, _ v: [Float]) {
        v.withUnsafeBytes { e.setVertexBytes($0.baseAddress!, length: $0.count, index: 1); e.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
    }
    func data(_ stream: Int, _ a: [Float], count: Int) -> MTLBuffer? { frameBuffers.buffer(stream: stream, floats: a, count: count) }

    /// Encodes one frame into `target` (BGRA8); the target's pixel size is the render size.
    public func encode(_ sc: VitalsScene, into target: MTLTexture, commandBuffer cb: MTLCommandBuffer, time: Double) {
        let W = target.width, H = target.height
        ensureTargets(W, H); ensureTissue(sc)
        frameBuffers.beginFrame()
        guard let scene, let nodeBuf, let edgeBuf else { return }
        sc.pixelScale = Double(W) / max(1, sc.layout.vw)
        sc.build(time: time)

        let e = cb.makeRenderCommandEncoder(descriptor: Self.pass(scene, load: .clear))!
        e.label = "vitals scene"
        sc.uniforms.withUnsafeBytes { e.setVertexBytes($0.baseAddress!, length: $0.count, index: 0); e.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
        e.setRenderPipelineState(pipe("fsq_vs", "bg_fs", add: false))
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        // tissue
        e.setRenderPipelineState(pipe("edge_vs", "edge_fs", add: true))
        k(e, [0.7, 0, 0, 0]); e.setVertexBuffer(edgeBuf, offset: 0, index: 2)
        e.drawPrimitives(type: .line, vertexStart: 0, vertexCount: sc.edgeVertexCount)
        e.setRenderPipelineState(pipe("node_vs", "node_fs", add: true))
        k(e, [0.8, sc.cameraFoc, 0, 0]); e.setVertexBuffer(nodeBuf, offset: 0, index: 2)
        e.drawPrimitives(type: .point, vertexStart: 0, vertexCount: sc.neuronCount)
        // monitor grid frame
        e.setRenderPipelineState(pipe("grid_vs", "grid_fs", add: true))
        k(e, sc.gridParams)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        // lane ribbons: a sheet, then the halo, glow and crisp trace layers
        if let rib = data(0, sc.ribbon, count: sc.ribbon.count) {
            e.setRenderPipelineState(pipe("rib_vs", "rib_fs", add: true))
            e.setVertexBuffer(rib, offset: 0, index: 2)
            let nc = Float(VitalsScene.nc), dpr = Float(sc.pixelScale)
            for d in sc.ribDraws {
                func R(mode: Float, zoff: Float, w: Float, gain: Float, hotk: Float) -> [Float] {
                    [d.org.x, d.org.y, d.org.z, Float(d.row), d.len, d.hs, d.head, nc, zoff, w, mode, gain, d.col.x, d.col.y, d.col.z, hotk]
                }
                k(e, R(mode: 1, zoff: 0, w: 0, gain: d.gain * 0.5, hotk: 0))
                e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: VitalsScene.nc * 2)
                for (zo, w, gn, hk) in [(Float(-0.34), Float(9), Float(0.015), Float(0)), (-0.17, 7, 0.04, 0), (0, 3.6, 0.85, 1.0)] {
                    k(e, R(mode: 0, zoff: zo, w: w * dpr, gain: d.gain * gn * 0.75, hotk: hk * d.dim))
                    e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: VitalsScene.nc * 2)
                }
            }
        }
        // polylines (head lines, cascades, sparklines)
        if sc.polyCount > 0, let pb = data(1, sc.poly, count: sc.polyCount * 16) {
            e.setRenderPipelineState(pipe("poly_vs", "poly_fs", add: true))
            e.setVertexBuffer(pb, offset: 0, index: 2)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: sc.polyCount)
        }
        // vital rings
        e.setRenderPipelineState(pipe("ring_vs", "ring_fs", add: true))
        for r in sc.ringDraws {
            k(e, [r.c.x, r.c.y, r.c.z, r.r, r.col.x, r.col.y, r.col.z, r.val, r.pulse, r.gain, r.spin, r.rotor])
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        // the Cooling card's twin-rotor gauge: one quad, uniforms only
        if let g = sc.fanGauge {
            e.setRenderPipelineState(pipe("fan_vs", "fan_fs", add: true))
            k(e, [g.c.x, g.c.y, g.c.z, g.unit, g.col.x, g.col.y, g.col.z, g.gain, Float(g.rotors), Float(VitalsLayout.fanRotorSep), Float(VitalsLayout.fanRotorR), 0] + g.rotor[0].array + g.rotor[1].array)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        // glow sprites
        if sc.spriteCount > 0, let sb = data(2, sc.sprites, count: sc.spriteCount * 9) {
            e.setRenderPipelineState(pipe("spr_vs", "spr_fs", add: true))
            e.setVertexBuffer(sb, offset: 0, index: 2)
            e.drawPrimitives(type: .point, vertexStart: 0, vertexCount: sc.spriteCount)
        }
        e.endEncoding()

        // bloom pyramid
        var src: MTLTexture = scene
        for (i, lv) in levels.enumerated() {
            let e2 = cb.makeRenderCommandEncoder(descriptor: Self.pass(lv, load: .dontCare))!
            e2.setRenderPipelineState(pipe("fsq_vs", "down_fs", format: Self.bloomFormat, add: false))
            e2.setFragmentTexture(src, index: 0); k(e2, [1 / Float(src.width), 1 / Float(src.height), i == 0 ? 1 : 0, 0.55])
            e2.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); e2.endEncoding()
            src = lv
        }
        let W8: [Float] = [1.0, 0.95, 0.85, 0.75, 0.6]
        for i in stride(from: levels.count - 2, through: 0, by: -1) {
            let s = levels[i + 1], d = levels[i]
            let e2 = cb.makeRenderCommandEncoder(descriptor: Self.pass(d, load: .load))!
            e2.setRenderPipelineState(pipe("fsq_vs", "up_fs", format: Self.bloomFormat, add: true))
            e2.setFragmentTexture(s, index: 0); k(e2, [1 / Float(s.width), 1 / Float(s.height), W8[min(i, 4)], 0])
            e2.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); e2.endEncoding()
        }
        // composite
        let e3 = cb.makeRenderCommandEncoder(descriptor: Self.pass(target, load: .dontCare))!
        e3.setRenderPipelineState(pipe("fsq_vs", "comp_fs", format: target.pixelFormat, add: false))
        e3.setFragmentTexture(scene, index: 0); e3.setFragmentTexture(levels[0], index: 1); e3.setFragmentTexture(levels[1], index: 2)
        k(e3, [VitalsScene.bloom, VitalsScene.exposure, VitalsScene.grain, VitalsScene.scan, Float(time.truncatingRemainder(dividingBy: 1000)), Float(sc.pixelScale), 1 / Float(levels[1].width), 1 / Float(levels[1].height)])
        e3.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); e3.endEncoding()
    }

    /// Draws into a CAMetalLayer drawable and presents it.
    /// False when the layer gave no drawable (the picture stays blank until a later frame succeeds).
    @discardableResult
    public func draw(_ sc: VitalsScene, layer: CAMetalLayer, time: Double) -> Bool {
        guard let drawable = layer.nextDrawable(), let cb = queue.makeCommandBuffer() else { drawablesMissed += 1; return false }
        drawablesGot += 1
        encode(sc, into: drawable.texture, commandBuffer: cb, time: time)
        HeroWatchdog.present(drawable, layer: layer); cb.present(drawable)
        presented += 1
        if collectGPUStats { let stats = gpuStats; cb.addCompletedHandler { b in stats.add((b.gpuEndTime - b.gpuStartTime) * 1000) } }
        cb.commit()
        return true
    }

    /// Same work as `draw` but into a plain texture (nothing presented): the cost bench, where no window may exist on screen.
    public func drawOffscreen(_ sc: VitalsScene, target: MTLTexture, time: Double) {
        guard let cb = queue.makeCommandBuffer() else { return }
        encode(sc, into: target, commandBuffer: cb, time: time)
        presented += 1
        if collectGPUStats { let stats = gpuStats; cb.addCompletedHandler { b in stats.add((b.gpuEndTime - b.gpuStartTime) * 1000) } }
        cb.commit()
    }

    /// Offscreen: one frame to a texture, read back as an image. Nothing is shown on screen.
    public func renderImage(_ sc: VitalsScene, width: Int, height: Int, time: Double = 0) -> CGImage? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d), let cb = queue.makeCommandBuffer() else { return nil }
        encode(sc, into: t, commandBuffer: cb, time: time)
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

    public func makeTarget(width: Int, height: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }
}

public extension CGImage {
    func vitalsPNG(to path: String) {
        guard let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, self, nil); CGImageDestinationFinalize(dest)
    }
}

private extension SIMD4 where Scalar == Float { var array: [Float] { [x, y, z, w] } }
