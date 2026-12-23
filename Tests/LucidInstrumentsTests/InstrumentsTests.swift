import AppKit
import Foundation
import Metal
import Testing
import LucidCore
import LucidCosmos
import LucidDesign
import LucidInsight
@testable import LucidInstruments

// Pure parts (data -> instruments mapping, springs, rank lanes, the background web), an offscreen Metal render and the live-surface
// device check. No window is shown: Metal draws into a texture, and the one NSView used lives in a window that is never ordered front.

private func app(_ id: String, cpu: Double? = 0, mem: UInt64? = 1 << 30, netIn: Double? = nil, netOut: Double? = nil, other: Bool = false) -> InstrumentsApp {
    InstrumentsApp(id: id, name: id.capitalized, isOther: other, footprint: mem, cpuCores: cpu, netIn: netIn, netOut: netOut)
}

@MainActor
struct InstrumentsMappingTests {
    @Test func chipsAreTheFiveBiggestCombinedSharesAndNeverOther() {
        var apps = (0..<9).map { app("a\($0)", cpu: Double(9 - $0) * 0.1, mem: UInt64(9 - $0) << 30) }
        apps.append(app("other", cpu: 50, mem: 100 << 30, other: true))      // huge, but "Other" never gets a chip
        let picks = InstrumentsMapping.pickChips(apps)
        #expect(picks == ["a0", "a1", "a2", "a3", "a4"])
    }
    @Test func networkCountsTowardTheRanking() {
        // equal CPU and memory: the one with traffic wins the last chip
        var apps = (0..<6).map { app("a\($0)", cpu: 1, mem: 1 << 30) }
        apps[5] = app("a5", cpu: 1, mem: 1 << 30, netIn: 5e6, netOut: 1e6)
        #expect(InstrumentsMapping.pickChips(apps, count: 1) == ["a5"])
    }
    @Test func sharesAreFractionsOfTheTotalAndSafeWhenEmpty() {
        #expect(InstrumentsMapping.share(1, of: 4) == 0.25)
        #expect(InstrumentsMapping.share(9, of: 4) == 1)
        #expect(InstrumentsMapping.share(1, of: 0) == 0)
        let t = InstrumentsMapping.totals([app("a", cpu: 1.5, mem: 2 << 30, netIn: 100, netOut: 50), app("b", cpu: nil, mem: nil)])
        #expect(t.cpu == 1.5 && t.mem == Double(2 << 30) && t.net == 150)
    }
    @Test func laneOffsetSendsOppositeMoversToOppositeLanes() {
        #expect(InstrumentsMapping.laneOffset(velocity: 300) < 0)           // moving right: rides up
        #expect(InstrumentsMapping.laneOffset(velocity: -300) > 0)          // moving left: dips down
        #expect(InstrumentsMapping.laneOffset(velocity: 0) == 0)
        #expect(InstrumentsMapping.laneOffset(velocity: 1e6) == -26)        // clamped
        #expect(InstrumentsMapping.laneOffset(velocity: -1e6) == 26)
    }
    @Test func slotsAreDistinctAndReused() {
        #expect(InstrumentsMapping.slotX(rank: 0) == 148)
        #expect(Set((0..<6).map { InstrumentsMapping.slotX(rank: $0) }).count == 6)
        #expect(InstrumentsMapping.freeSlot(used: []) == 0)
        #expect(InstrumentsMapping.freeSlot(used: [0, 1, 3]) == 2)
        #expect(InstrumentsMapping.freeSlot(used: Set(0..<6)) == nil)
    }
    @Test func networkScaleFollowsThePeakInWholeMBSteps() {
        #expect(InstrumentsMapping.netScale(peak: 0) == 4e6)
        #expect(InstrumentsMapping.netScale(peak: 300e3) == 4e6)
        #expect(InstrumentsMapping.netScale(peak: 3.5e6) == 8e6)           // 3.5 * 1.25 > 4
        #expect(InstrumentsMapping.netScale(peak: 30e6) == 64e6)
        #expect(InstrumentsMapping.scaleLabels(max: 8) == ["0", "2", "4", "6", "8"])
        #expect(InstrumentsMapping.scaleLabels(max: 14) == ["0", "3.5", "7", "10.5", "14"])
        var p = NetPeak(window: 3)
        for v in [1.0, 9.0, 2.0, 2.0] { p.add(v) }
        #expect(p.peak == 9); p.add(2); #expect(p.peak == 2)               // the old peak leaves the window
        p.add(nil); #expect(p.peak == 2)                                    // an unreadable sample changes nothing
    }
    @Test func dialTargetsComeFromRealFieldsAndNilStaysNil() {
        let s = InstrumentsFixture.snapshot()
        let i = InstrumentsInput(s)
        let t = InstrumentsMapping.dialTargets(i, netMax: 4e6)
        let cores = s.system.cpuCoresUsed!
        #expect(abs(t.cpu! - cores / 18) < 1e-9)
        #expect(abs(t.cpuSub! - s.system.coreLoads.max()!) < 1e-9)
        #expect(abs(t.mem! - Double(s.memory.used) / Double(s.memory.total)) < 1e-9)
        #expect(abs(t.swap! - 12_900.0 / 14_336) < 1e-9)
        #expect(t.net != nil && t.net! > 0)
        // nothing readable: the dials have no value (shown as a dash), never an invented one
        var none = InstrumentsInput(); none.coresTotal = 18
        let n = InstrumentsMapping.dialTargets(none, netMax: 4e6)
        #expect(n.cpu == nil && n.mem == nil && n.swap == nil && n.net == nil && n.cpuSub == nil)
        let a = InstrumentsMapping.answer(none)
        #expect(a.line1.map(\.text).joined() == "CPU not readable")
        #expect(a.line2.map(\.text).joined() == "Memory not readable")
    }
    @Test func answerNamesTheBusiestAppFromRealNumbers() {
        let i = InstrumentsInput(InstrumentsFixture.snapshot())
        let a = InstrumentsMapping.answer(i)
        let l1 = a.line1.map(\.text).joined(), l2 = a.line2.map(\.text).joined()
        #expect(l1.contains("CPU 3") && l1.contains("Code is using 9% of the Mac"))
        #expect(l2.contains("pressure warning") && l2.contains("network "))
    }
    @Test func gpuMapsIntoTheDialAndTheHeadlineOnlyWhenItMatters() {
        var i = InstrumentsInput(InstrumentsFixture.snapshot())
        i.gpu = GPUState.preview(busy: 70, apps: [GPUApp(id: "chrome", name: "Chrome", percent: 40)])
        let t = InstrumentsMapping.dialTargets(i, netMax: 4e6)
        #expect(abs(t.gpu! - 0.7) < 1e-9)
        #expect(t.gpuSub! > 0 && t.gpuSub! <= 1.02)
        let a = InstrumentsMapping.answer(i)
        #expect(a.line1.map(\.text).joined().contains("GPU 70% busy"))
        i.gpu = GPUState.preview(busy: 5)
        #expect(!InstrumentsMapping.answer(i).line1.map(\.text).joined().contains("GPU"))
        #expect(!InstrumentsMapping.answer(i).line2.map(\.text).joined().contains("GPU"))
        i.gpu = nil
        #expect(InstrumentsMapping.dialTargets(i, netMax: 4e6).gpu == nil)
        #expect(InstrumentsPanelView.dialTexts(i, netScale: 4e6).count == 5)
    }
    @Test func networkIsNotReadableWhenNoAppReportsIt() {
        let i = InstrumentsInput(InstrumentsFixture.snapshot(net: false))
        #expect(i.netTotal == nil)
        #expect(InstrumentsPanelView.dialTexts(i, netScale: 4e6)[3].readout == Fmt.unavailable)
    }
}

