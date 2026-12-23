import AppKit
import Foundation
import QuartzCore
import Testing
import LucidCore
import LucidCosmos
import LucidInsight
@testable import LucidVitals

// Pure parts (data -> lane mapping, history, layout, the simulation) and an offscreen Metal render. No window is shown:
// Metal draws into a texture, and the one NSView used lives in a window that is never ordered front.

struct VitalsMappingTests {
    @Test func beatHeightFollowsCpuAndIsClamped() {
        #expect(VitalsMapping.amplitude(cores: 0) == 0)
        #expect(VitalsMapping.amplitude(cores: 0.5) < VitalsMapping.amplitude(cores: 1.5))
        #expect(abs(VitalsMapping.amplitude(cores: 2.2) - 1) < 1e-9)
        #expect(VitalsMapping.amplitude(cores: 40) <= 1.2.squareRoot() + 1e-9)
        #expect(VitalsMapping.fireRate(cores: 0) == 0.1)
    }
    @Test func lanesAreTheFiveBusiestAppsThenOther() {
        var k = VitalsLaneKeeper()
        let s = VitalsFixture.snapshot()
        let i = VitalsInput(s, keeper: &k, history: VitalsHistory())
        #expect(i.lanes.count == 6)
        #expect(i.lanes.last?.id == "other" && i.lanes.last?.appID == nil)
        #expect(i.lanes.first?.name == "Code")
        #expect(i.lanes.dropLast().allSatisfy { $0.appID != nil })
        // every process maps to exactly one lane, and the cores add up to the whole
        #expect(i.laneOfProcess.count == s.groups.reduce(0) { $0 + $1.processes.count })
        let total = i.lanes.reduce(0) { $0 + $1.cores }
        #expect(abs(total - s.groups.reduce(0) { $0 + ($1.cpuCores ?? 0) }) < 1e-9)
        #expect(i.lanes.reduce(0) { $0 + $1.processCount } == s.processCount)
    }
    @Test func laneKeeperKeepsALaneWhileTheAppStaysBusyEnough() {
        var k = VitalsLaneKeeper()
        var s = VitalsFixture.snapshot()
        let first = k.choose(s.groups)
        // swap the CPU of the 1st and 2nd lane: the order of lanes must not change
        let a = s.groups.firstIndex { $0.id == first[0] }!, b = s.groups.firstIndex { $0.id == first[1] }!
        let ca = s.groups[a].cpuCores
        s.groups[a].cpuCores = s.groups[b].cpuCores; s.groups[b].cpuCores = ca
        #expect(k.choose(s.groups) == first)
        // an app that falls out of the top eight is replaced by the busiest one not shown
        s.groups[a].cpuCores = 0; s.groups.indices.filter { $0 != a }.forEach { s.groups[$0].cpuCores = ($0 == 3 ? 3 : 0.5) }
        let next = k.choose(s.groups)
        #expect(!next.contains(first[0]) || next.count == 5)
        #expect(Set(next).count == next.count)
    }
    @Test func otherLaneHistorySumsAlignedAtTheNewestEnd() {
        #expect(VitalsMapping.addAligned([1, 2, 3], [10, 20]) == [1, 12, 23])
        #expect(VitalsMapping.addAligned([], []) == [])
    }
    @Test func historyValueReadsSecondsAgo() {
        let h: [Float] = [0, 1, 2, 3, 4]
        #expect(VitalsMapping.value(h, secondsAgo: 0) == 4)
        #expect(VitalsMapping.value(h, secondsAgo: 1.5) == 2.5)
        #expect(VitalsMapping.value(h, secondsAgo: 99) == 0)
        #expect(VitalsMapping.value([], secondsAgo: 1) == nil)
    }
    @Test func ringValuesAreRealOrNil() {
        var k = VitalsLaneKeeper()
        var i = VitalsInput(VitalsFixture.snapshot(), keeper: &k, history: VitalsFixture.history())
        let rv = VitalsMapping.ringValues(i)
        #expect(abs(rv[0]! - (i.coresUsed! / 18)) < 1e-9)
        #expect(abs(rv[1]! - Double(i.memUsed!) / Double(i.memTotal)) < 1e-9)
        #expect(rv[2] == nil)   // the fixture has no GPU reading: the ring is nil, not zero
        i.gpu = GPUState.preview(busy: 80, apps: [GPUApp(id: "code", name: "Code", percent: 51)])
        #expect(abs(VitalsMapping.ringValues(i)[2]! - 0.8) < 1e-9)
        let ga = VitalsMapping.answer(i)
        #expect(ga.gpuPercent == 80 && ga.gpuApp == "Code" && ga.gpuLeads == (80 > Double(ga.cpuPercent ?? 0)))
        i.gpu = GPUState.preview(busy: 10)
        #expect(VitalsMapping.answer(i).gpuPercent == nil)   // a quiet GPU stays out of the headline
        #expect(rv[3]! > 0 && rv[3]! <= 1)
        i.coresUsed = nil; i.netIn = nil; i.netOut = nil; i.memUsed = nil
        let nv = VitalsMapping.ringValues(i)
        #expect(nv[0] == nil && nv[1] == nil && nv[3] == nil)
        #expect(VitalsMapping.answer(i).cpuPercent == nil && VitalsMapping.answer(i).memPercent == nil)
    }
    @Test func answerNamesTheBusiestApp() {
        var k = VitalsLaneKeeper()
        let i = VitalsInput(VitalsFixture.snapshot(), keeper: &k, history: VitalsHistory())
        let a = VitalsMapping.answer(i)
        #expect(a.topName == "Code" && a.topShare == "9" && a.pressure == "warning")
        #expect(a.cpuPercent == Int((i.coresUsed! / 18 * 100).rounded()))
    }
}

