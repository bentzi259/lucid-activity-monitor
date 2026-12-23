import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers
import Testing
import LucidCore
import LucidDesign
@testable import LucidInsight
@testable import Lucid

@MainActor
struct StorageDiscMapTests {
    func segs(_ b: [(SegmentKind, UInt64)]) -> [StorageSegment] { b.map { StorageSegment(kind: $0.0, bytes: $0.1) } }

    @Test func sectorsCoverAFullTurnInKindOrder() {
        let s = StorageDiscMap.sectors(segs([(.system, 30), (.apps, 10), (.files, 40), (.free, 20)]))
        #expect(s.count == 8)
        #expect(s.map(\.kind) == SegmentKind.allCases)
        #expect(abs(s.last!.end - 2 * Double.pi) < 1e-9)
        #expect(abs((s[0].end - s[0].start) - 0.3 * 2 * Double.pi) < 1e-9)
        // contiguous, and a kind without bytes is empty
        for i in 1..<s.count { #expect(abs(s[i].start - s[i - 1].end) < 1e-9) }
        let docker = s[SegmentKind.allCases.firstIndex(of: .docker)!]
        #expect(docker.end == docker.start)
    }

    @Test func aThinSectorStaysVisibleAndTheTurnStillCloses() {
        let s = StorageDiscMap.sectors(segs([(.system, 1_000_000), (.apps, 3), (.free, 1_000_000)]))
        let apps = s[1]
        #expect(apps.end - apps.start >= StorageDiscMap.minSweep - 1e-12)
        #expect(abs(s.last!.end - 2 * Double.pi) < 1e-9)
    }

    @Test func noBytesGivesNoSectors() {
        #expect(StorageDiscMap.sectors([]).allSatisfy { $0.end == $0.start })
    }

    @Test func hitTestFindsTheSectorUnderThePointer() {
        let s = StorageDiscMap.sectors(segs([(.system, 25), (.apps, 25), (.files, 25), (.free, 25)]))   // quarter turns from the top, clockwise
        #expect(StorageDiscMap.hit(s, dx: 0.1, dy: -0.78) == .system)       // just right of 12 o'clock
        #expect(StorageDiscMap.hit(s, dx: 0.78, dy: 0.1) == .apps)          // 3 o'clock side, a little below
        #expect(StorageDiscMap.hit(s, dx: -0.1, dy: 0.78) == .files)        // just left of 6 o'clock
        #expect(StorageDiscMap.hit(s, dx: -0.78, dy: -0.1) == .free)
        #expect(StorageDiscMap.hit(s, dx: 0, dy: 0) == nil)                  // the platter is not a sector
        #expect(StorageDiscMap.hit(s, dx: 0.5, dy: 0.5) == .apps)            // r = 0.71 is in the band
    }

    @Test func theTiltedCameraMapsScreenToPlatter() {
        let R = 270.0
        // the platter centre is where the origin projects: straight back to (0, 0)
        let c = StorageDiscMap.unproject(dx: 0, dy: 0, R: R, y: 0)!
        #expect(abs(c.x) < 1e-9 && abs(c.z) < 1e-9)
        // a point on the right edge of the platter centre line stays on the x axis, about one radius out
        let e = StorageDiscMap.unproject(dx: R, dy: 0, R: R, y: 0)!
        #expect(abs(e.z) < 0.02 && abs(e.x - 1) < 0.05)
        // tilted: a screen step up is a bigger step away along the platter (the minor axis is about sin(elevation) of the major)
        let far = StorageDiscMap.unproject(dx: 0, dy: -R * sin(StorageDiscMap.elev), R: R, y: 0)!
        #expect(far.z < -0.9 && far.z > -1.4)
        // a hit through the camera: just right of the far side of the platter is the first sector
        let s = StorageDiscMap.sectors(segs([(.system, 25), (.apps, 25), (.files, 25), (.free, 25)]))
        let p = StorageDiscMap.unproject(dx: R * 0.1, dy: -R * 0.7 * sin(StorageDiscMap.elev), R: R)!
        #expect(StorageDiscMap.hit(s, dx: p.x, dy: p.z) == .system)
        // the platter has turned a quarter: the same spot now belongs to the sector that was a quarter turn behind
        #expect(StorageDiscMap.hit(s, dx: p.x, dy: p.z, spin: Double.pi / 2) == .free)
    }

    @Test func particleRatesFollowTheTraffic() {
        #expect(StorageDiscMap.density(0) == 0)
        #expect(StorageDiscMap.density(20_000) == 0)                         // below 50 KB/s: quiet
        let a = StorageDiscMap.density(2e6), b = StorageDiscMap.density(50e6), c = StorageDiscMap.density(1e9)
        #expect(0 < a && a < b && b < c && c == 1)
        #expect(StorageDiscMap.speed(0) == 0)
        #expect(StorageDiscMap.speed(a) < StorageDiscMap.speed(b) && StorageDiscMap.speed(c) <= 1.1 + 1e-9)
        #expect(StorageDiscMap.alive(0) == 0 && StorageDiscMap.alive(c) == StorageDiscMap.particles && StorageDiscMap.alive(a) >= 3)
    }

    @Test func calmMotionFallsToRest() {
        #expect(StorageDiscView.calmFactor(since: 0) == 1)
        #expect(StorageDiscView.calmFactor(since: 1.3) == 0)
        #expect(StorageDiscView.calmFactor(since: 0.4) > StorageDiscView.calmFactor(since: 0.9))
    }
}

/// Offscreen renders of the Storage page with the disc, for review (LUCID_DISC_OUT=<dir>); without it the test only checks the pipeline compiles and draws.
@MainActor
struct StorageDiscShotTests {
    static let out = ProcessInfo.processInfo.environment["LUCID_DISC_OUT"]

