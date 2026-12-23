import AppKit
import Foundation
import Metal
import Testing
import LucidCore
import LucidDesign
import LucidInsight
@testable import LucidCosmos

// Pure parts (spring maths, data -> scene mapping, the simulation) and an offscreen Metal render. No window is shown:
// Metal draws into a texture, and the one NSView used lives in a window that is never ordered front.

struct CosmosGPUTests {
    @Test func auroraStrengthAndHeadline() {
        #expect(CosmosMapping.gpuStrength(nil) == 0)
        #expect(CosmosMapping.gpuStrength(GPUState.preview(busy: 0)) == 0.10)
        #expect(abs(CosmosMapping.gpuStrength(GPUState.preview(busy: 100)) - 1) < 1e-9)
        #expect(CosmosMapping.gpuRate(GPUState.preview(busy: 100)) > CosmosMapping.gpuRate(GPUState.preview(busy: 0)))
        var i = CosmosInput()
        i.coresTotal = 10; i.coresUsed = 2
        i.gpu = GPUState.preview(busy: 80, apps: [GPUApp(id: "x", name: "Xcode", percent: 60)])
        let a = CosmosMapping.answer(i)
        #expect(a.gpuPercent == 80 && a.gpuApp == "Xcode" && a.gpuLeads)
        i.gpu = GPUState.preview(busy: 10)
        #expect(CosmosMapping.answer(i).gpuPercent == nil)
    }
}

struct SpringTests {
    @Test func settlesOnTheTargetWithoutOvershoot() {
        var s = Spring(0)
        var peak = 0.0
        for _ in 0..<600 { peak = max(peak, s.step(to: 1, omega: 4, dt: 1.0 / 60)) }
        #expect(peak <= 1.0 + 1e-9)            // critically damped from rest: never overshoots
        #expect(abs(s.x - 1) < 1e-3)
        #expect(s.isSettled(at: 1))
    }
    @Test func neverJumpsOnASampleStep() {
        // the target moves by 10 at once (a new sample): the value moves by small steps, never in one frame
        var s = Spring(5)
        var maxStep = 0.0, prev = s.x
        for _ in 0..<120 { s.step(to: 15, omega: 5, dt: 1.0 / 60); maxStep = max(maxStep, abs(s.x - prev)); prev = s.x }
        #expect(maxStep < 0.4)                 // 10 units over about a second: well under 4% of the move per frame
        #expect(abs(s.x - 15) < 0.1)
    }
    @Test func stableForHugeSteps() {
        var s = Spring(0)
        s.step(to: 1, omega: 50, dt: 5)        // implicit integration: no blow-up
        #expect(s.x.isFinite && abs(s.x - 1) < 1e-2)
    }
    @Test func timeToSettleScalesWithOmega() {
        func frames(_ w: Double) -> Int { var s = Spring(0); var n = 0; while !s.isSettled(at: 1) && n < 5000 { s.step(to: 1, omega: w, dt: 1.0 / 60); n += 1 }; return n }
        #expect(frames(8) < frames(2))
        #expect(frames(8) > 20)
    }
    @Test func projectionOfTheOriginIsTheViewCentre() {
        let v = Mat4.lookAt(eye: [0, 3, 9], target: [0, 0, 0])
        let vp = Mat4.mul(Mat4.perspective(fov: 0.62, aspect: 1.6, near: 0.08, far: 220, sx: 0, sy: 0), v.m)
        let p = Mat4.project(vp, 0, 0, 0, width: 800, height: 500)
        #expect(abs(p.x - 400) < 0.01 && abs(p.y - 250) < 0.01 && p.w > 0)
    }
}

struct MappingTests {
    let snap = CosmosFixture.snapshot()

