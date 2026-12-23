import AppKit
import Testing
@testable import Lucid

@Suite("Sparkline layer")
struct SparklineLayerTests {
    /// The line is a CAShapeLayer path now (no draw pass): a rising series puts ink low-left and high-right, and nothing is drawn for < 2 values.
    @MainActor @Test func risingSeriesDrawsFromBottomLeftToTopRight() {
        let v = SparklineView(frame: NSRect(x: 0, y: 0, width: 120, height: 20))
        v.set((0..<60).map { Float($0) / 59 })
        v.layoutSubtreeIfNeeded()
        let w = 240, h = 40
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 2, y: -2)   // top-down, like a flipped view
        v.layer!.render(in: ctx)
        let d = ctx.data!.assumingMemoryBound(to: UInt8.self); let bpr = ctx.bytesPerRow
        func ink(x0: Int, x1: Int, y0: Int, y1: Int) -> Int {   // CGContext rows: y = 0 is the top of the data
            var n = 0
            for y in y0..<y1 { for x in x0..<x1 where d[y * bpr + x * 4 + 3] > 20 { n += 1 } }
            return n
        }
        let topRight = ink(x0: 180, x1: 240, y0: 0, y1: 20), bottomRight = ink(x0: 180, x1: 240, y0: 20, y1: 40)
        let topLeft = ink(x0: 0, x1: 60, y0: 0, y1: 20), bottomLeft = ink(x0: 0, x1: 60, y0: 20, y1: 40)
        #expect(topRight > 0 && bottomLeft > 0)
        #expect(topRight > bottomRight)
        #expect(bottomLeft > topLeft)
        v.set([1])
        let ctx2 = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        v.layer!.render(in: ctx2)
        let d2 = ctx2.data!.assumingMemoryBound(to: UInt8.self)
        var any = false; for i in 0..<(ctx2.bytesPerRow * h) where d2[i] != 0 { any = true; break }
        #expect(!any)
    }
}