struct VitalsHistoryTests {
    @Test func keepsTheLastMinuteAndMarksUnreadable() {
        var h = VitalsHistory()
        for k in 0..<45 { h.push(VitalsFixture.snapshot(t: Double(k) * 2)) }
        #expect(h.cpu.count == VitalsHistory.capacity && h.net.count == VitalsHistory.capacity)
        var s = VitalsFixture.snapshot()
        s.system.cpuCoresUsed = nil
        for i in s.groups.indices { s.groups[i].netInBytesPerSec = nil; s.groups[i].netOutBytesPerSec = nil }
        h.push(s)
        #expect(h.cpu.last!.isNaN && h.net.last!.isNaN && !h.memory.last!.isNaN)
        #expect(VitalsMapping.range(h.cpu) != nil)
        #expect(VitalsMapping.range([.nan]) == nil)
    }
}

struct VitalsSpringTests {
    @Test func theReusedSpringSettlesWithoutOvershoot() {
        var s = Spring(0)
        var peak = 0.0
        for _ in 0..<300 { peak = max(peak, s.step(to: 1, omega: 8, dt: 1.0 / 60)) }
        #expect(peak <= 1.0001 && s.isSettled(at: 1))
    }
    @Test func sceneSpringsSettleAfterASample() {
        let s = VitalsScene()
        var k = VitalsLaneKeeper()
        s.ingest(VitalsInput(VitalsFixture.snapshot(), keeper: &k, history: VitalsFixture.history()))
        for _ in 0..<120 { s.step(dt: 1.0 / 30, motion: 0) }
        #expect(s.settled)
        s.ingest(VitalsInput(VitalsFixture.snapshot(t: 400), keeper: &k, history: VitalsFixture.history(upTo: 400)))
        #expect(!s.settled)                                   // the sparklines slide in, the rings move
        for _ in 0..<200 { s.step(dt: 1.0 / 30, motion: 0) }
        #expect(s.settled)
    }
}