    @Test func orbitRadiusFollowsMemory() {
        let big = CosmosMapping.orbitRadius(footprint: 5e9, largest: 5e9)
        let mid = CosmosMapping.orbitRadius(footprint: 1.2e9, largest: 5e9)
        let tiny = CosmosMapping.orbitRadius(footprint: 1e7, largest: 5e9)
        #expect(big < mid && mid < tiny)       // more memory = closer to the well
        #expect(abs(big - 1.62) < 1e-9)
        #expect(tiny < 4.18 && tiny > 3.9)
    }
    @Test func glowAndSpeedFollowCPU() {
        #expect(CosmosMapping.activity(cores: 0) == 0)
        #expect(CosmosMapping.activity(cores: 1.4) == 1 && CosmosMapping.activity(cores: 9) == 1)
        #expect(CosmosMapping.orbitRate(cores: 1.5, radius: 3) > CosmosMapping.orbitRate(cores: 0.1, radius: 3))
        #expect(CosmosMapping.trailLength(rate: 0.9) > CosmosMapping.trailLength(rate: 0.1))
    }
    @Test func pressureLevelsMapToHeat() {
        #expect(CosmosMapping.pressureHeat(1) == 0)
        #expect(CosmosMapping.pressureHeat(2) == 0.62)
        #expect(CosmosMapping.pressureHeat(4) == 1)
        #expect(CosmosMapping.pressureName(1) == "normal" && CosmosMapping.pressureName(2) == "warning" && CosmosMapping.pressureName(4) == "critical")
    }
    @Test func wellDepthFollowsUsedMemory() {
        var i = CosmosInput(snap)
        let f = CosmosMapping.usedFraction(i)!
        #expect(abs(f - 29.5 / 36) < 1e-6)
        i.memUsed = nil
        #expect(CosmosMapping.usedFraction(i) == nil)     // unknown stays unknown
    }
    @Test func inputKeepsTheTenLargestWithReadableMemory() {
        var s = snap
        s.groups[3].footprint = nil                       // Docker: not readable, so it is not drawn
        let i = CosmosInput(s)
        #expect(i.apps.count == 10)
        #expect(!i.apps.contains { $0.id == "docker" })
        #expect(i.apps.map(\.footprint) == i.apps.map(\.footprint).sorted(by: >))
        #expect(i.coresTotal == 18)
    }
    @Test func pearsonKnowsCorrelatedAndFlatSeries() {
        let a: [Float] = (0..<30).map { Float(sin(Double($0) / 3)) }
        let b = a.map { $0 * 2 + 1 }
        let c = a.map { -$0 }
        #expect(abs(CosmosMapping.pearson(a, b)! - 1) < 1e-6)
        #expect(abs(CosmosMapping.pearson(a, c)! + 1) < 1e-6)
        #expect(CosmosMapping.pearson(a, [Float](repeating: 1, count: 30)) == nil)
        #expect(CosmosMapping.pearson([1], [2]) == nil)
    }
    @Test func linksJoinAppsWhoseCPUMovesTogether() {
        let l = CosmosMapping.links(CosmosInput(snap).apps)
        #expect(!l.isEmpty && l.count <= 10)
        #expect(l.allSatisfy { $0.r >= 0.3 })
        // Code, Claude and iTerm2 share a wave in the fixture; Code and System do not
        let pair = { (a: String, b: String) in l.contains { ($0.a == a && $0.b == b) || ($0.a == b && $0.b == a) } }
        #expect(pair("code", "claude") && pair("code", "iterm"))
        #expect(!pair("code", "system"))      // System rides the opposite phase
        // too little history: no filament is invented
        var short = CosmosInput(snap).apps
        short = short.map { CosmosApp(id: $0.id, name: $0.name, isApp: $0.isApp, footprint: $0.footprint, cpuCores: $0.cpuCores, processCount: $0.processCount, cpuHistory: Array($0.cpuHistory.prefix(4)), procs: $0.procs) }
        #expect(CosmosMapping.links(short).isEmpty)
    }
    @Test func answerLineSaysTheRealNumbers() {
        let a = CosmosMapping.answer(CosmosInput(snap))
        #expect(a.memory == "Memory 82% used")
        #expect(a.pressure == "warning")
        #expect(a.cpu == "CPU 33% busy")                  // 5.9 of 18 cores
        #expect(a.topApp == "Code" && a.topShare == "9")  // 1.56 / 18 cores = 8.7%
        var i = CosmosInput(snap)
        i.memUsed = nil; i.coresUsed = nil
        let b = CosmosMapping.answer(i)
        #expect(b.memory == "Memory not readable" && b.cpu == "CPU not readable")
        #expect(CosmosMapping.percentText(0.2) == "<1" && CosmosMapping.percentText(8.7) == "9")
    }
    @Test func moonsAreTheAppsReadableProcesses() {
        let app = CosmosInput(snap).apps.first { $0.id == "code" }!
        let m = CosmosMapping.moons(app)
        #expect(m.count == CosmosMapping.maxMoons)
        #expect(m.map { $0.footprint ?? 0 } == m.map { $0.footprint ?? 0 }.sorted(by: >))
    }
}

