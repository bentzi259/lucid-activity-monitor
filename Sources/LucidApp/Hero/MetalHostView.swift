import AppKit
import QuartzCore
import LucidDesign

/// The Metal surface of a hero: its layer is a CAMetalLayer, see-through so the glass card shows around the scene.
final class HeroMetalSurface: NSView {
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError() }
    override func makeBackingLayer() -> CALayer {
        let l = CAMetalLayer()
        l.pixelFormat = .bgra8Unorm; l.framebufferOnly = true; l.isOpaque = false
        l.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        l.maximumDrawableCount = 3  // with 2, nextDrawable blocked the main thread (about 6 % busy on the CPU page)
        return l
    }
    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The one host every hero shares: the Metal surface, the display link, Full / Calm / Still pacing, Reduce Motion, window occlusion,
/// giving the GPU back after `releaseDelay` seconds unseen (and taking it again), retrying a failed GPU setup, the stall watchdog and the
/// still-frame path for shots. A subclass supplies the scene only: its renderer, one simulation step, what is moving, and the draw call.
@MainActor
class MetalHostView: NSView {
    /// Shots and tests: no display link, no CAMetalLayer drawing; frames are rendered on request into the still image.
    @MainActor static var shotMode = false
    @MainActor static var releaseDelay = 30.0
    /// A failed renderer setup (memory pressure, a shader that did not compile) is tried again at most this often, so a Mac that can never
    /// build it does not recompile on every data change.
    static let retryInterval = 2.0
    /// A view this small has nothing worth drawing (it is being laid out).
    private static let minDrawSide: CGFloat = 4
    /// Frame time bounds for the simulation step: a stalled main thread must not make the scene jump, a zero must not divide.
    private static let maxStep = 0.05, minStep = 0.001, firstStep = 1.0 / 60

    /// Calm: ambient motion at full for 0.1 s after a sample, eased to rest by 1.2 s.
    static func calmFactor(since s: Double) -> Double { s < 0.1 ? 1 : (s >= 1.2 ? 0 : 1 - (s - 0.1) / 1.1 * ((s - 0.1) / 1.1) * (3 - 2 * (s - 0.1) / 1.1)) }

    private(set) var metal = HeroMetalSurface()
    let still = NSImageView()
    let wow = WowSceneState()      // click-to-explain camera and registration (Wow/)
    private var link: CADisplayLink?
    private var tracking: NSTrackingArea?
    private var releaseWork: DispatchWorkItem?
    private let observers = ObserverBag()
    private(set) var motion: MotionSetting = MotionSetting.effective
    var framesDrawn = 0
    var isRunning: Bool { link.map { !$0.isPaused } ?? false }
    var hasGPU: Bool { hasRenderer }
    var t = 0.0
    var sampleAt = 0.0
    var dark = true
    private var lastT = 0.0, drawUntil = 0.0, lastFPS: Float = 0, nextRetry = 0.0
    private var pacer = HeroPacer()
    private var stillQueued = false

    override var isFlipped: Bool { true }

    // MARK: subclass hooks

    /// True while the subclass holds a renderer.
    var hasRenderer: Bool { false }
    /// Creates the renderer (and uploads whatever it needs), points `metal.metalLayer.device` at it. Leaves `hasRenderer` false if it fails.
    func buildRenderer() {}
    func dropRenderer() {}
    /// Encodes one frame into `metal.metalLayer`, already sized to `pixels`.
    func drawScene(pixels: CGSize) {}
    /// One simulation step. `ambient` (0...1) scales the motion that is only decoration or flow (Calm lets it fall to 0).
    func stepHost(dt: Double, ambient: Double) {}
    /// Jumps every moving value to its target (Still, Reduce Motion).
    func settleNow() {}
    /// How hard the scene works in Full: the pointer, a value settling, or only the quiet ambient.
    var paceActivity: HeroPacing.Activity { .ambient }
    /// True when nothing is settling, so Calm may stop its link until the next sample.
    var calmMayRest: Bool { true }
    /// How much of the ambient motion Calm runs now.
    func calmDrive(now: Double) -> Double { max(HeroPacing.calmAmbient, Self.calmFactor(since: now - sampleAt)) }
    func pointerMoved(_ p: NSPoint?) {}
    /// After the surface and still image were resized, before the next frame is requested.
    func hostDidLayout() {}

    // MARK: setup

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(false)
        still.imageScaling = .scaleAxesIndependently; still.isHidden = true
        if !Self.shotMode { addSubview(metal) }
        addSubview(still)
        observers.set("motion", name: MotionSetting.didChange) { [weak self] _ in
            MainActor.assumeIsolated { self?.motionChanged() }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Tokens held by this host (tests: a page switch must not add any).
    var observerCount: Int { observers.count }

    var scale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    override func layout() {
        super.layout()
        metal.frame = bounds; still.frame = bounds
        hostDidLayout()
        metal.metalLayer.contentsScale = scale
        requestFrame()
    }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); requestFrame() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = tracking { removeTrackingArea(a) }
        let a = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(a); tracking = a
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func mouseMoved(with e: NSEvent) { pointerMoved(convert(e.locationInWindow, from: nil)) }
    override func mouseExited(with e: NSEvent) { pointerMoved(nil) }

    // MARK: visibility and the GPU context

    private var canRender: Bool { live && hasRenderer && bounds.width > Self.minDrawSide && bounds.height > Self.minDrawSide }
    private var live: Bool {
        guard let w = window, !isHiddenOrHasHiddenAncestor else { return false }
        return w.occlusionState.contains(.visible) || Self.shotMode
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let w = window {
            observers.set("occlusion", name: NSWindow.didChangeOcclusionStateNotification, object: w) { [weak self] _ in
                MainActor.assumeIsolated { self?.visibilityChanged() }
            }
        } else {
            observers.remove("occlusion")
        }
        visibilityChanged()
    }
    override func viewDidHide() { super.viewDidHide(); visibilityChanged() }
    override func viewDidUnhide() { super.viewDidUnhide(); visibilityChanged() }