    static func png(_ img: CGImage, _ name: String) {
        guard let dir = out else { return }
        try? FileManager.default.createDirectory(atPath: URL(fileURLWithPath: dir).appendingPathComponent(name).deletingLastPathComponent().path, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dir).appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    }

    static func wrap(_ host: NSView, _ size: CGSize, dark: Bool) -> NSView {
        let w = NSView(frame: CGRect(origin: .zero, size: size)); w.wantsLayer = true
        w.layer?.backgroundColor = (dark ? NSColor(red: 0.047, green: 0.05, blue: 0.11, alpha: 1) : NSColor(red: 0.96, green: 0.96, blue: 0.99, alpha: 1)).cgColor
        host.frame = w.bounds; w.addSubview(host); return w
    }
    static func snap(_ v: NSView) -> CGImage? {
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
        v.cacheDisplay(in: v.bounds, to: rep)
        if let c = cg(rep), !isBlank(c) { return c }
        // dark appearance: cacheDisplay can come back empty; the layer tree renders it
        let w = Int(v.bounds.width) * 2, h = Int(v.bounds.height) * 2
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.scaleBy(x: 2, y: 2); v.layer?.render(in: ctx)
        return ctx.makeImage()
    }
    static func isBlank(_ img: CGImage) -> Bool {
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: -img.width / 2, y: -img.height / 2, width: img.width, height: img.height))
        return px[3] == 0
    }
    static func cg(_ rep: NSBitmapImageRep) -> CGImage? {
        guard let d = rep.representation(using: .png, properties: [:]), let src = CGImageSourceCreateWithData(d as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// The page in dark: cacheDisplay of an NSHostingView comes back empty for dark windows here, so the SwiftUI parts go through ImageRenderer and the disc is dropped in as a picture.
    static func heroPage(dark: Bool, model m: StorageModel, table: ProcessTableController, size: CGSize, rd: Double, wr: Double, measuring: Bool, hover: SegmentKind?, steps: Double) -> CGImage? {
        let segs = m.segments
        StorageDiscScene.shotProvider = { sz in
            let v = StorageDiscView(model: nil)
            v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            v.frame = CGRect(origin: .zero, size: sz)
            v.setSegments(segs); v.setMeasuring(measuring); v.shotSetRates(read: rd, write: wr)
            if let h = hover { v.setHovered(h); v.shotSettle() }
            v.shotAdvance(seconds: steps)
            return v.shot()
        }
        defer { StorageDiscScene.shotProvider = nil }
        let wide = size.width - 44 >= 700
        let h: CGFloat = wide ? 540 : 800
        let r = ImageRenderer(content: StorageHeroCard(model: m, wide: wide).padding(.horizontal, 22).padding(.vertical, 14).frame(width: size.width, height: h, alignment: .top).background(PageBackdrop()).environment(\.colorScheme, dark ? .dark : .light))
        r.scale = 2
        return r.cgImage
    }

    static func writeGif(_ frames: [CGImage], _ dir: String, _ name: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dir).appendingPathComponent(name) as CFURL, UTType.gif.identifier as CFString, frames.count, nil) else { return }
        CGImageDestinationSetProperties(d, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for f in frames { CGImageDestinationAddImage(d, f, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary) }
        CGImageDestinationFinalize(d)
    }

    @Test func discShadersCompileAndDraw() {
        StorageDiscView.shotMode = true
        defer { StorageDiscView.shotMode = false }
        let v = StorageDiscView(model: nil)
        v.frame = CGRect(x: 0, y: 0, width: 300, height: 262)
        v.setSegments([StorageSegment(kind: .system, bytes: 30), StorageSegment(kind: .files, bytes: 40), StorageSegment(kind: .free, bytes: 30)])
        v.shotSetRates(read: 3e8, write: 1e8)
        let img = v.shot()
        #expect(img != nil)
        if let img {
            // premultiplied BGRA: the disc centre is drawn, a far corner is see-through
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            var px = [UInt8](repeating: 0, count: 4)
            let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(img, in: CGRect(x: -2, y: -(img.height - 3), width: img.width, height: img.height))   // pixel (2, 2): top-left corner
            #expect(px[3] == 0)
        }
    }

    /// The disc alone (transparent PNGs, composited on a card colour by the viewer script): dark and light, every state, frames for the GIF.
    @Test func discOnly() throws {
        guard Self.out != nil else { return }
        StorageDiscView.shotMode = true
        defer { StorageDiscView.shotMode = false }
        let segs = StorageRenderTests.model().segments
        for dark in [true, false] {
            let d = dark ? "dark" : "light"
            for (name, rd, wr, measuring, hover) in [("idle", 0.0, 0.0, false, SegmentKind?.none), ("busy", 3.8e8, 1.2e8, false, nil), ("mid", 1.4e7, 2.9e6, false, nil),
                                                     ("measuring", 0, 0, true, nil), ("hover", 1.4e7, 2.9e6, false, .docker)] {
                let v = StorageDiscView(model: nil)
                v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                v.frame = CGRect(x: 0, y: 0, width: 420, height: 262)
                v.setSegments(segs); v.setMeasuring(measuring); v.shotSetRates(read: rd, write: wr)
                if let h = hover { v.setHovered(h); v.shotSettle() }
                for sec in 0..<3 {
                    v.shotAdvance(seconds: sec == 0 ? 0.4 : 1.0)
                    if let img = v.shot() { Self.png(img, "disc-\(name)-\(d)-t\(sec).png") }
                }
            }
            let v = StorageDiscView(model: nil)
            v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            v.frame = CGRect(x: 0, y: 0, width: 420, height: 262)
            v.setSegments(segs); v.shotSetRates(read: 3.8e8, write: 1.2e8)
            for i in 0..<24 {
                v.shotAdvance(seconds: 0.1)
                if i == 12 { v.setHovered(.docker) }
                if let img = v.shot() { Self.png(img, "frames/f\(d)-\(String(format: "%02d", i)).png") }
            }
        }
    }

    @Test func shots() async throws {
        guard Self.out != nil else { return }
        OVDiag.flatShots = true; StorageDiscView.shotMode = true
        defer { OVDiag.flatShots = false; StorageDiscView.shotMode = false }
        let table = ProcessTableController(kind: .disk, expandAll: false)
        table.apply(AppearanceRenderTests.snapshot())
        let cases: [(name: String, size: CGSize, dark: Bool, rd: Double, wr: Double, measuring: Bool, hover: SegmentKind?)] = {
            var c: [(String, CGSize, Bool, Double, Double, Bool, SegmentKind?)] = []
            for dark in [false, true] { for (n, sz) in [("page", CGSize(width: 1294, height: 830)), ("narrow", CGSize(width: 700, height: 900))] {
                let d = dark ? "dark" : "light"
                c.append(("\(n)-idle-\(d)", sz, dark, 0, 0, false, nil))
                c.append(("\(n)-busy-\(d)", sz, dark, 3.8e8, 1.2e8, false, nil))
                if n == "page" {
                    c.append(("\(n)-measuring-\(d)", sz, dark, 1.4e7, 2.9e6, true, nil))
                    c.append(("\(n)-hover-\(d)", sz, dark, 1.4e7, 2.9e6, false, .docker))
                }
            } }
            return c.map { (name: $0.0, size: $0.1, dark: $0.2, rd: $0.3, wr: $0.4, measuring: $0.5, hover: $0.6) }
        }()
        for c in cases {
            NSApp.appearance = NSAppearance(named: c.dark ? .darkAqua : .aqua)
            let m = StorageRenderTests.model()
            m.seed(space: m.space, layout: m.layout, items: m.items, snapshots: m.snapshots, ssd: m.ssd, others: m.others, swapUsedMiB: 8922.6, swapTotalMiB: 10240, measuredAt: nil, measuring: c.measuring)
            do {
                for sec in [0.0, 1.0, 2.0] { if let cg = Self.heroPage(dark: c.dark, model: m, table: table, size: c.size, rd: c.rd, wr: c.wr, measuring: c.measuring, hover: c.hover, steps: 0.5 + sec) { Self.png(cg, "\(c.name)-t\(Int(sec)).png") } }
                continue
            }
            let host = NSHostingView(rootView: StoragePage(model: m, table: table))
            host.sizingOptions = []
            let win = NSWindow(contentRect: CGRect(origin: .zero, size: c.size), styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: c.dark ? .darkAqua : .aqua)
            let wrap = Self.wrap(host, c.size, dark: c.dark); win.contentView = wrap
            StorageDiscView.last = nil
            for k in 0..<60 { wrap.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(120)); if k >= 7, StorageDiscView.last != nil { break } }
            guard let disc = StorageDiscView.last else { Issue.record("no disc"); continue }
            disc.shotSetRates(read: c.rd, write: c.wr)
            if let h = c.hover { disc.setHovered(h); disc.shotSettle() }
            for sec in [0.0, 1.0, 2.0] {
                disc.shotAdvance(seconds: sec == 0 ? 0.5 : 1.0)
                disc.shot()
                wrap.layoutSubtreeIfNeeded()
                if let cg = Self.snap(wrap) { Self.png(cg, "\(c.name)-t\(Int(sec)).png") }
            }
            win.contentView = nil
        }
    }

    /// 24 frames of the busy case (page size, dark), 0.1 s apart, cropped to the hero card, as a GIF plus the frames.
    @Test func gif() async throws {
        guard let dir = Self.out else { return }
        OVDiag.flatShots = true; StorageDiscView.shotMode = true
        defer { OVDiag.flatShots = false; StorageDiscView.shotMode = false }
        let table = ProcessTableController(kind: .disk, expandAll: false)
        table.apply(AppearanceRenderTests.snapshot())
        for dark in [true, false] {
            let m = StorageRenderTests.model()
            let size = CGSize(width: 1294, height: 830)
            do {
                var fr: [CGImage] = []
                for i in 0..<24 {
                    guard let cg = Self.heroPage(dark: dark, model: m, table: table, size: size, rd: 3.8e8, wr: 1.2e8, measuring: false, hover: i >= 12 ? .docker : nil, steps: 0.1 * Double(i + 1)),
                          let cc = cg.cropping(to: CGRect(x: 0, y: 0, width: cg.width, height: cg.height)) else { continue }
                    fr.append(cc)
                }
                Self.writeGif(fr, dir, "busy-\(dark ? "dark" : "light").gif"); continue
            }
            let host = NSHostingView(rootView: StoragePage(model: m, table: table))
            host.sizingOptions = []
            let win = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let wrap = Self.wrap(host, size, dark: dark); win.contentView = wrap
            StorageDiscView.last = nil
            for k in 0..<60 { wrap.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(120)); if k >= 7, StorageDiscView.last != nil { break } }
            guard let disc = StorageDiscView.last else { Issue.record("no disc"); return }
            disc.shotSetRates(read: 3.8e8, write: 1.2e8)
            var frames: [CGImage] = []
            for i in 0..<24 {
                disc.shotAdvance(seconds: 0.1)
                if i == 12 { disc.setHovered(.docker) }
                disc.shot()
                wrap.layoutSubtreeIfNeeded()
                guard let cg = Self.snap(wrap) else { continue }
                let crop = CGRect(x: 0, y: 0, width: cg.width, height: min(cg.height, Int(Double(cg.height) * 0.60)))
                if let cc = cg.cropping(to: crop) { frames.append(cc) }
            }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let url = URL(fileURLWithPath: dir).appendingPathComponent("busy-\(dark ? "dark" : "light").gif")
            if let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames.count, nil) {
                CGImageDestinationSetProperties(d, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
                for f in frames { CGImageDestinationAddImage(d, f, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary) }
                CGImageDestinationFinalize(d)
            }
            win.contentView = nil
            disc.setHovered(nil)
        }
    }
}
