import AppKit
import QuartzCore
import Metal
import Testing
import LucidDesign
@testable import Lucid

/// release() throws the old CAMetalLayer away (its last drawable is an IOSurface that nothing else can drop) and acquire() draws into a fresh one.
@MainActor
struct MetalHostSwapTests {
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil)) func releaseSwapsTheLayerAndTheNewOneDrawsWithoutBlocking() throws {
        let v = StorageDiscView(model: nil)
        v.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
        v.layoutSubtreeIfNeeded()
        #expect(v.renderer != nil)
        let hostBefore = v.metal, layerBefore = hostBefore.metalLayer
        let z = v.subviews.firstIndex(of: hostBefore)
        // draw once so the old layer holds a drawable
        layerBefore.drawableSize = CGSize(width: 64, height: 64)
        #expect(layerBefore.nextDrawable() != nil)

        v.release()
        #expect(v.renderer == nil)
        #expect(v.metal !== hostBefore)
        #expect(v.metal.metalLayer !== layerBefore)
        #expect(hostBefore.superview == nil)
        #expect(v.subviews.firstIndex(of: v.metal) == z)
        #expect(v.metal.frame == hostBefore.frame)
        let l = v.metal.metalLayer
        #expect(l.pixelFormat == .bgra8Unorm && l.framebufferOnly && !l.isOpaque && l.maximumDrawableCount == 3)
        #expect(l.colorspace != nil)

        v.acquire()
        #expect(v.renderer != nil)
        #expect(l.device === v.renderer?.device)
        l.drawableSize = CGSize(width: 64, height: 64)
        let t0 = CACurrentMediaTime()
        let d = l.nextDrawable()
        let ms = (CACurrentMediaTime() - t0) * 1000
        #expect(d != nil)
        #expect(ms < 100, "first nextDrawable after re-acquire took \(ms) ms")
    }
}