@MainActor
struct InstrumentsSpringTests {
    @Test func needlesNeverJumpWhenASampleArrives() {
        let sc = InstrumentsScene(); sc.setViewport(width: 1280, height: 720)
        var s = InstrumentsFixture.snapshot(); s.system.cpuCoresUsed = 2
        sc.ingest(InstrumentsInput(s)); sc.settle()
        s.system.cpuCoresUsed = 14                                          // a jump of 12 cores
        sc.ingest(InstrumentsInput(s))
        var prev = sc.dial(.cpu).val.x, biggest = 0.0, peak = prev
        for _ in 0..<240 { sc.step(dt: 1 / 60); let x = sc.dial(.cpu).val.x; biggest = max(biggest, abs(x - prev)); peak = max(peak, x); prev = x }
        #expect(biggest < 0.667 * 0.08)                                    // under 8% of the 0.667 move in any one frame
        #expect(peak <= 14.0 / 18 + 1e-6)                                   // critically damped: no overshoot
        #expect(abs(prev - 14.0 / 18) < 5e-3)
    }
    @Test func calmSettlesAndStopsWantingFrames() {
        let sc = InstrumentsScene(); sc.setViewport(width: 1280, height: 720)
        sc.ingest(InstrumentsInput(InstrumentsFixture.snapshot())); sc.settle()
        sc.ingest(InstrumentsInput(InstrumentsFixture.snapshot(t: 10, usedGiB: 31)))
        sc.step(dt: 1 / 40, calm: 1)
        #expect(!sc.settled)
        for _ in 0..<160 { sc.step(dt: 1 / 40, calm: 0) }
        #expect(sc.settled)
    }
    @Test func calmFactorHoldsThenEasesToRest() {
        #expect(InstrumentsPanelView.calmFactor(since: 0.05) == 1)
        #expect(InstrumentsPanelView.calmFactor(since: 0.95) == 0)
        let mid = InstrumentsPanelView.calmFactor(since: 0.5)
        #expect(mid > 0 && mid < 1)
    }
}

