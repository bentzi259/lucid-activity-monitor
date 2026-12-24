import AppKit
import Metal
import QuartzCore
import SwiftUI
import Testing
import LucidCore
import LucidCosmos
import LucidInstruments
import LucidVitals
@testable import LucidDesign

// The three Overview pictures share one host (MetalPictureHost): the same lifecycle tests run against all of them, so a fix
// made for one cannot leave another broken. No window is shown: the view lives in a window that is never ordered front.

let hasMetal = MTLCreateSystemDefaultDevice() != nil

enum Picture: String, CaseIterable, CustomTestStringConvertible, Sendable {
    case cosmos, instruments, vitals
    var testDescription: String { rawValue }

    @MainActor func make(_ size: NSSize = NSSize(width: 400, height: 260)) -> (MetalPictureHost, NSWindow) {
        let v: MetalPictureHost
        switch self {
        case .cosmos: v = CosmosPanelView(frame: NSRect(origin: .zero, size: size))
        case .instruments: v = InstrumentsPanelView(frame: NSRect(origin: .zero, size: size))
        case .vitals: v = VitalsPanelView(frame: NSRect(origin: .zero, size: size))
        }
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = v
        return (v, win)
    }
}

@MainActor
struct PictureLifecycleTests {
    /// A frame that got no drawable (layer just shown again) must not end Calm's frame run: the picture would stay blank.
    @Test(.enabled(if: hasMetal), arguments: Picture.allCases)
    func missedDrawableKeepsTheLinkRunningUntilAFrameIsReallyDrawn(_ p: Picture) {
        let (v, win) = p.make()
        v.motion = .calm
        v.debugLayerDevice(false)
        let n = v.framesDrawn
        for _ in 0..<5 { #expect(!v.debugTick(dt: 1.0 / 30).stop) }       // settled long ago, still keeps trying
        #expect(v.framesDrawn == n && v.missedFrames == 5)
        v.debugLayerDevice(true)
        _ = v.debugTick(dt: 1.0 / 30)
        #expect(v.framesDrawn == n + 1)
        _ = win
    }

    /// After the GPU was freed and the picture is shown again, it is wired to the device and draws a real drawable.
    @Test(.enabled(if: hasMetal), arguments: Picture.allCases)
    func reshowAfterReleaseRebuildsAndDraws(_ p: Picture) {
        let (v, win) = p.make()
        v.live = true; v.live = false; v.releaseGPU()
        #expect(v.gpuReleased && !v.hasMetal)
        v.live = true
        #expect(v.layerHasDevice)
        let n = v.framesDrawn
        _ = v.debugTick(dt: 1.0 / 30)
        #expect(v.missedFrames == 0 && v.framesDrawn == n + 1)
        _ = win
    }

    /// Not live: releasing frees the renderer; a live picture refuses to release.
    @Test(.enabled(if: hasMetal), arguments: Picture.allCases)
    func aLivePictureKeepsItsGPU(_ p: Picture) {
        let (v, win) = p.make()
        v.live = true
        v.releaseGPU()
        #expect(v.hasMetal, "released while live")
        v.live = false; v.releaseGPU()
        #expect(v.gpuReleased)
        _ = win
    }

    /// The watchdog's recovery rebuilds the display link of a running picture, and leaves a resting one alone.
    @Test(.enabled(if: hasMetal), arguments: Picture.allCases)
    func watchdogRecoveryRebuildsTheLink(_ p: Picture) {
        let (v, win) = p.make()
        v.motion = .full; v.live = true
        v.layoutSubtreeIfNeeded()
        #expect(v.isRunning)
        let old = v.link
        v.watchdogRecover()
        #expect(v.isRunning && v.link !== old, "a stalled picture gets a new link")
        v.link?.isPaused = true
        let at = v.link
        v.watchdogRecover()
        #expect(v.link === at, "paused on purpose: nothing to recover")
        _ = win
    }

    /// A running picture wants frames; one with its link paused at rest, or Still, deliberately presents nothing (the watchdog leaves it alone).
    @Test(.enabled(if: hasMetal), arguments: Picture.allCases)
    func aRestingPictureDoesNotExpectFrames(_ p: Picture) {
        let (v, win) = p.make()
        v.motion = .full; v.live = true
        v.layoutSubtreeIfNeeded()
        #expect(v.watchdogExpectsFrames, "running: wants frames")
        v.link?.isPaused = true
        #expect(!v.watchdogExpectsFrames, "link paused at rest")
        v.link?.isPaused = false
        v.motion = .still
        #expect(!v.watchdogExpectsFrames, "Still draws once")
        _ = win
    }

    /// Full asks for at most 60 fps (the Overview rate on power), and for the idle rate when power is constrained.
    @Test(.enabled(if: hasMetal), arguments: Picture.allCases)
    func fullNeverAsksForMoreThanSixtyFps(_ p: Picture) {
        let (v, win) = p.make()
        v.motion = .full
        v.constrained = { false }
        v.debugInteract()
        _ = v.debugTick(dt: 1.0 / 120)
        #expect(v.debugFPSAsked == HeroPacing.overviewFPS, "\(v.debugFPSAsked)")
        v.constrained = { true }
        _ = v.debugTick(dt: 1.0 / 120)
        #expect(v.debugFPSAsked <= HeroPacing.boostCap)
        #expect(v.debugFPSAsked == HeroPacing.easingFPS, "\(v.debugFPSAsked)")
        _ = win
    }
}

@MainActor
struct HeroPacingTests {
    @Test func overviewIsSixtyOnPowerAndKeepsTheLowerRateWhenConstrained() {
        #expect(HeroPacing.overview(30, displayMax: 120, constrained: false) == 60)
        #expect(HeroPacing.overview(30, displayMax: 120, constrained: true) == 30)
        #expect(HeroPacing.overview(30, displayMax: 30, constrained: false) == 30)
        #expect(HeroPacing.overview(60, displayMax: 120, constrained: false) == 60)
    }
    @Test func calmFactorFadesFromFullToRest() {
        #expect(MetalPictureHost.calmFactor(since: 0) == 1 && MetalPictureHost.calmFactor(since: 0.05) == 1 && MetalPictureHost.calmFactor(since: 0.1) > 0.9)
        #expect(MetalPictureHost.calmFactor(since: 0.9) == 0 && MetalPictureHost.calmFactor(since: 5) == 0)
        let mid = MetalPictureHost.calmFactor(since: 0.5)
        #expect(mid > 0 && mid < 1 && MetalPictureHost.calmFactor(since: 0.3) > mid)
    }
}

// MARK: watchdog

@MainActor
private final class FakeOwner: NSView, HeroRecoverable {
    var recovered = 0
    var expects = true
    var watchdogExpectsFrames: Bool { expects }
    func watchdogRecover() { recovered += 1 }
}

@MainActor
struct HeroWatchdogTests {
    private func rig() -> (FakeOwner, PictureMetalView) {
        let owner = FakeOwner(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let host = PictureMetalView(frame: owner.bounds)
        owner.addSubview(host)
        return (owner, host)
    }

    @Test func aVisibleHostWithoutFramesIsAskedToRecoverOncePerStallWindow() {
        let (owner, host) = rig()
        let t = 1000.0
        HeroWatchdog.record(layer: host.metalLayer, at: t)
        let visible: @MainActor (NSView) -> Bool = { $0 === host }
        let before = HeroWatchdog.recoveries
        HeroWatchdog.check(now: t + 0.5, onScreen: visible)
        #expect(owner.recovered == 0, "not stalled yet")
        HeroWatchdog.check(now: t + 2, onScreen: visible)
        #expect(owner.recovered == 1 && HeroWatchdog.recoveries == before + 1)
        HeroWatchdog.check(now: t + 2.5, onScreen: visible)
        #expect(owner.recovered == 1, "at most once per stall window")
        HeroWatchdog.check(now: t + 4, onScreen: visible)
        #expect(owner.recovered == 2, "still stalled a window later")
    }

    @Test func aDeliberatelyPausedVisibleHostIsNeverRecoveredOrCounted() {
        let (owner, host) = rig()
        owner.expects = false
        let t = 5000.0
        let visible: @MainActor (NSView) -> Bool = { $0 === host }
        HeroWatchdog.record(layer: host.metalLayer, at: t)
        let before = HeroWatchdog.recoveries
        for k in 1...10 { HeroWatchdog.check(now: t + Double(k) * 6, onScreen: visible) }
        #expect(owner.recovered == 0 && HeroWatchdog.recoveries == before, "a resting picture is not a stuck one")
        // It wakes up: the grace period starts at the wake, not at its last frame a minute ago.
        owner.expects = true
        HeroWatchdog.check(now: t + 60.5, onScreen: visible)
        #expect(owner.recovered == 0, "just resumed: not a stall yet")
        HeroWatchdog.check(now: t + 62, onScreen: visible)
        #expect(owner.recovered == 1 && HeroWatchdog.recoveries == before + 1, "wants frames, presents none: recovered")
    }

    @Test func aSuspendedProcessIsNotAStall() {
        let (owner, host) = rig()
        let t = 6000.0
        let visible: @MainActor (NSView) -> Bool = { $0 === host }
        HeroWatchdog.record(layer: host.metalLayer, at: t)
        HeroWatchdog.check(now: t + 0.5, onScreen: visible)   // a normal tick
        // The Mac slept (or main hung) for 40 s: the next tick comes late and no picture presented in between.
        HeroWatchdog.check(now: t + 40, onScreen: visible)
        HeroWatchdog.check(now: t + 40.5, onScreen: visible)
        #expect(owner.recovered == 0, "a late tick restarts the grace period")
        HeroWatchdog.check(now: t + 41.5, onScreen: visible)
        HeroWatchdog.check(now: t + 42.5, onScreen: visible)
        #expect(owner.recovered == 1, "still no frames a normal while after the wake: a real stall")
    }

    @Test func aFrameResetsTheClock() {
        let (owner, host) = rig()
        let t = 2000.0
        let visible: @MainActor (NSView) -> Bool = { $0 === host }
        HeroWatchdog.record(layer: host.metalLayer, at: t)
        HeroWatchdog.check(now: t + 0.1, onScreen: visible)
        HeroWatchdog.record(layer: host.metalLayer, at: t + 1.5)
        HeroWatchdog.check(now: t + 2.0, onScreen: visible)
        #expect(owner.recovered == 0)
    }

    @Test func aHostThatIsNotOnScreenIsNeverRecovered() {
        let (owner, host) = rig()
        let t = 3000.0
        HeroWatchdog.record(layer: host.metalLayer, at: t)
        HeroWatchdog.check(now: t + 0.1, onScreen: { _ in false })
        HeroWatchdog.check(now: t + 60, onScreen: { _ in false })
        #expect(owner.recovered == 0, "time away is not a stall")
    }

    @Test func aForgottenHostIsLeftAlone() {
        let (owner, host) = rig()
        let t = 4000.0
        HeroWatchdog.record(layer: host.metalLayer, at: t)
        HeroWatchdog.forget(host.metalLayer)
        HeroWatchdog.check(now: t + 0.1, onScreen: { $0 === host })
        HeroWatchdog.check(now: t + 60, onScreen: { $0 === host })
        #expect(owner.recovered == 0)
    }
}

// MARK: GPU buffers, detail, text contrast

struct FrameBuffersTests {
    @Test(.enabled(if: hasMetal)) func buffersAreMadeOncePerSlotAndRewritten() throws {
        let dev = try #require(MTLCreateSystemDefaultDevice())
        let fb = FrameBuffers(device: dev)
        var data = [Float](repeating: 1, count: 100)
        var seen: [ObjectIdentifier] = []
        for f in 0..<30 {
            fb.beginFrame()
            data[0] = Float(f)
            let b = try #require(fb.buffer(stream: 0, floats: data, count: data.count))
            #expect(b.contents().load(as: Float.self) == Float(f))
            if f < FrameBuffers.slots { seen.append(ObjectIdentifier(b)) } else { #expect(ObjectIdentifier(b) == seen[f % FrameBuffers.slots]) }
        }
        #expect(Set(seen).count == FrameBuffers.slots, "consecutive frames never share a buffer")
        #expect(fb.allocations == FrameBuffers.slots, "no allocation per frame")
    }
    @Test(.enabled(if: hasMetal)) func aGrowingStreamReallocatesRarely() throws {
        let dev = try #require(MTLCreateSystemDefaultDevice())
        let fb = FrameBuffers(device: dev)
        for n in stride(from: 100, to: 400, by: 4) { fb.beginFrame(); _ = fb.buffer(stream: 1, floats: [Float](repeating: 0, count: n), count: n) }
        #expect(fb.allocations < 40, "\(fb.allocations)")
    }
}

struct GPUDetailTests {
    @Test func baseChipsDrawLessThanProMaxAndUltra() {
        #expect(GPUDetail.scale(forName: "Apple M1") == 0.6)
        #expect(GPUDetail.scale(forName: "Apple M3") == 0.6)
        #expect(GPUDetail.scale(forName: "Apple M4 Pro") == 0.85)
        #expect(GPUDetail.scale(forName: "Apple M5 Max") == 1)
        #expect(GPUDetail.scale(forName: "Apple M2 Ultra") == 1)
    }
}

@MainActor
struct PictureInkContrastTests {
    /// Small text on each picture's flat card must reach WCAG AA (4.5:1): the card colours are the ones the overlays draw.
    @Test func dimmestTextReadsOnEveryCard() {
        func over(_ fg: (Double, Double, Double), _ a: Double, _ bg: (Double, Double, Double)) -> NSColor {
            NSColor(srgbRed: fg.0 * a + bg.0 * (1 - a), green: fg.1 * a + bg.1 * (1 - a), blue: fg.2 * a + bg.2 * (1 - a), alpha: 1)
        }
        let cosmosCard = over((0.10, 0.09, 0.22), 0.80, (0.012, 0.016, 0.04))
        let instrCard = over((0.10, 0.115, 0.17), 0.90, (0.012, 0.016, 0.03))
        var vitalsCard = over((0.08, 0.14, 0.29), 0.86, (0.008, 0.016, 0.04))   // the solid variant: the lightest
        vitalsCard = over((0.75, 0.88, 1), 0.085, (Double(vitalsCard.redComponent), Double(vitalsCard.greenComponent), Double(vitalsCard.blueComponent)))
        for (name, ink, card) in [("cosmos", PictureInk.faint, cosmosCard), ("instruments", PictureInk.faint, instrCard), ("vitals", PictureInk.vitalsFaint, vitalsCard)] {
            let c = Palette.contrast(NSColor(ink), over: card, in: NSAppearance(named: .darkAqua)!)
            #expect(c >= 4.5, "\(name): faint text is \(c):1")
        }
    }
}
