import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers
import Testing
import LucidCore
import LucidDesign
@testable import Lucid

@MainActor
struct MNHeroMapTests {
    func mem(_ w: UInt64, _ a: UInt64, _ c: UInt64, _ ca: UInt64) -> MemoryHeroInput {
        var i = MemoryHeroInput(); i.total = 100; i.wired = w; i.app = a; i.compressed = c; i.cached = ca; i.free = 100 - w - a - c - ca; return i
    }
    @Test func memoryFractionsAddUpAndFreeIsTheRest() {
        let f = MemoryHeroMap.fractions(mem(10, 30, 5, 25))
        #expect(f.count == 5 && abs(f.reduce(0, +) - 1) < 1e-9)
        #expect(abs(f[4] - 0.30) < 1e-9 && abs(f[1] - 0.30) < 1e-9)
        #expect(MemoryHeroMap.fractions(MemoryHeroInput()) == [0, 0, 0, 0, 1])      // no total yet: all headroom
        var over = MemoryHeroInput(); over.total = 100; over.wired = 60; over.app = 60
        #expect(abs(MemoryHeroMap.fractions(over).reduce(0, +) - 1) < 1e-9)          // never above the whole
    }
    @Test func pagingRatesComeFromCounterDeltasOnly() {
        let a = VMCounters(pageins: 100, pageouts: 10, swapins: 5, swapouts: 5, compressions: 1000, decompressions: 900)
        let b = VMCounters(pageins: 300, pageouts: 20, swapins: 15, swapouts: 25, compressions: 1400, decompressions: 1100)
        let r = MemoryHeroMap.rates(a, b, dt: 2)!
        #expect(abs(r.bus - (200 + 10 + 400 + 200) / 2) < 1e-9 && abs(r.swap - 15) < 1e-9)
        #expect(MemoryHeroMap.rates(b, a, dt: 2) == nil)        // a counter that went backwards is not a rate
        #expect(MemoryHeroMap.rates(a, b, dt: 60) == nil)       // a long gap (page was hidden) is not a rate either
        #expect(MemoryHeroMap.density(0, full: 100) == 0 && MemoryHeroMap.density(100, full: 100) == 1)
        #expect(MemoryHeroMap.density(10, full: 100) < MemoryHeroMap.density(50, full: 100))
    }
    @Test func pressureRingAndSwapSlab() {
        #expect(MemoryHeroMap.ring(1) < MemoryHeroMap.ring(2) && MemoryHeroMap.ring(2) < MemoryHeroMap.ring(4) && MemoryHeroMap.ring(4) == 1)
        #expect(MemoryHeroMap.slabHalf(0) < MemoryHeroMap.slabHalf(1024) && MemoryHeroMap.slabHalf(1024) < MemoryHeroMap.slabHalf(20000))
        #expect(MemoryHeroMap.slabHalf(1e9) <= 0.5)
    }
    @Test func theLayersStackBottomUpAndTheSceneIsInsideTheBoxBudget() {
        let f = MemoryHeroMap.fractions(mem(10, 30, 5, 25))
        let b = MemoryHeroMap.boxes(frac: f, lift: [0, 0, 0, 0, 0], tints: [SIMD3<Float>](repeating: [1, 1, 1], count: 5), slab: 0.2, slabGlow: 0, act: 0, dark: true)
        #expect(b.count <= MNHeroCam.maxBoxes)
        let first = b.filter { $0.kind >= 0 && abs($0.c.x + 0.88) < 0.01 && abs($0.c.z + 0.33) < 0.01 }.sorted { $0.c.y < $1.c.y }
        #expect(first.map(\.kind) == [0, 1, 2, 3, 4])
        for k in 1..<first.count { #expect(abs((first[k - 1].c.y + first[k - 1].h.y) - (first[k].c.y - first[k].h.y)) < 1e-5) }
        #expect(abs((first.last!.c.y + first.last!.h.y) - (MemoryHeroMap.boardY + MemoryHeroMap.moduleH)) < 1e-5)
    }
    @Test func pointerFindsTheLayerUnderIt() {
        let f = MemoryHeroMap.fractions(mem(10, 30, 5, 25))
        let b = MemoryHeroMap.boxes(frac: f, lift: [0, 0, 0, 0, 0], tints: [SIMD3<Float>](repeating: [1, 1, 1], count: 5), slab: 0.2, slabGlow: 0, act: 0, dark: true)
        let R = 240.0
        for (k, y) in [(0, 0.06 + 0.03), (1, 0.06 + 0.40 * 0.10 + 0.40 * 0.15), (3, 0.06 + 0.40 * 0.45 + 0.40 * 0.12)] {   // a point on the front face of the module at (-0.88, +0.33)
            let p = MNHeroCam.project([-0.88, y, 0.33 + 0.13], R: R)
            #expect(MemoryHeroMap.hit(b, dx: p.x, dy: p.y, R: R) == k, "layer \(k)")
        }
        let off = MNHeroCam.project([0, 0, 1.3], R: R)
        #expect(MemoryHeroMap.hit(b, dx: off.x, dy: off.y, R: R) == nil)
    }

    @Test func wifiFieldsReadAsWords() {
        #expect(NetworkText.phyName(7, band: 2) == "Wi-Fi 7 (802.11be)")
        #expect(NetworkText.phyName(6, band: 3) == "Wi-Fi 6E (802.11ax)" && NetworkText.phyName(6, band: 2) == "Wi-Fi 6 (802.11ax)")
        #expect(NetworkText.phyName(0, band: 2) == nil)
        #expect(NetworkText.bandName(2) == "5 GHz" && NetworkText.bandName(0) == nil && NetworkText.widthName(4) == "160 MHz" && NetworkText.widthName(9) == nil)
        var l = NetworkLink(); l.kind = .wifi; l.phy = 7; l.band = 2; l.channel = 44; l.width = 4
        #expect(NetworkText.wifiLine(l) == "Wi-Fi 7 (802.11be) \u{00B7} 5 GHz \u{00B7} channel 44 \u{00B7} 160 MHz")
        l.phy = nil; l.width = nil
        #expect(NetworkText.wifiLine(l) == "Wi-Fi \u{00B7} 5 GHz \u{00B7} channel 44")     // only what was read
        #expect(NetworkText.linkSpeed(1000) == "1 Gbps" && NetworkText.linkSpeed(2500) == "2.5 Gbps" && NetworkText.linkSpeed(100) == "100 Mbps")
        #expect(NetworkText.quality(rssi: -45) == 1 && NetworkText.quality(rssi: -95) == 0 && NetworkText.quality(rssi: nil) == 0)
        #expect(NetworkText.signalWord(rssi: -50) == "excellent" && NetworkText.signalWord(rssi: -81) == "weak")
        #expect(NetworkText.dbm(-81) == "\u{2212}81 dBm")
    }
    @Test func appsSplitIntoSlotsAndPacketsPickTheirColourFromTheShares() {
        let g: [(id: String, name: String, down: Double?, up: Double?, path: String?)] = [("a", "A", 600, 0, nil), ("b", "B", 300, 100, nil), ("c", "C", 50, 0, nil), ("d", "D", 20, 0, nil), ("e", "E", 20, 0, nil), ("f", "F", 10, 0, nil), ("z", "Z", 0, 0, nil), ("n", "N", nil, nil, nil)]
        let s = NetworkHeroMap.split(g)
        #expect(s.apps.map(\.name) == ["A", "B", "C", "D"])                       // no traffic, no row
        #expect(s.elseDown == 30 && s.elseUp == 0)
        var i = NetworkHeroInput(); i.apps = s.apps; i.elseDown = s.elseDown; i.elseUp = s.elseUp
        let c = NetworkHeroMap.cdf(NetworkHeroMap.weights(i, down: true))
        #expect(c.count == 5 && c.last == 1 && zip(c, c.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(abs(c[0] - 0.6) < 0.01)
        #expect(NetworkHeroMap.cdf([0, 0, 0, 0, 0]) == [0, 0, 0, 0, 0])
    }
    @Test func theLitLinkFollowsTheRoute() {
        var l = NetworkLink()
        #expect(NetworkHeroMap.modes(l).ghost == 1)
        l.kind = .wifi; l.rssi = -60
        #expect(NetworkHeroMap.modes(l).wifi == 1 && NetworkHeroMap.waveAmp(l) > NetworkHeroMap.waveAmp(NetworkLink()))
        l.rssi = -85; let weak = NetworkHeroMap.waveAmp(l); l.rssi = -50
        #expect(weak < NetworkHeroMap.waveAmp(l))                                   // wave strength = signal quality
        l.kind = .wired
        #expect(NetworkHeroMap.modes(l).wired == 1 && NetworkHeroMap.ring(l) == 1)
    }
    @Test func theLinkReaderGivesAnAnswerWithoutPermission() {
        let l = NetworkLinkReader.read()
        if l.kind == .wifi { #expect(!l.iface.isEmpty) }
        if l.kind == .wired { #expect(!l.name.isEmpty) }
    }
}

/// Offscreen renders of the two heroes (LUCID_HERO_OUT=<dir>): dark and light, page width and narrow, and a 24-frame GIF each. Without the variable the tests check that the shaders compile and draw.
@MainActor
struct MNHeroShotTests {
    static let out = ProcessInfo.processInfo.environment["LUCID_HERO_OUT"]

    static func memory() -> MemoryHeroInput {
        let gb: UInt64 = 1 << 30
        var i = MemoryHeroInput(); i.total = 36 * gb; i.wired = gb * 42 / 10; i.app = gb * 156 / 10; i.compressed = gb * 21 / 10; i.cached = gb * 98 / 10; i.free = i.total - i.wired - i.app - i.compressed - i.cached
        i.swapUsedMiB = 1229; i.swapTotalMiB = 4096; i.pressure = 1; i.busRate = 4200; i.swapRate = 380; i.rated = true; i.chip = "Apple M5 Max"
        i.topApps = [MemoryTopApp(id: "1", name: "Google Chrome", bytes: 5 * gb, path: nil), MemoryTopApp(id: "2", name: "Xcode", bytes: 3 * gb, path: nil), MemoryTopApp(id: "3", name: "Claude", bytes: 2 * gb, path: nil)]
        return i
    }
    static func network(_ kind: NetworkLink.Kind = .wifi, busy: Bool = true) -> NetworkHeroInput {
        var i = NetworkHeroInput()
        var l = NetworkLink(); l.kind = kind; l.wifiPresent = true; l.wiredPresent = true
        if kind == .wifi { l.iface = "en0"; l.phy = 7; l.band = 2; l.channel = 44; l.width = 4; l.rssi = -61; l.noise = -95; l.txMbps = 432 }
        if kind == .wired { l.iface = "en5"; l.name = "USB 10/100/1000 LAN"; l.linkMbps = 1000 }
        i.link = l
        if kind != .none && busy {
            i.down = 9.4e6; i.up = 1.2e6
            i.apps = [NetworkApp(id: "1", name: "Safari", down: 4.1e6, up: 0.3e6, path: nil), NetworkApp(id: "2", name: "Xcode", down: 2.6e6, up: 0.2e6, path: nil), NetworkApp(id: "3", name: "Slack", down: 1.1e6, up: 0.4e6, path: nil), NetworkApp(id: "4", name: "Software Update", down: 0.9e6, up: 0, path: nil)]
            i.elseDown = 0.7e6; i.elseUp = 0.3e6
        } else if kind != .none { i.down = 0; i.up = 0 }
        return i
    }

    static func write(_ img: CGImage, _ name: String) {
        guard let dir = out else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dir).appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    }
    static func gif(_ frames: [CGImage], _ name: String) {
        guard let dir = out, !frames.isEmpty else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dir).appendingPathComponent(name) as CFURL, UTType.gif.identifier as CFString, frames.count, nil) else { return }
        CGImageDestinationSetProperties(d, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for f in frames { CGImageDestinationAddImage(d, f, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary) }
        CGImageDestinationFinalize(d)
    }

    static func card<V: View>(_ v: V, dark: Bool, size: CGSize) -> CGImage? {
        let r = ImageRenderer(content: v.padding(.horizontal, 16).padding(.vertical, 10).frame(width: size.width, height: size.height, alignment: .top).background(PageBackdrop()).environment(\.colorScheme, dark ? .dark : .light))
        r.scale = 2; return r.cgImage
    }
    static func memoryPage(dark: Bool, width: CGFloat, input: MemoryHeroInput, steps: Double, hover: Int? = nil) -> CGImage? {
        let wide = width - 32 >= 700, sh: CGFloat = wide ? 430 : 340 - 60
        MemoryScene.shotProvider = { sz in
            let v = MemoryHeroView(); v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); v.frame = CGRect(origin: .zero, size: sz)
            v.set(input, animated: false); if let h = hover { v.setHovered(h) }; v.shotAdvance(seconds: steps); return v.shotWithLabels()
        }
        defer { MemoryScene.shotProvider = nil }
        let m = MemoryHeroModel(); m.input = input; m.hover.index = hover
        return card(MemoryHeroCard(model: m, wide: wide, sceneH: sh), dark: dark, size: CGSize(width: width, height: wide ? 510 : 520))
    }
    static func networkPage(dark: Bool, width: CGFloat, input: NetworkHeroInput, steps: Double, hover: Int? = nil) -> CGImage? {
        let wide = width - 32 >= 700, sh: CGFloat = wide ? 430 : 340 - 60
        NetworkScene.shotProvider = { sz in
            let v = NetworkHeroView(); v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); v.frame = CGRect(origin: .zero, size: sz)
            v.set(input, animated: false); if let h = hover { v.setHovered(h) }; v.shotAdvance(seconds: steps); return v.shotWithLabels()
        }
        defer { NetworkScene.shotProvider = nil }
        SpeedTestController.shared.useSampleResults()   // the Speed card shows numbers in the shots
        let m = NetworkHeroModel(); m.input = input; m.hover.index = hover
        return card(NetworkHeroCard(model: m, wide: wide, sceneH: sh), dark: dark, size: CGSize(width: width, height: wide ? 510 : 520))
    }

    @Test func shadersCompileAndDraw() {
        MNHeroMetalView.shotMode = true
        defer { MNHeroMetalView.shotMode = false }
        for dark in [true, false] {
            let m = MemoryHeroView(); m.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); m.frame = CGRect(x: 0, y: 0, width: 640, height: 300)
            m.set(Self.memory(), animated: false)
            #expect(m.shot() != nil)
            let n = NetworkHeroView(); n.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); n.frame = CGRect(x: 0, y: 0, width: 640, height: 300)
            n.set(Self.network(), animated: false)
            #expect(n.shot() != nil)
        }
    }

    /// Network models close-ups (LUCID_NET_MODELS_OUT=<dir>): the bare hero scene at two window sizes, Wi-Fi and wired, dark and light.
    @Test func netModels() {
        guard let dir = ProcessInfo.processInfo.environment["LUCID_NET_MODELS_OUT"] else { return }
        let tagName = ProcessInfo.processInfo.environment["LUCID_NET_MODELS_TAG"] ?? "after"
        MNHeroMetalView.shotMode = true; OVDiag.flatShots = true
        defer { MNHeroMetalView.shotMode = false; OVDiag.flatShots = false }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for dark in [true, false] { for (kind, kn) in [(NetworkLink.Kind.wifi, "wifi"), (.wired, "wired")] { for (w, h) in [(1500, 950), (1100, 800)] {
            let v = NetworkHeroView(); v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); v.frame = CGRect(x: 0, y: 0, width: w, height: h)
            v.set(Self.network(kind), animated: false); v.shotAdvance(seconds: 3)
            if let i = v.shotWithLabels() {
                let url = URL(fileURLWithPath: dir).appendingPathComponent("\(tagName)-\(kn)-\(dark ? "dark" : "light")-\(w)x\(h).png")
                if let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) { CGImageDestinationAddImage(d, i, nil); CGImageDestinationFinalize(d) }
            }
        } } }
    }

    @Test func shots() {
        guard Self.out != nil else { return }
        MNHeroMetalView.shotMode = true; OVDiag.flatShots = true
        defer { MNHeroMetalView.shotMode = false; OVDiag.flatShots = false }
        for dark in [true, false] {
            let tag = dark ? "dark" : "light"
            for (nm, w) in [("wide", CGFloat(1294)), ("narrow", CGFloat(700))] {
                if let i = Self.memoryPage(dark: dark, width: w, input: Self.memory(), steps: 3) { Self.write(i, "memory-\(tag)-\(nm).png") }
                if let i = Self.networkPage(dark: dark, width: w, input: Self.network(), steps: 3) { Self.write(i, "network-\(tag)-\(nm).png") }
            }
            if let i = Self.networkPage(dark: dark, width: 1294, input: Self.network(.wired), steps: 3) { Self.write(i, "network-\(tag)-ethernet.png") }
            if let i = Self.networkPage(dark: dark, width: 1294, input: Self.network(.none), steps: 3) { Self.write(i, "network-\(tag)-none.png") }
            var hot = Self.memory(); hot.pressure = 2; hot.swapUsedMiB = 9000; hot.swapRate = 3000
            if let i = Self.memoryPage(dark: dark, width: 1294, input: hot, steps: 3, hover: 2) { Self.write(i, "memory-\(tag)-hover-pressure.png") }
            if let i = Self.networkPage(dark: dark, width: 1294, input: Self.network(), steps: 3, hover: 1) { Self.write(i, "network-\(tag)-hover.png") }
            var mf: [CGImage] = [], nf: [CGImage] = []
            for k in 0..<24 {
                let st = 0.1 * Double(k + 1)
                if let i = Self.memoryPage(dark: dark, width: 1294, input: Self.memory(), steps: st, hover: k >= 12 ? 1 : nil) { mf.append(i) }
                if let i = Self.networkPage(dark: dark, width: 1294, input: Self.network(), steps: st, hover: k >= 12 ? 0 : nil) { nf.append(i) }
            }
            Self.gif(mf, "memory-\(tag).gif"); Self.gif(nf, "network-\(tag).gif")
        }
    }
}