@MainActor
struct InstrumentsRankLaneTests {
    private func input(_ cpu: [String: Double]) -> InstrumentsInput {
        var i = InstrumentsInput(InstrumentsFixture.snapshot(net: false))
        i.apps = cpu.map { InstrumentsApp(id: $0.key, name: $0.key.capitalized, footprint: 1 << 30, cpuCores: $0.value) }
        return i
    }
    @Test func appsThatSwapRankPassEachOtherOnSeparateLanes() throws {
        let sc = InstrumentsScene(); sc.setViewport(width: 1280, height: 720)
        // two apps with the same footprint: the CPU decides the order (a leads)
        var apps: [String: Double] = ["a": 3, "b": 2, "c": 0.1, "d": 0.1, "e": 0.1]
        sc.ingest(input(apps)); sc.settle()
        let a = try #require(sc.chips.first { $0.id == "a" }), b = try #require(sc.chips.first { $0.id == "b" })
        #expect(a.rank == 0 && b.rank == 1)
        apps["b"] = 5                                                       // b overtakes a
        sc.ingest(input(apps))
        #expect(b.rank == 0 && a.rank == 1)
        var crossedWithLanes = false, laneGapWhileClose = 0.0
        for _ in 0..<240 {
            sc.step(dt: 1 / 60)
            if abs(a.x.x - b.x.x) < InstrumentsScene.chipW * 0.9 {
                laneGapWhileClose = max(laneGapWhileClose, abs(a.dy - b.dy))
                if a.dy * b.dy < 0 { crossedWithLanes = true }              // one rides up while the other dips down
            }
        }
        #expect(crossedWithLanes)
        #expect(laneGapWhileClose > 12)
        #expect(abs(a.dy) < 0.5 && abs(b.dy) < 0.5)                          // back on the same lane once they rest
        #expect(abs(b.x.x - InstrumentsMapping.slotX(rank: 0)) < 1 && abs(a.x.x - InstrumentsMapping.slotX(rank: 1)) < 1)
    }
    @Test func aNewAppFadesInAndALeavingOneFadesOutThenIsRemoved() {
        let sc = InstrumentsScene(); sc.setViewport(width: 1280, height: 720)
        var apps: [String: Double] = ["a": 3, "b": 2, "c": 1, "d": 0.5, "e": 0.4]
        sc.ingest(input(apps)); sc.settle()
        #expect(sc.chips.count == 5)
        apps["a"] = nil; apps["f"] = 4
        sc.ingest(input(apps))
        let f = sc.chips.first { $0.id == "f" }
        #expect(f != nil && f!.alpha.x == 0)                                // the newcomer starts invisible
        #expect(sc.chips.contains { $0.id == "a" && !$0.alive })            // the leaver stays while it fades
        for _ in 0..<600 { sc.step(dt: 1 / 60) }
        #expect(!sc.chips.contains { $0.id == "a" })
        #expect(f!.alpha.x > 0.99)
    }
}

struct InstrumentsNetTests {
    @Test func firesMoreOftenWhenTheCPUIsBusier() {
        func fired(_ act: Double) -> Int { var n = InstrumentsNet(); for _ in 0..<(60 * 30) { n.step(dt: 1 / 30, activity: act, calm: false) }; return n.firedCount }
        let idle = fired(0), busy = fired(1)
        #expect(idle > 20)                                                  // alive even when idle
        #expect(busy > idle * 2)
        #expect(InstrumentsNet.signalRate(activity: 1) > InstrumentsNet.signalRate(activity: 0) * 5)
    }
    @Test func linksSlowlyReform() {
        var n = InstrumentsNet()
        for _ in 0..<(300 * 10) { n.step(dt: 0.1, activity: 0.3, calm: false) }
        #expect(n.reformed > 0)
    }
    @Test func nodesFlashAndFadeAndTheWebFillsItsBuffers() {
        var n = InstrumentsNet()
        for _ in 0..<600 { n.step(dt: 1 / 30, activity: 1, calm: false) }
        var nb: [Float] = [], lb: [Float] = []
        n.fill(nodeBuf: &nb, linkBuf: &lb)
        #expect(nb.count == n.nodes.count * 12 && lb.count == n.links.count * 16)
        #expect(stride(from: 8, to: nb.count, by: 12).contains { nb[$0] > 0.2 })        // some node is flashing now
        #expect(stride(from: 12, to: lb.count, by: 16).contains { lb[$0] >= 0 })        // some signal is travelling now
        #expect(nb.allSatisfy { $0.isFinite } && lb.allSatisfy { $0.isFinite })
    }
    @Test func theSameSeedGivesTheSameWeb() {
        var a = InstrumentsNet(seed: 7), b = InstrumentsNet(seed: 7)
        for _ in 0..<200 { a.step(dt: 1 / 30, activity: 0.5, calm: false); b.step(dt: 1 / 30, activity: 0.5, calm: false) }
        #expect(a.firedCount == b.firedCount && a.nodes.map(\.x) == b.nodes.map(\.x))
    }
    @Test func resizingKeepsTheWebInsideTheNewExtent() {
        var n = InstrumentsNet()
        n.resize(to: (x0: -200, x1: 1500, y0: 20, y1: 800))
        #expect(n.nodes.allSatisfy { Double($0.x) >= -201 && Double($0.x) <= 1501 && Double($0.y) >= 19 && Double($0.y) <= 801 })
    }
}