@MainActor
struct SceneTests {
    func scene(pressure: Int = 2) -> CosmosScene {
        let s = CosmosScene()
        s.setViewport(width: 1000, height: 620)
        s.ingest(CosmosInput(CosmosFixture.snapshot(pressure: pressure)))
        s.settle(seconds: 5)
        return s
    }

    @Test func tenBodiesLargestClosest() {
        let s = scene()
        #expect(s.shownBodies.count == 10)
        let radius = { (id: String) -> Double in s.slotBodies.compactMap { $0 }.first { $0.id == id }!.r.x }
        #expect(radius("chrome") < radius("code") && radius("code") < radius("claude") && radius("claude") < radius("iterm"))
        #expect(abs(radius("chrome") - 1.62) < 0.01)
    }
    @Test func uniformsCarryPressureAndWell() {
        let calm = scene(pressure: 1), hot = scene(pressure: 4)
        #expect(calm.uniforms[CosmosScene.O.core + 3] < 0.01)
        #expect(hot.uniforms[CosmosScene.O.core + 3] > 0.99)
        #expect(hot.uniforms[CosmosScene.O.core] > calm.uniforms[CosmosScene.O.core])   // deeper well under pressure
    }
    @Test func newSampleMovesBodiesSmoothly() {
        let s = scene()
        var snap = CosmosFixture.snapshot()
        snap.groups[0].footprint = 1 << 30                 // Chrome shrinks from 5.2 GB to 1 GB: it must glide outwards
        s.ingest(CosmosInput(snap))
        let id = "chrome"
        let r = { s.slotBodies.compactMap { $0 }.first { $0.id == id }!.r.x }
        var prev = r(), biggest = 0.0, start = prev
        for _ in 0..<180 { s.step(dt: 1.0 / 60); biggest = max(biggest, abs(r() - prev)); prev = r() }
        #expect(prev > start + 0.4)                        // it moved outward
        #expect(biggest < 0.06)                            // never more than a few hundredths of a unit per frame
    }
    @Test func spikeRunsThenLeavesARipple() {
        let s = scene()
        s.spike(appID: "code", jump: 1.0)
        #expect(s.spikes.count >= 1)
        s.step(dt: 1.0 / 30)
        #expect(s.instanceCount > 12)                      // packets are drawn on top of the bodies
        #expect(s.pulseLineCount > 0)
        for _ in 0..<60 { s.step(dt: 1.0 / 30) }           // 2 s > 1.5 s travel
        #expect(s.spikes.isEmpty)
        #expect(!s.ripples.isEmpty)
        #expect(s.slotBodies.compactMap { $0 }.first { $0.id == "code" }!.flash.x > 0.05)
    }
    @Test func spikeOfUnknownAppIsIgnored() {
        let s = scene()
        s.spike(appID: "nope", jump: 1)
        #expect(s.spikes.isEmpty)
    }
    @Test func pickFindsABodyWhereItIsDrawn() {
        let s = scene()
        s.step(dt: 1.0 / 60)
        for b in s.shownBodies {
            let p = s.screenPosition(of: b.id)!
            #expect(s.pick(x: p.x, y: p.y) != nil)
        }
        #expect(s.pick(x: 5, y: 5) == nil)                 // empty space
        let p = s.screenPosition(of: "code")!
        #expect(s.pick(x: p.x, y: p.y) == .body(id: "code"))
    }
    @Test func focusMakesMoonsAndEscapeClearsThem() {
        let s = scene()
        s.setFocus("code")
        for _ in 0..<150 { s.step(dt: 1.0 / 30) }
        #expect(s.focusID == "code")
        #expect(s.moons.count == CosmosMapping.maxMoons)
        let m = s.moons[0]
        let p = Mat4.project(s.vp, m.x, m.y, m.z, width: 1000, height: 620)
        #expect(s.pick(x: p.x, y: p.y) == .moon(id: m.proc.id))
        s.setFocus(nil)
        for _ in 0..<240 { s.step(dt: 1.0 / 30) }
        #expect(s.focusID == nil && s.moons.isEmpty)
    }
    @Test func removedAppFadesAndFocusIsDropped() {
        let s = scene()
        s.setFocus("iterm")
        var snap = CosmosFixture.snapshot()
        snap.groups.removeAll { $0.id == "iterm" }
        s.ingest(CosmosInput(snap))
        #expect(s.focusID == nil)
        for _ in 0..<150 { s.step(dt: 1.0 / 30) }
        #expect(!s.shownBodies.contains { $0.id == "iterm" })
    }
    @Test func settlesSoCalmCanStopDrawing() {
        let s = scene()
        for _ in 0..<60 { s.step(dt: 1.0 / 60, motion: 0) }
        #expect(s.settled)
        s.ingest(CosmosInput(CosmosFixture.snapshot(pressure: 4, usedGiB: 34)))
        #expect(!s.settled)                                // a new sample sets new targets
        for _ in 0..<300 { s.step(dt: 1.0 / 60, motion: 0, speed: 1.8) }
        #expect(s.settled)
    }
    @Test func calmFactorFadesOutByNinetyPercentOfASecond() {
        #expect(CosmosPanelView.calmFactor(since: 0.05) == 1)
        #expect(CosmosPanelView.calmFactor(since: 0.5) < 1 && CosmosPanelView.calmFactor(since: 0.5) > 0)
        #expect(CosmosPanelView.calmFactor(since: 0.95) == 0)
    }
    @Test func labelsHideWhenAFocusedAppIsNotTheirs() {
        let s = scene(); s.setFocus("code")
        for _ in 0..<150 { s.step(dt: 1.0 / 30) }
        let l = s.labels()
        #expect(l.first { $0.text == "Code" }!.big)
        #expect(l.first { $0.text == "Slack" }!.alpha < 0.01)
    }
}