    /// How many times the visibility logic ran (tests: one occlusion change must run it once, however many pages came and went).
    private(set) var visibilityPasses = 0
    private func visibilityChanged() {
        visibilityPasses += 1
        releaseWork?.cancel(); releaseWork = nil
        if live { PerfLog.shown(self); acquire(); lastT = 0; requestFrame(); return }
        link?.isPaused = true; lastT = 0
        if window == nil { link?.invalidate(); link = nil }
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { if let s = self, !s.live { s.release() } } }
        releaseWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + GPUHold.delay(Self.releaseDelay), execute: w)
    }
    func acquire() {
        guard !hasRenderer, !Self.shotMode else { return }
        buildRenderer()
    }
    /// Gives the GPU context back. The layer keeps its device (setting it to nil makes it present nothing) and its contents (clearing them
    /// left the hero blank, or made the first nextDrawable after re-acquire block for about a second); instead the whole surface is swapped
    /// for a fresh one so the old layer's last drawable (an IOSurface) goes with it.
    func release() {
        guard hasRenderer, !live else { return }
        link?.invalidate(); link = nil
        dropRenderer()
        metal = MetalHostSwap.replace(metal, with: HeroMetalSurface())
        MemoryRelief.trimSoon()
    }

    // MARK: pacing

    private func motionChanged() { motion = MotionSetting.effective; if motion == .still { settleNow() }; requestFrame() }
    func wake(_ seconds: Double) { drawUntil = max(drawUntil, CACurrentMediaTime() + seconds); requestFrame() }
    func noteSample() { sampleAt = CACurrentMediaTime() }

    func requestFrame() {
        // A failed setup (pipelines, memory pressure) is retried here, not only on the next visibility change.
        if !hasRenderer, live, !Self.shotMode {
            let now = CACurrentMediaTime()
            if now >= nextRetry { nextRetry = now + Self.retryInterval; acquire() }
        }
        guard canRender else { return }
        if Self.shotMode { return }
        if motion == .still { queueStill(); return }
        if link == nil, window != nil {
            let l = displayLink(target: self, selector: #selector(tick(_:)))
            l.add(to: .main, forMode: .common); link = l
            // a new link starts at the display's top rate (120 on ProMotion) until it is given a range: reset the remembered rate so the next tick sets it
            lastFPS = 0; l.preferredFrameRateRange = HeroPacing.range(for: HeroPacing.easingFPS)
        }
        if link?.isPaused == true { lastT = 0; lastFPS = 0 }
        link?.isPaused = false
    }
    private func queueStill() {
        guard !stillQueued else { return }
        stillQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let s = self else { return }
            s.stillQueued = false
            guard s.canRender, s.motion == .still else { return }
            s.link?.isPaused = true; s.settleNow(); s.drawFrame()
        }
    }

    @objc private func tick(_ l: CADisplayLink) {
        guard canRender else { l.isPaused = true; lastT = 0; return }
        let ts = l.timestamp
        let dt = lastT > 0 ? min(Self.maxStep, max(Self.minStep, ts - lastT)) : Self.firstStep
        lastT = ts
        let now = CACurrentMediaTime()
        switch motion {
        case .full:
            stepHost(dt: dt, ambient: 1)
            let f = pacer.fps(paceActivity, now: now)
            if f != lastFPS { lastFPS = f; l.preferredFrameRateRange = HeroPacing.range(for: f) }
        case .calm:
            let k = calmDrive(now: now)
            stepHost(dt: dt, ambient: k)
            if lastFPS == 0 { lastFPS = HeroPacing.calmFPS; l.preferredFrameRateRange = HeroPacing.calmRange }
            if calmMayRest, now >= drawUntil, k == 0 { drawFrame(); l.isPaused = true; lastT = 0; return }
        case .still:
            l.isPaused = true; queueStill(); return
        }
        drawFrame()
    }

    /// Sizes the drawable to the view in pixels, draws, counts the frame.
    func drawFrame() {
        guard hasRenderer else { return }
        let px = CGSize(width: max(1, (bounds.width * scale).rounded()), height: max(1, (bounds.height * scale).rounded()))
        if metal.metalLayer.drawableSize != px { metal.metalLayer.drawableSize = px }
        drawScene(pixels: px)
        framesDrawn += 1
    }

    /// Shows an offscreen render in the still image (shots and tests; nothing opens a window).
    func showStill(_ img: CGImage) { still.image = NSImage(cgImage: img, size: bounds.size); still.isHidden = false }
}

extension MetalHostView: HeroRecoverable {
    /// Still draws once, and a link paused at rest (Calm) is waiting for something to change: neither is a stall.
    var watchdogExpectsFrames: Bool { motion != .still && canRender && (link.map { !$0.isPaused } ?? true) }

    /// On screen, nothing presented for over a second: rebuild the display link and the drawable path, or start a link that is missing.
    func watchdogRecover() {
        guard motion != .still, canRender else { return }
        if let l = link {
            guard !l.isPaused else { return }   // paused on purpose (Calm at rest): nothing to recover
            l.invalidate(); link = nil; lastFPS = 0
            let px = metal.metalLayer.drawableSize
            if px.width > 2 { metal.metalLayer.drawableSize = CGSize(width: px.width - 1, height: px.height) }   // the next frame sets the right size and gets fresh drawables
        }
        lastT = 0
        requestFrame()
    }
}