@MainActor
struct InstrumentsRenderTests {
    private func lit(_ img: CGImage) -> (mean: Double, colourful: Int) {
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum = 0.0, col = 0
        for i in stride(from: 0, to: px.count, by: 4) {
            let r = Double(px[i]), g = Double(px[i + 1]), b = Double(px[i + 2])
            sum += (r + g + b) / 3
            if max(r, g, b) - min(r, g, b) > 60 { col += 1 }
        }
        return (sum / Double(w * h), col)
    }
    @Test func anOffscreenRenderIsNotEmpty() throws {
        let r = try #require(InstrumentsRenderer())
        let sc = InstrumentsScene(); sc.setViewport(width: 640, height: 360)
        sc.ingest(InstrumentsInput(InstrumentsFixture.snapshot())); sc.settle()
        for _ in 0..<60 { sc.step(dt: 1 / 30) }
        let img = try #require(r.renderImage(sc, width: 1280, height: 720))
        let s = lit(img)
        #expect(s.mean > 12 && s.mean < 120)                                // not black, not blown out
        #expect(s.colourful > 3000)                                         // dial tracks, fibres and the web carry colour
    }
    @Test func theDialsDrawWhereTheSceneSaysTheyAre() throws {
        // the CPU dial's centre hub is a bright metal disc; the same spot in an empty corner is near black
        let r = try #require(InstrumentsRenderer())
        let sc = InstrumentsScene(); sc.setViewport(width: 1280, height: 720)
        sc.ingest(InstrumentsInput(InstrumentsFixture.snapshot())); sc.settle()
        let img = try #require(r.renderImage(sc, width: 1280, height: 720))
        func px(_ x: Int, _ y: Int) -> Double {
            var p = [UInt8](repeating: 0, count: 4)
            let c = CGContext(data: &p, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.draw(img, in: CGRect(x: -x, y: -(img.height - 1 - y), width: img.width, height: img.height))
            return Double(p[0]) + Double(p[1]) + Double(p[2])
        }
        let d = sc.dials[0]
        let bezel = px(Int(d.cx + d.R - 2), Int(d.cy)), corner = px(6, 6)    // right edge of the CPU bezel
        #expect(bezel > corner * 3)
    }
    @Test func noDataStillRendersWithoutCrashing() throws {
        let r = try #require(InstrumentsRenderer())
        let sc = InstrumentsScene(); sc.setViewport(width: 400, height: 260)
        sc.ingest(InstrumentsInput())
        sc.settle()
        #expect(r.renderImage(sc, width: 800, height: 520) != nil)
    }
    @Test func panelRendersItsOverlayTextAndChipsOffscreen() throws {
        _ = NSApplication.shared
        let p = InstrumentsPanelView(frame: NSRect(x: 0, y: 0, width: 900, height: 560))
        let win = NSWindow(contentRect: p.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = p
        p.ui.flat = true
        p.layoutSubtreeIfNeeded()
        p.ingest(InstrumentsInput(InstrumentsFixture.snapshot()))
        p.scene.settle()
        _ = try #require(p.offscreenImage(pixelsWide: 1800, pixelsHigh: 1120))
        #expect(p.ui.line1.hasPrefix("CPU "))
        #expect(p.ui.dials[0].readout.hasSuffix("%") && p.ui.dials[1].readout.hasSuffix("GB"))
        #expect(p.scene.shownChips.count == 6)
        #expect(p.debugChipFrame(id: "code") != nil)
        _ = win
    }
}

/// Clicking an app chip selects that app: the same hook the cosmos calls onSelectApp.
@MainActor
struct InstrumentsClickTests {
    @Test func clickingAChipSelectsItsApp() throws {
        _ = NSApplication.shared
        let p = InstrumentsPanelView(frame: NSRect(x: 0, y: 0, width: 1000, height: 620))
        let win = NSWindow(contentRect: p.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = p
        p.layoutSubtreeIfNeeded()
        p.ingest(InstrumentsInput(InstrumentsFixture.snapshot())); p.scene.settle()
        var picked: [String] = []
        p.onSelectApp = { picked.append($0) }
        let f = try #require(p.debugChipFrame(id: "code"))
        p.debugClick(at: CGPoint(x: f.midX, y: f.midY))
        #expect(picked == ["code"])
        let e = try #require(p.debugChipFrame(id: "else"))
        p.debugClick(at: CGPoint(x: e.midX, y: e.midY))                      // "Everything else" is not one app
        p.debugClick(at: CGPoint(x: 5, y: 5))                                // empty space
        #expect(picked == ["code"])
        _ = win
    }
    @Test func hoverTooltipsCarryRealNumbers() throws {
        _ = NSApplication.shared
        let p = InstrumentsPanelView(frame: NSRect(x: 0, y: 0, width: 1000, height: 620))
        let win = NSWindow(contentRect: p.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = p
        p.layoutSubtreeIfNeeded()
        let s = InstrumentsFixture.snapshot()
        p.ingest(InstrumentsInput(s)); p.scene.settle()
        p.debugHover(dial: .mem)
        let t = try #require(p.ui.tip)
        #expect(t.title.contains("of 36 GB used"))
        #expect(t.rows.count == 5 && t.rows[0].value.contains("%"))
        p.debugHover(dial: .swap)
        #expect(p.ui.tip?.title.contains("Swap") == true && p.ui.tip?.foot?.contains("not measured") == true)
        p.debugHover(chipID: "code")
        #expect(p.ui.tip?.title == "Code" && p.ui.tip?.rows.count == 4)
        p.debugHover(chipID: nil)
        #expect(p.ui.tip == nil)
        _ = win
    }
}

/// The live panel draws through its CAMetalLayer, which needs a device or `nextDrawable()` is nil and the panel stays black
/// (the cosmos install bug: offscreen shots were fine, the real window was black).
@MainActor
struct InstrumentsLiveSurfaceTests {
    @Test func panelLayerIsWiredToTheRendererDevice() {
        let v = InstrumentsPanelView(frame: NSRect(x: 0, y: 0, width: 400, height: 260))
        #expect(v.hasMetal)
        #expect(v.layerHasDevice)
    }
    @Test func aLayerWithADeviceHandsOutDrawablesAndPresents() throws {
        let r = try #require(InstrumentsRenderer())
        let l = CAMetalLayer(); l.pixelFormat = .bgra8Unorm; l.drawableSize = CGSize(width: 64, height: 64)
        #expect(l.nextDrawable() == nil)          // no device: what a panel without the fix would do
        l.device = r.device
        let sc = InstrumentsScene(); sc.setViewport(width: 64, height: 64)
        let before = r.presented
        r.draw(sc, layer: l, grain: 0.5)
        #expect(r.presented == before + 1)
    }
}

@MainActor
struct InstrumentsFitTests {
    /// A chip whose numbers were not read shows only what was read, never a dash; with nothing read it has no detail line at all.
    @Test func chipDetailNeverShowsADash() {
        var input = InstrumentsInput()
        input.apps = [app("a", cpu: nil, mem: nil), app("b", cpu: 1.5, mem: nil), app("c", cpu: nil, mem: 2 << 30), app("d", cpu: 0.5, mem: 1 << 30)]
        let scene = InstrumentsScene()
        scene.setViewport(width: 1150, height: 650)
        scene.ingest(input)
        scene.settle()
        let details = Dictionary(uniqueKeysWithValues: scene.allChips.map { ($0.id, InstrumentsPanelView.chipDetail($0)) })
        for (id, d) in details { #expect(!d.contains(Fmt.unavailable) && !d.contains("\u{2014}"), "chip \(id): \(d)") }
        #expect(details["a"] == "")
        #expect(details["b"]?.hasSuffix("cores") == true && details["b"]?.contains("\u{00B7}") == false)
        #expect(details["c"]?.contains("\u{00B7}") == false && details["c"] != "")   // one metric per chip: memory when the CPU was not read
        #expect(details["d"]?.hasSuffix("cores") == true && details["d"]?.contains("\u{00B7}") == false)
    }

    /// Chips are Core Animation layers (no SwiftUI hosting view), so moving them every frame cannot lay out SwiftUI.
    @Test func panelHoldsNoHostingViewPerChip() {
        let panel = InstrumentsPanelView(frame: CGRect(x: 0, y: 0, width: 1150, height: 650))
        let win = NSWindow(contentRect: panel.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = panel
        panel.layoutSubtreeIfNeeded()
        panel.ingest(InstrumentsInput(InstrumentsFixture.snapshot()))
        panel.debugAdvance(seconds: 2)
        let hostings = panel.subviews.filter { String(describing: type(of: $0)).contains("HostingView") }
        #expect(hostings.count == 1, "only the overlay is a hosting view, found \(hostings.count)")
        #expect(panel.subviews.filter { $0 is InstrumentsChipLayerView }.count >= 5)
        _ = win
    }

    /// Full drops to the idle rate once the user is not acting and no sample is fresh (the springs' slow tail does not count).
    @Test(.enabled(if: hasMetalDevice)) func fullIdlesAfterTheSampleWindow() throws {
        let panel = InstrumentsPanelView(frame: CGRect(x: 0, y: 0, width: 1150, height: 650))
        let win = NSWindow(contentRect: panel.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = panel
        panel.layoutSubtreeIfNeeded()
        var now = 100.0
        panel.clock = { now }
        panel.motion = .full; panel.live = true
        let r = try #require(panel.renderer)
        panel.debugTarget = r.makeTarget(width: 2300, height: 1300)
        panel.ingest(InstrumentsInput(InstrumentsFixture.snapshot(t: 0)))
        var last = (moving: true, stop: false)
        for _ in 0..<30 { last = panel.debugTick(dt: 1.0 / 60) }
        #expect(last.moving, "fresh sample: display rate")
        now += 1.3
        panel.ingest(InstrumentsInput(InstrumentsFixture.snapshot(t: 2)))   // new numbers: springs are moving again
        now += 1.3
        for _ in 0..<3 { last = panel.debugTick(dt: 1.0 / 60) }
        #expect(!last.moving, "1.3 s after a sample the springs may still move, but the rate is the idle one")
        _ = win
    }
}


// MARK: fans: the small fan dial between the CPU and memory dials

@MainActor
struct InstrumentsFanTests {
    static func input(_ effort: Double?, base: Snapshot = InstrumentsFixture.snapshot()) -> InstrumentsInput {
        var i = InstrumentsInput(base)
        i.cooling = effort.map { .preview(effort: $0) }
        return i
    }
    @Test func visibilityFollowsEffortFromAGhostToFull() {
        #expect(InstrumentsMapping.fanVisibility(nil) == 0)                                   // no fans: nothing is drawn
        #expect(InstrumentsMapping.fanVisibility(CoolingState.none) == 0)
        let idle = InstrumentsMapping.fanVisibility(.preview(effort: 0.013))
        #expect(idle > 0.40 && idle < 0.46)                                                   // idle: quiet but a real part of the picture
        let work = InstrumentsMapping.fanVisibility(.preview(effort: 0.38))
        let hard = InstrumentsMapping.fanVisibility(.preview(effort: 0.78))
        #expect(idle < work && work < hard && hard > 0.97)                                    // hard: clearly visible
        var last = 0.0
        for e in stride(from: 0.0, through: 1.0, by: 0.05) { let v = InstrumentsMapping.fanVisibility(.preview(effort: e)); #expect(v >= last - 1e-12); last = v }
    }
    @Test func needleIsTheEffortAndTheRotorFollowsTheRealRpm() {
        let c = CoolingState.preview(effort: 0.5)
        #expect(abs(InstrumentsMapping.fanNeedle(c) - 0.5) < 1e-9)
        #expect(abs(InstrumentsMapping.fanSpin(c) - FanMotion.apparentRevPerSec(rpm: c.rpm)) < 1e-9)
        #expect(InstrumentsMapping.fanSpin(.preview(effort: 0.1)) < InstrumentsMapping.fanSpin(.preview(effort: 0.9)))
        #expect(InstrumentsMapping.fanSpin(nil) == 0 && InstrumentsMapping.fanNeedle(nil) == 0)
        #expect(InstrumentsMapping.fanSpin(.preview(effort: 1)) <= 2.4)
    }
    @Test func tintIsCoolBlueAndTurnsWarmOnlyAtTheTop() {
        let cool = InstrumentsMapping.fanTint(.preview(effort: 0.4)), hot = InstrumentsMapping.fanTint(.preview(effort: 1))
        #expect(cool.z > cool.x && cool.z > 0.9)
        #expect(hot.x > hot.z)
        #expect(InstrumentsMapping.fanTint(.preview(effort: 0.2)) == InstrumentsMapping.fanTint(.preview(effort: 0.5)))   // the same cool blue all the way up to the top range
    }
    @Test func wordsAndAnswerLine() {
        #expect(InstrumentsMapping.fanReadout(.preview(effort: 0.013)) == "FANS\n2,389 \u{00B7} 2,317 rpm")
        #expect(InstrumentsMapping.fanReadout(nil) == nil)
        func line2(_ c: CoolingState?) -> String { var i = InstrumentsInput(InstrumentsFixture.snapshot()); i.cooling = c; return InstrumentsMapping.answer(i).line2.map(\.text).joined() }
        #expect(line2(.preview(effort: 0.013)).hasSuffix("fans idle"))
        #expect(line2(.preview(effort: 0.78)).hasSuffix("fans working hard"))
        #expect(!line2(nil).contains("fans"))
        #expect(!line2(CoolingState.none).contains("fans"))
    }
    @Test func sceneDrawsTheDialOnlyWithFansAndIdleIsFainterThanHard() {
        let sc = InstrumentsScene(); sc.setViewport(width: 1280, height: 720)
        sc.ingest(Self.input(nil)); sc.settle()
        #expect(sc.fanUniforms() == nil)
        sc.ingest(Self.input(0.013)); sc.settle()
        let idle = try! #require(sc.fanUniforms())
        sc.ingest(Self.input(0.78)); sc.settle()
        let hard = try! #require(sc.fanUniforms())
        #expect(idle.count == 20 && hard.count == 20)
        #expect(idle[3] < 0.5 && hard[3] > 0.95)              // visibility
        #expect(abs(hard[7] - 0.78) < 1e-3)                    // effort of the busiest fan
        #expect(hard[5] == 2 && hard[4] > 0)                   // twin rotors, apart
        #expect(hard[14] > idle[14])                           // motion blur grows with the real rpm
        sc.ingest(Self.input(nil)); sc.settle()                // the fans go away (a read failed for good): the dial is gone
        #expect(sc.fanUniforms() == nil)
    }
    @Test func rotorTurnsInFullAndCalmFadesItButStillHoldsIt() {
        let sc = InstrumentsScene(); sc.setViewport(width: 1280, height: 720)
        sc.ingest(Self.input(0.78)); sc.settle()
        let p0 = sc.fanPhase
        for _ in 0..<30 { sc.step(dt: 1 / 30) }
        let p1 = sc.fanPhase
        #expect(abs(p1 - p0) > 0.5 || abs(p1 - p0) < 2 * .pi - 0.5)    // it turned (mod a full turn)
        let before = sc.fanPhase
        sc.settle()
        for _ in 0..<10 { sc.step(dt: 1 / 30, calm: 0) }                // Calm at rest: no motion factor, the rotor does not move
        #expect(sc.fanPhase == before)
    }
    @Test(.enabled(if: hasMetalDevice)) func offscreenFrameShowsTheDialAndHidesItWithoutFans() throws {
        let r = try #require(InstrumentsRenderer())
        func frame(_ e: Double?) throws -> [UInt8] {
            let sc = InstrumentsScene(); sc.pixelScale = 1; sc.setViewport(width: 1280, height: 720)
            sc.ingest(Self.input(e)); sc.settle()
            let img = try #require(r.renderImage(sc, width: 1280, height: 720))
            // the 60 x 60 px around the dial centre (640, 214)
            var px = [UInt8](repeating: 0, count: 60 * 60 * 4)
            let ctx = CGContext(data: &px, width: 60, height: 60, bitsPerComponent: 8, bytesPerRow: 240, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            ctx.draw(img, in: CGRect(x: -(640 - 30), y: -(720 - 214 - 30), width: 1280, height: 720))
            return px
        }
        func lum(_ p: [UInt8]) -> Double {
            var sum = 0.0
            for i in stride(from: 0, to: p.count, by: 4) { sum += Double(p[i]) + Double(p[i + 1]) + Double(p[i + 2]) }
            return sum / Double(p.count / 4)
        }
        let none = lum(try frame(nil)), hard = lum(try frame(0.78))
        #expect(hard > none + 8)          // the dial is clearly there
    }
}

@Suite("Instruments storage readout")
struct InstrumentsStorageTests {
    @Test @MainActor func wordsFromInput() {
        #expect(InstrumentsPanelView.storageText(nil) == nil)
        let w = InstrumentsPanelView.storageText(StoragePicture(total: 1_000_000_000_000, free: 400_000_000_000, read: 0, write: 2_097_152))
        #expect(w?.free == "400 GB free")
        #expect(w?.total == "1.00 TB")
        #expect(w?.rates == "R 0 B/s  W 2.1 MB/s")
        #expect(abs((w?.used ?? 0) - 0.6) < 1e-9)
    }
}

@MainActor
struct InstrumentsReshowTests {
    /// A frame that got no drawable (layer just shown again) must not end Calm's frame run: the picture would stay blank.
    @Test func missedDrawableKeepsTheLinkRunningUntilAFrameIsReallyDrawn() {
        let v = InstrumentsPanelView(frame: NSRect(x: 0, y: 0, width: 400, height: 260))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 260), styleWithoutOrdering: v)
        v.motion = .calm
        v.debugLayerDevice(false)
        let n = v.framesDrawn
        for _ in 0..<5 { #expect(!v.debugTick(dt: 1.0 / 30).stop) }       // settled long ago, still keeps trying
        #expect(v.framesDrawn == n && v.missedFrames == 5)
        v.debugLayerDevice(true)
        _ = v.debugTick(dt: 1.0 / 30)
        #expect(v.framesDrawn == n + 1 && (v.renderer?.drawablesGot ?? 0) >= 1)
        _ = win
    }
    /// After the GPU was freed and the picture is shown again, it is wired and draws a real drawable.
    @Test func reshowAfterReleaseRebuildsAndDraws() {
        let v = InstrumentsPanelView(frame: NSRect(x: 0, y: 0, width: 400, height: 260))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 260), styleWithoutOrdering: v)
        v.live = true; v.live = false; v.releaseGPU()
        #expect(v.gpuReleased)
        v.live = true
        #expect(v.layerHasDevice)
        _ = v.debugTick(dt: 1.0 / 30)
        #expect(v.missedFrames == 0 && (v.renderer?.drawablesGot ?? 0) >= 1)
        _ = win
    }
}

private extension NSWindow {
    convenience init(contentRect: NSRect, styleWithoutOrdering v: NSView) {
        self.init(contentRect: contentRect, styleMask: [.borderless], backing: .buffered, defer: false)
        contentView = v; v.layoutSubtreeIfNeeded()
    }
}

@Suite("Disk instrument") struct DiskInstrumentTests {
    @Test func sectorsFollowCategoriesAndFillATurn() {
        let segs = [StorageSegment(kind: .apps, bytes: 300), StorageSegment(kind: .files, bytes: 100), StorageSegment(kind: .free, bytes: 600), StorageSegment(kind: .docker, bytes: 1)]
        let s = InstrumentsMapping.diskSectors(segs)
        #expect(s.count == SegmentKind.allCases.count)
        #expect(abs(s.last!.end - 2 * Double.pi) < 1e-9)
        let free = s[SegmentKind.allCases.firstIndex(of: .free)!]
        #expect(abs((free.end - free.start) - 2 * Double.pi * 0.6) < 0.05)
        let dock = s[SegmentKind.allCases.firstIndex(of: .docker)!]
        #expect(dock.end - dock.start >= 1.6 * Double.pi / 180 - 1e-9)
        let sys = s[SegmentKind.allCases.firstIndex(of: .system)!]
        #expect(sys.end == sys.start)
        #expect(InstrumentsMapping.diskSectors([]).allSatisfy { $0.end == 0 })
    }
    @Test func densityIsLogAndQuietBelowThreshold() {
        #expect(InstrumentsMapping.diskDensity(nil) == 0)
        #expect(InstrumentsMapping.diskDensity(10_000) == 0)
        #expect(InstrumentsMapping.diskDensity(1e9) == 1)
        #expect(InstrumentsMapping.diskDensity(5e6) > InstrumentsMapping.diskDensity(1e6))
    }
    @MainActor @Test func diskClearOfEverythingAtFourSizes() {
        let sc = InstrumentsScene()
        let box = InstrumentsMapping.diskBox
        for (w, h) in [(854.0, 520.0), (1150, 650), (1294, 830), (1920, 1080)] {
            let k = min(w / 1280, h / 720)
            // design x range is always 0...1280; the picker (about 200 x 40 pt plus 16 pad) in design units
            let pickerX0 = 640 + (w - 16 - 210 - w / 2) / k, pickerY1 = 360 + (16 + 40 - h / 2) / k
            #expect(box.x1 <= 1280 && box.x0 >= pickerX0 - 400, "inside the view \(w)")
            #expect(!(box.x1 > pickerX0 && box.y0 < pickerY1), "clear of the picker at \(w)x\(h)")
            for d in sc.dials {
                let nx = min(max(d.cx, box.x0), box.x1), ny = min(max(d.cy, box.y0), box.y1)
                #expect(hypot(nx - d.cx, ny - d.cy) > d.R, "clear of \(d.name) at \(w)x\(h)")
            }
            // the label block (screen points -> design units): below the ring, clear of the swap dial's rim and every other dial
            let R = InstrumentsMapping.diskR * k, m = InstrumentsUIModel.diskLabelMetrics(r: R, compact: w < 1000)
            let ly0 = InstrumentsMapping.diskCentre.y + m.top / k, ly1 = ly0 + m.height / k
            let halfW = max(R * 1.25, 60) / k
            #expect(ly0 >= InstrumentsMapping.diskCentre.y + InstrumentsMapping.diskR * 0.98, "label below the pressure ring at \(w)x\(h)")
            for d in sc.dials {
                let nx = min(max(d.cx, InstrumentsMapping.diskCentre.x - halfW), InstrumentsMapping.diskCentre.x + halfW), ny = min(max(d.cy, ly0), ly1)
                #expect(hypot(nx - d.cx, ny - d.cy) > d.R + 4, "label clear of \(d.name) at \(w)x\(h)")
            }
            let fc = InstrumentsMapping.fanCentre, fr = InstrumentsMapping.fanHousing + InstrumentsMapping.fanSep
            #expect(box.x0 > fc.x + fr, "clear of the fan capsule")
            #expect(box.y1 < InstrumentsScene.chipTop, "clear of the chips")
        }
    }
}

/// Render tests need a GPU; on a runner without one they show as skipped instead of passing without testing anything.
let hasMetalDevice = MTLCreateSystemDefaultDevice() != nil

@Suite("CPU dial rim") @MainActor
struct RimTickTests {
    @Test func upToThirtyTwoCoresShowOneTickEach() {
        let loads = (0..<24).map { Double($0) / 24 }
        #expect(InstrumentsScene.ringLoads(loads) == loads)
        #expect(InstrumentsScene.ringLoads([]) == [])
    }
    @Test func moreCoresAreGroupedAndTheBusiestOfEachGroupShows() {
        var loads = [Double](repeating: 0.1, count: 40)
        loads[39] = 0.95; loads[5] = 0.7
        let ring = InstrumentsScene.ringLoads(loads)
        #expect(ring.count == InstrumentsScene.ringTicks)
        #expect(ring.max() == 0.95 && ring.contains(0.7))
        #expect(ring.last == 0.95)
    }
}