struct VitalsLayoutTests {
    @Test func fitsAnyPanelInsideItself() {
        for (w, h) in [(1280.0, 720.0), (940, 560), (1600, 700), (800, 900), (2000, 1000)] {
            var l = VitalsLayout(); l.fit(width: w, height: h)
            #expect(l.wd >= 1120 && l.wd <= 1560)
            #expect(l.wd * l.k <= w + 0.001 && VitalsLayout.hd * l.k <= h + 0.001)
            #expect(l.ox >= -0.001 && l.oy >= -0.001)
            #expect(l.laneX1 > VitalsLayout.laneX0 + 400)
        }
    }
    @Test func theDesignWidthOfTheReferenceIsKept() {
        var l = VitalsLayout(); l.fit(width: 1280, height: 720)
        #expect(l.wd == 1280 && l.k == 1 && l.cardX == 936 && l.laneX1 == 900)
    }
}

@MainActor
struct VitalsSceneTests {
    func scene(_ w: Double = 1280, _ h: Double = 720) -> (VitalsScene, VitalsInput) {
        let s = VitalsScene(); s.pixelScale = 1; s.setViewport(width: w, height: h)
        var k = VitalsLaneKeeper()
        let i = VitalsInput(VitalsFixture.snapshot(), keeper: &k, history: VitalsFixture.history())
        s.ingest(i)
        return (s, i)
    }
    @Test func tissueIsReduced() {
        let (s, _) = scene()
        #expect(s.neuronCount < 500 && s.neuronCount > 200)
    }
    @Test func traceIsReplayedFromTheLanesOwnHistory() {
        // the newest columns of a lane carry its current beat height; a lane with no CPU in its history is flat
        let s = VitalsScene(); s.pixelScale = 1; s.setViewport(width: 1280, height: 720)
        var k = VitalsLaneKeeper()
        var snap = VitalsFixture.snapshot()
        let busy = snap.groups.firstIndex { $0.id == "code" }!
        snap.groups[busy].cpuHistory = [Float](repeating: 2.0, count: 60)
        let idle = snap.groups.firstIndex { $0.id == "chrome" }!
        snap.groups[idle].cpuHistory = [Float](repeating: 0, count: 60)   // busy now, but its own last minute was silent
        s.ingest(VitalsInput(snap, keeper: &k, history: VitalsHistory()))
        func peak(_ l: Int) -> Float { s.ribbon[(l * VitalsScene.nc)..<((l + 1) * VitalsScene.nc)].max() ?? 0 }
        let li = s.input.lanes.firstIndex { $0.id == "code" }!, ci = s.input.lanes.firstIndex { $0.id == "chrome" }!
        #expect(peak(li) > 0.5)
        #expect(peak(ci) < 0.05)
    }
    @Test func cascadeRunsFromTheLaneThroughTheTissueToAllFourRings() {
        let (s, i) = scene()
        let pid = i.lanes[0].procs[0].id
        s.spike(processID: pid)
        #expect(s.cascadeCount == 1)
        let c = s.casc[0]
        #expect(c.l == 0 && c.branches.count == 4)
        for b in c.branches { #expect(b.chainN >= 3 && b.path.count >= 15) }             // a real path of neurons, not a straight line
        #expect(c.branches[0].path.last == s.ringWorld(0) && c.branches[3].path.last == s.ringWorld(3))
        #expect(c.branches[0].str > c.branches[1].str)
    }
    @Test func atMostTwoCascadesRunAtOnce() {
        let (s, i) = scene()
        let pid = i.lanes[1].procs[0].id
        for _ in 0..<5 { s.spike(processID: pid) }
        #expect(s.cascadeCount == 2)
        s.spike(processID: "nope-1")                                                       // unknown process: nothing starts
        #expect(s.cascadeCount == 2)
    }
    @Test func aCascadeEndsAndPulsesTheRingsOnArrival() {
        let (s, i) = scene()
        s.spike(processID: i.lanes[0].procs[0].id)
        var peak = 0.0
        for _ in 0..<(30 * 6) { s.step(dt: 1.0 / 30); peak = max(peak, s.pulseS[0].x) }
        #expect(peak > 0.3)
        #expect(s.cascadeCount == 0)
    }
    @Test func hoverFocusAndPickFindTheLaneUnderThePointer() {
        let (s, _) = scene()
        for _ in 0..<30 { s.step(dt: 1.0 / 30) }
        for l in 0..<6 {
            let g = s.laneGeom(l)
            let p = s.project(s.vp, g.ox + g.len * 0.5, g.oy, g.oz)
            #expect(s.pick(x: p.x, y: p.y) == l)
        }
        #expect(s.pick(x: 5, y: 5) == nil)
        s.setFocus(2)
        for _ in 0..<150 { s.step(dt: 1.0 / 30) }
        #expect(s.lanes[2].foc.x > 0.99 && s.lanes[0].dim.x < 0.2)
        let g = s.laneGeom(2)
        let p = s.project(s.vp, g.ox + g.len * 0.5, g.oy, g.oz)
        #expect(s.pick(x: p.x, y: p.y) == 2)
        s.setFocus(nil)
        for _ in 0..<150 { s.step(dt: 1.0 / 30) }
        #expect(s.lanes[2].foc.x < 0.01 && s.lanes[0].dim.x > 0.99)
    }
    @Test func buildStaysInsideItsBuffers() {
        let (s, i) = scene()
        s.spike(processID: i.lanes[0].procs[0].id); s.spike(processID: i.lanes[3].procs[0].id)
        for _ in 0..<45 { s.step(dt: 1.0 / 30) }
        s.build(time: 1)
        #expect(s.polyCount > 100 && s.polyCount <= VitalsScene.maxSeg)
        #expect(s.spriteCount > 12 && s.spriteCount <= VitalsScene.maxSpr)
        #expect(s.ribDraws.count == 6 && s.ringDraws.count == 4)
        #expect(s.uniforms.allSatisfy { $0.isFinite } && s.poly.allSatisfy { $0.isFinite })
    }
    @Test func cardsAndLabelsSitWhereTheRingsAre() {
        let (s, _) = scene()
        // at rest the card origin is the design position (the camera compensation keeps the text plane still)
        for r in 0..<4 {
            let o = s.cardOrigin(r)
            #expect(abs(o.x - s.layout.cardX) < 14 && abs(o.y - VitalsLayout.cardY[r]) < 14)
        }
        let a = s.labelAnchor(0, focused: false, isFocusedLane: false)
        #expect(a.x < VitalsLayout.laneX0 && a.y > 150 && a.y < 300)
    }
}

@MainActor
struct VitalsRenderTests {
    func render(_ r: VitalsRenderer, _ s: VitalsScene, _ w: Int = 640, _ h: Int = 360) -> CGImage? {
        s.pixelScale = 1; s.setViewport(width: Double(w), height: Double(h))
        return r.renderImage(s, width: w, height: h, time: 1)
    }
    func ingested() -> VitalsScene {
        let s = VitalsScene()
        var k = VitalsLaneKeeper()
        s.ingest(VitalsInput(VitalsFixture.snapshot(), keeper: &k, history: VitalsFixture.history()))
        s.setViewport(width: 640, height: 360)
        return s
    }
    @Test func oneFrameDrawsToATextureAndIsNotEmpty() throws {
        let r = try #require(VitalsRenderer())
        let s = ingested()
        let img = try #require(render(r, s))
        #expect(img.width == 640 && img.height == 360)
        let st = RenderTests.stats(img)
        #expect(st.mean > 0.02 && st.mean < 0.4)           // lit, but low glow
        #expect(st.stdev > 0.03)                           // structure, not a flat fill
        #expect(st.bright > 5)                             // traces, rings and heads
    }
    @Test func glowStaysLow() throws {
        // low glow by design: very little of the frame may be near white
        let r = try #require(VitalsRenderer())
        let img = try #require(render(r, ingested(), 960, 540))
        let st = RenderTests.stats(img)
        #expect(Double(st.bright) / Double(960 * 540) < 0.01)
    }
    @Test func aCascadeChangesTheFrame() throws {
        let r = try #require(VitalsRenderer())
        let s = ingested()
        for _ in 0..<30 { s.step(dt: 1.0 / 30) }
        let before = try #require(render(r, s))
        s.spike(processID: s.input.lanes[0].procs[0].id)
        for _ in 0..<24 { s.step(dt: 1.0 / 30) }
        let during = try #require(render(r, s))
        #expect(RenderTests.diff(before, during) > 0.004)
    }
    @Test func isolatingALaneChangesTheFrame() throws {
        let r = try #require(VitalsRenderer())
        let s = ingested()
        let a = try #require(render(r, s))
        s.setFocus(1); s.settle(seconds: 4)
        let b = try #require(render(r, s))
        #expect(RenderTests.diff(a, b) > 0.01)
    }
    @Test func lanesWithMoreCpuDrawTallerBeats() throws {
        // beat height is the data: the same frame with the busiest app idle must be dimmer on its lane
        let r = try #require(VitalsRenderer())
        let hot = ingested()
        let s = VitalsScene()
        var k = VitalsLaneKeeper()
        var snap = VitalsFixture.snapshot()
        for i in snap.groups.indices { snap.groups[i].cpuCores = 0; snap.groups[i].cpuHistory = [Float](repeating: 0, count: 60) }
        s.ingest(VitalsInput(snap, keeper: &k, history: VitalsFixture.history()))
        s.setViewport(width: 640, height: 360)
        let a = try #require(render(r, hot)), b = try #require(render(r, s))
        #expect(RenderTests.stats(a).mean > RenderTests.stats(b).mean)
    }
    @Test func panelHasWordsFromTheRealNumbers() async throws {
        let panel = VitalsPanelView(frame: CGRect(x: 0, y: 0, width: 900, height: 560))
        let win = NSWindow(contentRect: panel.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = panel
        panel.ingest(VitalsFixture.snapshot(), history: VitalsFixture.history())
        #expect(panel.ui.answerText.hasPrefix("CPU 33% busy \u{00B7} Code is using 9% of the Mac"))
        #expect(panel.ui.answerText.contains("Memory 82% used"))
        #expect(panel.ui.labels.count == 6 && panel.ui.cards.count == 4)
        #expect(panel.ui.cards[1].badge == "warning" && panel.ui.cards[1].big == "82")
        panel.debugHover(0, at: CGPoint(x: 300, y: 300))
        #expect(panel.ui.tip?.title == "Code")
        #expect(panel.ui.tip?.big.contains("1.6") == true || panel.ui.tip?.big.contains("1.56") == true)
        panel.focus(1)
        #expect(panel.ui.focus?.name == "Google Chrome" && panel.ui.focus?.rows.count == 6)
        panel.focus(nil)
        #expect(panel.ui.focus == nil)
        #expect(panel.framesDrawn == 0 && !panel.isRunning)            // nothing is drawn while the page is not shown
        win.contentView = nil
    }
    @Test func clickingALaneNameSelectsTheApp() async throws {
        let panel = VitalsPanelView(frame: CGRect(x: 0, y: 0, width: 900, height: 560))
        var picked: [String] = []
        panel.onSelectApp = { picked.append($0) }
        panel.ingest(VitalsFixture.snapshot(), history: VitalsFixture.history())
        panel.ui.onSelectApp(panel.ui.labels[0].appID!)
        #expect(picked == ["code"])
        #expect(panel.ui.labels.last?.appID == nil)                    // "Other processes" is not one app
    }
    @Test func escapeLeavesTheIsolatedLane() async throws {
        let panel = VitalsPanelView(frame: CGRect(x: 0, y: 0, width: 900, height: 560))
        panel.ingest(VitalsFixture.snapshot(), history: VitalsFixture.history())
        panel.focus(2)
        #expect(panel.focus == 2)
        panel.cancelOperation(nil)
        #expect(panel.focus == nil)
    }
    @Test func motionRulesMatchTheCosmos() {
        #expect(VitalsPanelView.calmFactor(since: 0.05) == 1 && VitalsPanelView.calmFactor(since: 1.0) == 0)
        #expect(VitalsPanelView.calmFactor(since: 0.5) > 0 && VitalsPanelView.calmFactor(since: 0.5) < 1)
        let p = VitalsPanelView(frame: CGRect(x: 0, y: 0, width: 900, height: 560))
        #expect(p.motion == .calm && !p.live)
    }
}

/// The live panel draws through its CAMetalLayer, which needs a device or `nextDrawable()` is nil and the panel stays black
/// (a past bug: offscreen shots were fine, the real window was black).
@MainActor
struct VitalsLiveSurfaceTests {
    @Test func panelLayerIsWiredToTheRendererDevice() {
        let v = VitalsPanelView(frame: NSRect(x: 0, y: 0, width: 400, height: 260))
        #expect(v.hasMetal)
        #expect(v.layerHasDevice)
    }
    @Test func aLayerWithADeviceHandsOutDrawablesAndPresents() throws {
        let r = try #require(VitalsRenderer())
        let l = CAMetalLayer(); l.pixelFormat = .bgra8Unorm; l.drawableSize = CGSize(width: 64, height: 64)
        #expect(l.nextDrawable() == nil)          // no device: what the panel did before the fix
        l.device = r.device
        let sc = VitalsScene(); sc.pixelScale = 1; sc.setViewport(width: 64, height: 64)
        let before = r.presented
        r.draw(sc, layer: l, time: 0)
        #expect(r.presented == before + 1)
    }
}

/// The cosmos' image statistics, copied so the two test targets stay independent.
enum RenderTests {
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


// MARK: fans: the cooling strip under the vital cards

@MainActor
struct VitalsFanTests {
    static func scene(_ effort: Double?) -> VitalsScene {
        let s = VitalsScene(); s.pixelScale = 1; s.setViewport(width: 1280, height: 720)
        var k = VitalsLaneKeeper()
        var i = VitalsInput(VitalsFixture.snapshot(), keeper: &k, history: VitalsFixture.history(fanEffort: effort))
        i.cooling = effort.map { .preview(effort: $0) }
        s.ingest(i)
        s.prime()
        for _ in 0..<90 { s.step(dt: 1.0 / 30) }
        return s
    }
    @Test func gainFollowsEffort() {
        #expect(VitalsMapping.fanGain(nil) == 0 && VitalsMapping.fanGain(CoolingState.none) == 0)
        let idle = VitalsMapping.fanGain(.preview(effort: 0.013)), hard = VitalsMapping.fanGain(.preview(effort: 0.78))
        #expect(idle > 0.29 && idle < 0.36 && hard > 0.97)
        #expect(VitalsMapping.fanGain(.preview(effort: 0.3)) < VitalsMapping.fanGain(.preview(effort: 0.5)))
    }
    @Test func ringIsEffortPerFanAndColourIsCoolUntilTheTop() {
        let c = CoolingState.preview(effort: 0.6)
        #expect(VitalsMapping.fanCount(c) == 2 && VitalsMapping.fanCount(nil) == 0)
        let r0 = try! #require(VitalsMapping.fanRotor(c, 0)), r1 = try! #require(VitalsMapping.fanRotor(c, 1))
        #expect(abs(r0.effort - 0.6) < 1e-9 && r1.effort < r0.effort)       // each fan has its own ring
        #expect(abs(r0.ratio - c.ratioOfMax) < 1e-9 && VitalsMapping.fanRotor(c, 2) == nil)
        #expect(abs(VitalsMapping.fanIdleRatio(c) - 2317.0 / 7826.0) < 1e-9)
        #expect(VitalsMapping.fanSub(.preview(effort: 0.31)).hasPrefix("Fans working") && VitalsMapping.fanSub(.preview(effort: 0.31)).hasSuffix("% of max"))
        #expect(VitalsMapping.fanRange([0.5], top: 7826) == "" && VitalsMapping.fanRange([0.4, 0.8], top: 7826) == "3.1k\u{2013}6.3k rpm")
        let cool = VitalsMapping.fanColor(.preview(effort: 0.4)), hot = VitalsMapping.fanColor(.preview(effort: 1))
        #expect(cool.z > cool.x && hot.x > hot.z)
    }
    @Test func historyKeepsTheShareOfTheTopSpeedAndIsEmptyWithoutFans() {
        var h = VitalsHistory()
        var s = VitalsFixture.snapshot()
        s.system.fans = [Fan(index: 0, actual: 3000, min: 2317, max: 7826), Fan(index: 1, actual: 4000, min: 2317, max: 7826)]
        h.push(s)
        #expect(h.fan.count == 1 && abs(h.fan[0] - 4000.0 / 7826.0) < 1e-9)       // the busiest fan
        #expect(h.series(4) == h.fan)
        s.system.fans = []
        h.push(s)
        #expect(h.fan.isEmpty)
        for _ in 0..<40 { s.system.fans = [Fan(index: 0, actual: 3000, min: 2317, max: 7826)]; h.push(s) }
        #expect(h.fan.count == VitalsHistory.capacity)
    }
    @Test func sceneDrawsTheTwinRotorGaugeOnlyWithFans() {
        let none = Self.scene(nil), hard = Self.scene(0.78), idle = Self.scene(0.013)
        for s in [none, hard, idle] { s.build(time: 1) }
        #expect(none.ringDraws.count == 4 && none.fanGauge == nil)
        #expect(hard.ringDraws.count == 4)                             // the four vital rings are unchanged
        let h = try! #require(hard.fanGauge), i = try! #require(idle.fanGauge)
        #expect(h.rotors == 2 && abs(h.rotor[0].y - 0.78) < 0.01)      // effort of the first fan
        #expect(h.rotor[0].z > i.rotor[0].z)                           // motion blur grows with the real rpm
        #expect(h.gain > 0.95 && i.gain < 0.4 && i.gain > 0.25)
        #expect(hard.polyCount > none.polyCount)                       // the 60 s trace and its band
    }
    @Test func rotorTurnsWithTimeAndStopsWhenMotionIsZero() {
        let s = Self.scene(0.78)
        let p = s.fanPhase
        for _ in 0..<30 { s.step(dt: 1 / 30, motion: 1) }
        #expect(s.fanPhase != p)
        #expect(s.fanPhases[1] != 0)                                   // the second rotor turns too
        let q = s.fanPhase
        for _ in 0..<30 { s.step(dt: 1 / 30, motion: 0) }
        #expect(s.fanPhase == q)
    }
    @Test func settlesAfterAChange() {
        let s = Self.scene(0.2)
        var k = VitalsLaneKeeper()
        var i = VitalsInput(VitalsFixture.snapshot(), keeper: &k, history: VitalsFixture.history(fanEffort: 0.9))
        i.cooling = .preview(effort: 0.9)
        s.ingest(i)
        #expect(!s.settled)
        for _ in 0..<300 { s.step(dt: 1 / 30, motion: 0) }
        #expect(s.settled)
    }
}

@Suite("Vitals storage line")
struct VitalsStorageTests {
    @MainActor @Test func panelShowsStorageWordsOnlyWhenRead() {
        let p = VitalsPanelView(frame: CGRect(x: 0, y: 0, width: 854, height: 520))
        let snap = VitalsFixture.snapshot(t: 10, pressure: 1, usedGiB: 20)
        let hist = VitalsFixture.history(upTo: 10, pressure: 1, fanEffort: nil)
        p.ingest(snap, history: hist, storage: StoragePicture(total: 1_000_000_000_000, free: 250_000_000_000, read: 1e6, write: 0))
        #expect(p.ui.storage?.free == "250 GB free")
        #expect(abs((p.ui.storage?.used ?? 0) - 0.75) < 1e-9)
        p.ingest(snap, history: hist)
        #expect(p.ui.storage == nil)
    }
}
