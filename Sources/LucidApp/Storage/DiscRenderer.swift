import LucidShared
import AppKit
import Metal
import LucidDesign
import QuartzCore

/// The Metal side of the Storage disc: two pipelines, one render pass, one uniform array per frame. No textures, no bloom pyramid.
@MainActor
final class StorageDiscRenderer {
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let disc: MTLRenderPipelineState
    private let dots: MTLRenderPipelineState
    private(set) var presented = 0

    init?() {
        guard let g = GPUContext.shared else { return nil }
        let d = g.device; let q = g.queue
        device = d; queue = q
        do {
            let src = StorageDiscShaders.source
            func pipe(_ vs: String, _ fs: String) throws -> MTLRenderPipelineState { try g.overPipeline(source: src, vertex: vs, fragment: fs) }
            disc = try pipe("d_vs", "d_fs"); dots = try pipe("p_vs", "p_fs")
        } catch { print("storage disc shaders:", error); LucidLog.error(.shaderCompileFailed, in: .app, "\(error)"); return nil }
    }

    private func encode(_ u: [Float], particles: Bool, into target: MTLTexture, cb: MTLCommandBuffer) {
        let rp = MTLRenderPassDescriptor()
        let c = rp.colorAttachments[0]!
        c.texture = target; c.loadAction = .clear; c.storeAction = .store; c.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let e = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        u.withUnsafeBytes { b in
            e.setVertexBytes(b.baseAddress!, length: b.count, index: 0); e.setFragmentBytes(b.baseAddress!, length: b.count, index: 0)
        }
        e.setRenderPipelineState(disc)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        if particles {
            e.setRenderPipelineState(dots)
            e.drawPrimitives(type: .point, vertexStart: 0, vertexCount: StorageDiscMap.particles * 3 * 2)
        }
        e.endEncoding()
    }

    func draw(_ u: [Float], particles: Bool, layer: CAMetalLayer) {
        guard let drawable = layer.nextDrawable(), let cb = queue.makeCommandBuffer() else { return }
        encode(u, particles: particles, into: drawable.texture, cb: cb)
        HeroWatchdog.present(drawable, layer: layer); cb.present(drawable); presented += 1
        cb.commit()
    }

    /// Offscreen: one frame as an image with premultiplied alpha (shots and tests; nothing is shown).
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