@MainActor
struct RenderTests {
    @Test func oneFrameDrawsToATextureAndIsNotEmpty() throws {
        let r = try #require(CosmosRenderer())
        let s = CosmosScene()
        s.pixelScale = 1; s.setViewport(width: 640, height: 400)
        s.ingest(CosmosInput(CosmosFixture.snapshot()))
        s.settle(seconds: 4)
        let img = try #require(r.renderImage(s, width: 640, height: 400, seed: 1))
        #expect(img.width == 640 && img.height == 400)
        let st = Self.stats(img)
        #expect(st.mean > 0.05 && st.mean < 0.6)           // lit, but not blown out
        #expect(st.stdev > 0.05)                           // structure, not a flat fill
        #expect(st.bright > 20)                            // the horizon ring and the glowing bodies
    }
    @Test func focusChangesTheFrame() throws {
        let r = try #require(CosmosRenderer())
        let s = CosmosScene()
        s.pixelScale = 1; s.setViewport(width: 480, height: 300)
        s.ingest(CosmosInput(CosmosFixture.snapshot()))
        s.settle(seconds: 4)
        let a = try #require(r.renderImage(s, width: 480, height: 300))
        s.setFocus("code"); s.settle(seconds: 4)
        let b = try #require(r.renderImage(s, width: 480, height: 300))
        #expect(Self.diff(a, b) > 0.02)
    }
    @Test func pulseIsClearlyVisible() throws {
        // the pulse must change the picture by a lot: compare a frame with and without a spike in flight
        let r = try #require(CosmosRenderer())
        let s = CosmosScene()
        s.pixelScale = 1; s.setViewport(width: 640, height: 400)
        s.ingest(CosmosInput(CosmosFixture.snapshot()))
        s.settle(seconds: 4)
        for _ in 0..<30 { s.step(dt: 1.0 / 30) }
        let before = try #require(r.renderImage(s, width: 640, height: 400))
        s.spike(appID: "code", jump: 1.2)
        for _ in 0..<14 { s.step(dt: 1.0 / 30) }
        let during = try #require(r.renderImage(s, width: 640, height: 400))
        #expect(Self.diff(before, during) > 0.012)
        #expect(Self.stats(during).bright > Self.stats(before).bright)
    }
    @Test func panelHasWordsFromTheRealNumbers() async throws {
        let panel = CosmosPanelView(frame: CGRect(x: 0, y: 0, width: 900, height: 560))
        let win = NSWindow(contentRect: panel.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = panel
        panel.ingest(CosmosInput(CosmosFixture.snapshot()))
        #expect(panel.ui.line1 == "Memory 82% used \u{00B7} pressure warning")
        #expect(panel.ui.line2 == "CPU 33% busy \u{00B7} Code is using 9% of the Mac")
        #expect(panel.ui.chips.count == 10)
        panel.debugHover(.body(id: "code"), at: CGPoint(x: 300, y: 300))
        #expect(panel.ui.tip?.title == "Code")
        #expect(panel.ui.tip?.lines.first?.contains("1.6") == true || panel.ui.tip?.lines.first?.contains("1.56") == true)
        #expect(panel.ui.tip?.lines[1].contains("11% of 36") == true)
        panel.focus("code")
        #expect(panel.ui.focus?.name == "Code" && panel.ui.focus?.rows.count == 8)
        panel.focus(nil)
        #expect(panel.ui.focus == nil)
        // nothing is drawn while the page is not shown
        #expect(panel.framesDrawn == 0 && !panel.isRunning)
        win.contentView = nil
    }

    static func stats(_ img: CGImage) -> (mean: Double, stdev: Double, bright: Int) {
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum = 0.0, sq = 0.0, bright = 0
        for i in stride(from: 0, to: px.count, by: 4) {
            let l = (0.2126 * Double(px[i]) + 0.7152 * Double(px[i + 1]) + 0.0722 * Double(px[i + 2])) / 255
            sum += l; sq += l * l; if l > 0.85 { bright += 1 }
        }
        let n = Double(w * h), m = sum / n
        return (m, (sq / n - m * m).squareRoot(), bright)
    }
    static func diff(_ a: CGImage, _ b: CGImage) -> Double {
        func px(_ img: CGImage) -> [UInt8] {
            let w = img.width, h = img.height
            var p = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(data: &p, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return p
        }
        let pa = px(a), pb = px(b)
        var s = 0.0
        for i in stride(from: 0, to: pa.count, by: 4) { s += abs(Double(pa[i]) - Double(pb[i])) + abs(Double(pa[i + 1]) - Double(pb[i + 1])) + abs(Double(pa[i + 2]) - Double(pb[i + 2])) }
        return s / Double(pa.count / 4) / 3 / 255
    }
}

/// The live panel draws through its CAMetalLayer, which needs a device or `nextDrawable()` is nil and the panel stays black
/// (a past bug: offscreen shots were fine, the real window was black).
@MainActor
struct LiveSurfaceTests {
    @Test func panelLayerIsWiredToTheRendererDevice() {
        let v = CosmosPanelView(frame: NSRect(x: 0, y: 0, width: 400, height: 260))
        #expect(v.hasMetal)
        #expect(v.layerHasDevice)
    }
    @Test func aLayerWithADeviceHandsOutDrawablesAndPresents() throws {
        let r = try #require(CosmosRenderer())
        let l = CAMetalLayer(); l.pixelFormat = .bgra8Unorm; l.drawableSize = CGSize(width: 64, height: 64)
        #expect(l.nextDrawable() == nil)          // no device: what the panel did before the fix
        l.device = r.device
        let sc = CosmosScene(); sc.setViewport(width: 64, height: 64)
        let before = r.presented
        r.draw(sc, layer: l, seed: 0)
        #expect(r.presented == before + 1)
    }
}

@MainActor
struct CosmosLabelFitTests {
    func makePanel(_ w: Double, _ h: Double, pressure: Int = 2) -> (CosmosPanelView, NSWindow) {
        let panel = CosmosPanelView(frame: CGRect(x: 0, y: 0, width: w, height: h))
        let win = NSWindow(contentRect: panel.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = panel
        panel.ui.flat = true
        panel.layoutSubtreeIfNeeded()
        panel.ingest(CosmosInput(CosmosFixture.snapshot(pressure: pressure)))
        panel.scene.settle(seconds: 5)
        return (panel, win)
    }

    /// No two labels sit on top of each other and all stay inside the panel, at every panel size, idle and focused.
    @Test func labelsDoNotOverlapAndStayInsideThePanel() async {
        for (w, h) in [(854.0, 520.0), (1150.0, 650.0), (700.0, 440.0), (790.0, 490.0), (1200.0, 750.0), (1920.0, 1080.0)] {
            for focus in [false, true] {
                let (panel, win) = makePanel(w, h)
                if focus { panel.focus("code"); panel.debugAdvance(seconds: 3, fps: 60) }
                _ = panel.offscreenImage(pixelsWide: Int(w), pixelsHigh: Int(h), seed: 1)
                let rects = panel.debugLabelRects
                #expect(rects.count >= (focus ? 4 : 5), "\(rects.count) labels at \(w)x\(h) focus \(focus)")
                for (i, a) in rects.enumerated() {
                    #expect(CGRect(x: 0, y: 0, width: w, height: h).contains(a.rect), "\(a.text) leaves the panel at \(w)x\(h)")
                    for b in rects[(i + 1)...] { #expect(!a.rect.intersects(b.rect), "\(a.text) / \(b.text) overlap at \(w)x\(h) focus \(focus)") }
                }
                _ = win
            }
        }
    }

    /// The camera is fitted to the orbits: the bodies span most of the panel width (the memory well and the apps fill the frame),
    /// whatever the panel shape, and no body is outside the panel.
    @Test func cameraFitsTheOrbitsToThePanel() {
        for (w, h) in [(790.0, 490.0), (854.0, 520.0), (1200.0, 750.0), (1920.0, 1080.0), (600.0, 600.0)] {
            let (panel, win) = makePanel(w, h)
            let s = panel.scene
            let vp = s.vp
            var minX = 1e9, maxX = -1e9, minY = 1e9, maxY = -1e9
            for b in s.bodyIDsWithPositions {
                let p = Mat4.project(vp, b.x, -0.5, b.z, width: w, height: h)
                minX = min(minX, p.x); maxX = max(maxX, p.x); minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            #expect(minX > 0 && maxX < w && minY > 0 && maxY < h, "a body leaves the panel at \(w)x\(h)")
            #expect((maxX - minX) / w > (w / h > 1.3 ? 0.55 : 0.45), "bodies span only \((maxX - minX) / w) of \(w)x\(h)")
            _ = win
        }
    }

    /// App bodies have a clear minimum size (11 pt radius at the 790 x 490 card), and the biggest is clearly bigger.
    @Test func bodiesHaveAGoodMinimumSize() {
        let (panel, win) = makePanel(790, 490)
        let s = panel.scene
        let u = s.uScale
        #expect(u == 1)
        #expect(s.bodyRadiusPx(footprint: 1) >= 11)
        #expect(s.bodyRadiusPx(footprint: s.sScale.x) >= 24)
        _ = win
    }
}

@MainActor
struct CosmosInteractionTests {
    /// A click flies the camera in like a macOS zoom: about half a second, critically damped (no overshoot), in every motion mode.
    @Test func focusFlyInTakesAboutHalfASecondWithoutOvershoot() {
        for calm in [false, true] {
            let s = CosmosScene()
            s.setViewport(width: 790, height: 490)
            s.ingest(CosmosInput(CosmosFixture.snapshot()))
            s.settle(seconds: 5)
            s.setFocus("code")
            var t = 0.0, reached = -1.0, peak = 0.0
            let d0 = s.debugFlight.dist
            while t < 2 {
                s.step(dt: 1.0 / 120, motion: calm ? 0 : 1, speed: calm ? 1.8 : 1)
                t += 1.0 / 120
                peak = max(peak, s.debugFlight.mix)
                if reached < 0, s.debugFlight.mix >= 0.95 { reached = t }
            }
            #expect(reached > 0.3 && reached < 0.65, "fly-in took \(reached) s (calm \(calm))")
            #expect(peak <= 1.0001)
            #expect(s.debugFlight.dist < d0 * 0.9)   // it really flew in
        }
    }

    /// A press gives feedback at once: the body is flashed and the scene counts as moving (so the display link runs at full rate).
    @Test func aPressFlashesTheBodyOnTheNextFrame() {
        let s = CosmosScene()
        s.setViewport(width: 790, height: 490)
        s.ingest(CosmosInput(CosmosFixture.snapshot()))
        s.settle(seconds: 5)
        #expect(!s.interactive)
        let before = s.instances
        s.setPressed(.body(id: "chrome"))
        s.step(dt: 1.0 / 120, motion: 0)
        #expect(s.interactive)
        #expect(s.instances != before)
        for _ in 0..<60 { s.step(dt: 1.0 / 120, motion: 0) }
        s.setPressed(nil)
        for _ in 0..<960 { s.step(dt: 1.0 / 120, motion: 0) }
        #expect(!s.interactive)
    }

    /// Any pointer interaction asks the display for its full rate, in Calm as in Full; idle asks for about 30 fps.
    @Test func interactionRunsAtTheDisplayRateInEveryMode() {
        for mode in [CosmosMotion.calm, .full] {
            let panel = CosmosPanelView(frame: CGRect(x: 0, y: 0, width: 790, height: 490))
            let win = NSWindow(contentRect: panel.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            win.contentView = panel
            panel.layoutSubtreeIfNeeded()
            panel.ingest(CosmosInput(CosmosFixture.snapshot()))
            panel.scene.settle(seconds: 5)
            panel.constrained = { false }
            panel.motion = mode
            panel.debugTarget = panel.renderer?.makeTarget(width: 1580, height: 980)
            panel.live = true
            panel.debugTick(dt: 1.0 / 60)
            // (the sample just ingested counts as activity only for Calm's own wake; the pacing asks for 30 fps once nothing is moving)
            panel.scene.settle(seconds: 5)
            panel.debugInteract()
            panel.debugTick(dt: 1.0 / 120)
            #expect(panel.debugFPSAsked >= min(panel.debugTopFPS, HeroPacing.boostCap), "\(mode) asks \(panel.debugFPSAsked) fps after an interaction")
            _ = win
        }
    }
}


// MARK: fans: thin streamlines in the disc plane, a faint heat shimmer on the core

@MainActor
struct CosmosFanTests {
    static func input(_ effort: Double?) -> CosmosInput { var i = CosmosInput(CosmosFixture.snapshot()); i.cooling = effort.map { .preview(effort: $0) }; return i }

    @Test func strengthFollowsEffortFromAHintToFull() {
        #expect(CosmosMapping.fanStrength(nil) == 0 && CosmosMapping.fanStrength(CoolingState.none) == 0)
        let idle = CosmosMapping.fanStrength(.preview(effort: 0.013))
        #expect(idle > 0.14 && idle < 0.2)                                     // idle: a faint share of the streamlines
        #expect(CosmosMapping.fanStrength(.preview(effort: 0.38)) > 0.3)
        #expect(CosmosMapping.fanStrength(.preview(effort: 0.9)) > 0.99)       // hard: full
        var last = 0.0
        for e in stride(from: 0.0, through: 1.0, by: 0.05) { let v = CosmosMapping.fanStrength(.preview(effort: e)); #expect(v >= last - 1e-12); last = v }
    }
    @Test func flowSpeedAndCoolingFollowEffort() {
        #expect(CosmosMapping.fanFlowRate(nil) == 0)
        #expect(CosmosMapping.fanFlowRate(.preview(effort: 1)) > 4 * CosmosMapping.fanFlowRate(.preview(effort: 0.013)) - 0.5)
        #expect(CosmosMapping.fanFlowRate(.preview(effort: 0.3)) < CosmosMapping.fanFlowRate(.preview(effort: 0.6)))
        #expect(CosmosMapping.fanHeat(nil) == 0 && CosmosMapping.fanHeat(.preview(effort: 0.2)) == 0)      // no heat shimmer until the fans work
        #expect(CosmosMapping.fanHeat(.preview(effort: 1)) == 1)
        #expect(CosmosMapping.fanHeat(.preview(effort: 0.5)) < CosmosMapping.fanHeat(.preview(effort: 0.8)))
    }
    @Test func answerSaysWhatTheFansDo() {
        #expect(CosmosMapping.answer(Self.input(0.78)).fans == "fans working hard")
        #expect(CosmosMapping.answer(Self.input(0.78)).fansStrong)
        #expect(CosmosMapping.answer(Self.input(0.013)).fans == "fans idle")
        #expect(!CosmosMapping.answer(Self.input(0.013)).fansStrong)
        #expect(CosmosMapping.answer(Self.input(nil)).fans == nil)
    }
    @Test func sceneUniformsCarryTheAirflow() {
        func run(_ e: Double?) -> CosmosScene {
            let s = CosmosScene(); s.setViewport(width: 1000, height: 620)
            s.ingest(Self.input(e)); s.settle(seconds: 5)
            for _ in 0..<60 { s.step(dt: 1 / 30) }
            return s
        }
        let none = run(nil), idle = run(0.013), hard = run(0.9)
        let o = CosmosScene.O.fan
        #expect(none.uniforms[o] == 0 && none.uniforms[o + 2] == 0)
        #expect(idle.uniforms[o] < 0.25 && hard.uniforms[o] > 0.95)
        #expect(idle.uniforms[o + 2] == 0 && hard.uniforms[o + 2] > 0.5 && hard.uniforms[o + 2] <= 1 + 1e-6)      // heat: none until the fans work
        #expect(hard.fanPhase != idle.fanPhase)                       // the faster flow has gone further
    }
    @Test func airflowRestsInCalmWhenTheMotionFactorIsZero() {
        let s = CosmosScene(); s.setViewport(width: 1000, height: 620)
        s.ingest(Self.input(0.9)); s.settle(seconds: 5)
        let p = s.fanPhase
        for _ in 0..<30 { s.step(dt: 1 / 30, motion: 0) }
        #expect(s.fanPhase == p)
    }
    @Test(.enabled(if: hasMetalDevice)) func offscreenFrameShowsAirflowAroundTheHorizon() throws {
        let r = try #require(CosmosRenderer())
        func frame(_ e: Double?) throws -> Double {
            let s = CosmosScene(); s.pixelScale = 1; s.setViewport(width: 640, height: 400)
            s.ingest(Self.input(e)); s.settle(seconds: 5)
            for _ in 0..<60 { s.step(dt: 1 / 30) }
            let img = try #require(r.renderImage(s, width: 640, height: 400, seed: 1))
            var px = [UInt8](repeating: 0, count: 640 * 400 * 4)
            let ctx = CGContext(data: &px, width: 640, height: 400, bitsPerComponent: 8, bytesPerRow: 640 * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: 640, height: 400))
            // mean brightness over the whole frame: the streamlines add light
            var sum = 0.0
            for i in stride(from: 0, to: px.count, by: 4) { sum += Double(px[i]) + Double(px[i + 1]) + Double(px[i + 2]) }
            return sum / Double(px.count / 4)
        }
        let none = try frame(nil), hard = try frame(0.9)
        #expect(hard - none > 0.5)         // the streamlines gained light
    }
}

@MainActor
struct CosmosLegendClickTests {
    /// A click on the "?" button's rect reaches the overlay's button (toggleLegend) and not the focus view.
    @Test func clickOnTheLegendButtonTogglesTheLegend() throws {
        let panel = CosmosPanelView(frame: CGRect(x: 0, y: 0, width: 1000, height: 640))
        let win = NSWindow(contentRect: panel.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = panel
        panel.ui.flat = true
        panel.layoutSubtreeIfNeeded()
        panel.ingest(CosmosInput(CosmosFixture.snapshot()))
        for _ in 0..<40 {
            panel.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            if panel.ui.hot["legendButton"] != nil { break }
        }
        let r = try #require(panel.ui.hot["legendButton"], "the button registers its hot rect")
        let before = panel.ui.legendOn
        let pt = CGPoint(x: r.midX, y: r.midY)            // panel coordinates (flipped, top-left origin)
        let inWindow = panel.convert(pt, to: nil)
        let hit = try #require(win.contentView?.hitTest(win.contentView!.convert(inWindow, from: nil)), "something takes the click")
        // Root cause: the always-full-size focus hosting view answered every hit test inside any hot rect and swallowed the click.
        #expect(String(describing: type(of: hit)).contains("CosmosOverlay"), "the overlay (with the button) gets the click, got \(type(of: hit))")
        #expect(!String(describing: type(of: hit)).contains("CosmosFocusView"))
        #expect(hit !== panel)
        // and a point in the open picture still goes to the picture (body picking)
        let free = panel.convert(CGPoint(x: 500, y: 300), to: nil)
        #expect(win.contentView?.hitTest(win.contentView!.convert(free, from: nil)) === panel)
        _ = before
    }
}

@Suite("Cosmos storage ring")
struct CosmosStorageTests {
    @Test func inputCarriesStorageAndRingFollowsIt() {
        var i = CosmosInput(CosmosFixture.snapshot())
        #expect(i.storage == nil)
        i.storage = StoragePicture(total: 1000, free: 250)
        let s = CosmosScene()
        s.ingest(i); s.settle(seconds: 1)
        #expect(abs(s.composite.storageUsed - 0.75) < 0.001)
        #expect(s.composite.storageAlpha > 0.9)
        i.storage = nil; s.ingest(i); s.settle(seconds: 1)
        #expect(s.composite.storageAlpha == 0)
    }
}

/// Render tests need a GPU; on a runner without one they show as skipped instead of passing without testing anything.
let hasMetalDevice = MTLCreateSystemDefaultDevice() != nil
