import AppKit
import QuartzCore
import Metal
import LucidDesign

/// The Metal surface of an Overview picture: its layer is a CAMetalLayer.
public final class PictureMetalView: NSView {
    public override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
    public required init?(coder: NSCoder) { fatalError() }
    public override func makeBackingLayer() -> CALayer {
        let l = CAMetalLayer()
        l.pixelFormat = .bgra8Unorm; l.framebufferOnly = true; l.isOpaque = true
        l.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        // With 2 drawables nextDrawable blocked the main thread (about 6 % busy on the CPU page).
        l.maximumDrawableCount = 3
        // No drawable: return at once (the frame is retried), never block the main thread.
        l.allowsNextDrawableTimeout = false
        return l
    }
    public var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The part of an Overview picture that is the same for every picture: the Metal surface, the display link and its pacing (Full / Calm /
/// Still), giving the GPU back when the picture is not shown and getting it again on return (layer device, format and size are reset),
/// the still frame and its retry, and the watchdog's recovery. A picture subclasses this and supplies only its scene, its renderer, its
/// overlays and the few hooks below, so a lifecycle fix lands in all pictures at once.
@MainActor
open class MetalPictureHost: NSView, HeroRecoverable {
    // MARK: state shared by the subclasses

    package private(set) var metal = PictureMetalView()
    package let still = NSImageView()
    package var link: CADisplayLink?
    package var lastT = 0.0, drawUntil = 0.0, sampleAt = 0.0, lastPointerMove = 0.0, boostUntil = 0.0
    package var frameNo = 0
    private var stillQueued = false
    package var appliedRate: Float = 0
    package var lastFPSAsked: Float = 0
    /// Seconds on the picture's clock; tests replace it to move time without sleeping.
    package var clock: () -> Double = { CACurrentMediaTime() }
    /// Battery, Low Power Mode or heat; tests replace it so the expected rate does not depend on the machine they run on.
    package var constrained: () -> Bool = { PowerPolicy.isConstrained }
    package var pacer = HeroPacer()
    package var down: NSPoint?
    private var trackingArea: NSTrackingArea?
    private var releaseWork: DispatchWorkItem?
    private var inStill = false
    package var scale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    public var motion: CosmosMotion = .calm { didSet { if motion != oldValue { motionChanged() } } }
    /// True while the Overview is the shown page and its window is not hidden or covered.
    public var live = false { didSet { if live != oldValue { liveChanged() } } }
    /// Frames drawn (for tests and the cost bench).
    public private(set) var framesDrawn = 0
    /// Frames that got no drawable from the layer: the picture is blank until one succeeds, so the display link keeps going.
    public private(set) var missedFrames = 0
    public var isRunning: Bool { link.map { !$0.isPaused } ?? false }

    /// When set, frames go to this texture instead of the layer (the bench has no window on screen to vend drawables).
    public var debugTarget: MTLTexture?

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }

    /// Tests and shots: a panel that is not live (nothing visible) still draws one frame into its image view when laid out.
    nonisolated(unsafe) public static var stillsWhenIdle = false
    /// Seconds a picture may stay unseen before its GPU memory is freed.
    nonisolated(unsafe) public static var releaseDelay = 30.0
    /// Any pointer interaction keeps the display link at the display's rate (60 at most) this long after the last input.
    public static let boostSeconds = 1.5

    // MARK: hooks the picture implements

    /// Creates the renderer (queue, pipelines, targets) and stores it. Leaves it nil when there is no GPU.
    open func createRenderer() {}
    /// Drops the renderer so its GPU memory can go.
    open func destroyRenderer() {}
    /// The renderer's device (nil without a renderer).
    open var rendererDevice: MTLDevice? { nil }
    /// Moves the scene on by `dt`; `calm` is the Calm motion factor, nil in Full.
    open func stepScene(dt: Double, calm: Double?) {}
    /// Jumps the scene to its rest state (Still).
    open func settleScene() {}
    /// True while a spring, cascade or the pointer moves something (Full then asks for the easing rate).
    open var sceneEasing: Bool { false }
    /// True when nothing in the scene is still moving.
    open var sceneSettled: Bool { true }
    /// The per-frame variation value handed to the renderer (grain or noise seed); `animating` is false at rest.
    open func framePhase(animating: Bool) -> Float { 0 }
    /// Draws one frame into `layer` (or into `target`). Returns false when the layer gave no drawable.
    open func renderFrame(layer: CAMetalLayer, target: MTLTexture?, phase: Float) -> Bool { false }
    /// After every drawn frame: the picture moves its labels / chips here.
    open func frameDidDraw() {}
    /// The picture's own scene must know the render scale.
    open func setScenePixelScale(_ s: Double) {}
    /// Calm in the cosmos asks for its rate from the pacer each tick; the other pictures keep the 30 fps link they got.
    open var calmUsesPacer: Bool { false }
    /// What Calm/Full pictures do when the motion mode changes (before the next frame is requested).
    open func motionDidChange() {}
    /// Draws one offscreen frame for the page-shot mode (`stillsWhenIdle`).
    open func renderIdleStill(width: Int, height: Int) {}

    // MARK: init

    public override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        still.imageScaling = .scaleAxesIndependently; still.isHidden = true
        addSubview(metal); addSubview(still)
    }
    public required init?(coder: NSCoder) { fatalError() }

    // MARK: GPU state (tests ask these)

    public var hasMetal: Bool { rendererDevice != nil }
    /// The GPU side has been given back (no renderer until the picture is live again).
    public var gpuReleased: Bool { rendererDevice == nil }
    /// The on-screen surface is wired to the renderer's GPU (tests).
    public var layerHasDevice: Bool { rendererDevice != nil && metal.metalLayer.device === rendererDevice }
    /// Tests: take the layer's device away (it then hands out no drawables, like a layer just shown again) and give it back.
    public func debugLayerDevice(_ on: Bool) { metal.metalLayer.device = on ? rendererDevice : nil }

    // MARK: layout

    /// Frames the surface views to `bounds`, sizes the drawable and asks for a frame. Pictures call this from `layout()` at the point
    /// where their own overlays have been placed.
    package func layoutSurface() {
        metal.frame = bounds; still.frame = bounds
        let px = pixelSize
        if metal.metalLayer.drawableSize != px { metal.metalLayer.drawableSize = px }
        metal.metalLayer.contentsScale = scale
        requestFrame()
    }
    /// Page-shot mode: an idle panel draws one frame into its image view once it is laid out.
    package func drawIdleStillIfAsked() {
        let sz = bounds.size
        guard Self.stillsWhenIdle, !live, !inStill, sz.width > 4, sz.height > 4 else { return }
        inStill = true; defer { inStill = false }
        renderIdleStill(width: Int(sz.width * 2), height: Int(sz.height * 2))
    }

    /// Render size in pixels: the backing scale, scaled down for very large panels (about 5 million pixels at most).
    package var pixelSize: CGSize {
        var s = scale
        let area = Double(bounds.width * bounds.height) * Double(s * s)
        if area > 5_200_000 { s *= CGFloat((5_200_000 / area).squareRoot()) }
        setScenePixelScale(Double(s))
        return CGSize(width: max(2, (bounds.width * s).rounded()), height: max(2, (bounds.height * s).rounded()))
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t); trackingArea = t
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { link?.invalidate(); link = nil } else { requestFrame() }
    }

    // MARK: the GPU lifecycle

    private func motionChanged() { motionDidChange(); requestFrame() }
    private func liveChanged() {
        releaseWork?.cancel(); releaseWork = nil
        if live { PerfLog.shown(self); acquireGPU(); drawUntil = max(drawUntil, clock() + 0.6); requestFrame() }
        else {
            link?.isPaused = true; lastT = 0
            // The GPU context (command queue, targets, drawables) costs 150 MB or more: give it back when the picture has not been
            // shown for a while (another page, another picture, a hidden window). A short cover does not rebuild it.
            let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { if self?.live == false { self?.releaseGPU() } } }
            releaseWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + GPUHold.delay(Self.releaseDelay), execute: w)
        }
    }
    /// Builds the renderer if there is none and wires the layer to its device. After a release the layer is brand new and has no device,
    /// no format and no drawable size: all three are set before the first draw, or nextDrawable keeps failing and the picture stays black.
    package func acquireGPU() {
        guard rendererDevice == nil else { return }
        createRenderer()
        metal.metalLayer.device = rendererDevice
        metal.metalLayer.pixelFormat = .bgra8Unorm
        metal.metalLayer.drawableSize = .zero
        metal.metalLayer.drawableSize = pixelSize
    }
    /// Frees the renderer (queue, pipelines, targets) and the layer's drawables; `live` brings them back.
    public func releaseGPU() {
        guard rendererDevice != nil, !live else { return }
        link?.invalidate(); link = nil
        destroyRenderer()
        // A fresh CAMetalLayer: the old one keeps its last drawable (an IOSurface) for as long as it lives, and setting its device to
        // nil presents nothing afterwards (a black picture), so the whole host view is swapped.
        metal = MetalHostSwap.replace(metal, with: PictureMetalView())
        MemoryRelief.trimSoon()
        debugTarget = nil
    }
    package var canRender: Bool { live && window != nil && rendererDevice != nil && bounds.width > 4 && bounds.height > 4 }

    // MARK: frame pacing

    /// Pointer interaction: the display link may run at the display's rate (60 at most) until `boostSeconds` after the last input.
    public func boost() { boostUntil = clock() + Self.boostSeconds }
    package var topFPS: Float { Float(min(60, window?.screen?.maximumFramesPerSecond ?? NSScreen.main?.maximumFramesPerSecond ?? 60)) }
    /// What Full asks the display for: the top rate while the user acts, 60 while a sample or a spring eases, 30 when nothing moves.
    package func wantedFPS(now: Double) -> Float {
        let a: HeroPacing.Activity = now < boostUntil ? .interacting : (sceneEasing || now < drawUntil ? .easing : .ambient)
        let c = constrained()
        return HeroPacing.overview(pacer.fps(a, now: now, constrained: c, displayMax: topFPS), displayMax: topFPS, constrained: c)
    }
    private func applyRate(_ l: CADisplayLink, now: Double) {
        let f = wantedFPS(now: now)
        lastFPSAsked = f
        guard f != appliedRate else { return }
        appliedRate = f
        l.preferredFrameRateRange = HeroPacing.range(for: f)
    }

    /// Keep drawing for `seconds` (Calm and Full: wakes the display link; Still: one frame now).
    package func wake(_ seconds: Double) {
        drawUntil = max(drawUntil, clock() + seconds)
        requestFrame()
    }

    package func requestFrame() {
        guard canRender else { return }
        if motion == .still { queueStill(); return }
        if link == nil, window != nil {
            let l = displayLink(target: self, selector: #selector(tick(_:)))
            l.add(to: .main, forMode: .common)
            link = l
            // A new link starts at the display's top rate (120 on ProMotion) until it is given a range: reset the remembered rate so the next tick sets it.
            appliedRate = 0; l.preferredFrameRateRange = HeroPacing.range(for: HeroPacing.easingFPS)
        }
        if link?.isPaused == true { lastT = 0; appliedRate = 0 }
        link?.isPaused = false
    }

    /// The layer gave no drawable (just shown again, device just rebuilt): try once more shortly instead of leaving a blank picture.
    private func retryStill() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.queueStill() }
    }

    private func queueStill() {
        guard !stillQueued else { return }
        stillQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.stillQueued = false
            guard self.canRender, self.motion == .still else { return }
            self.link?.isPaused = true
            self.settleScene()
            if !self.drawFrame(animating: false) { self.retryStill() }
        }
    }

    /// Calm's ambient motion factor: full for 0.1 s after a sample, then eased to rest by 0.9 s.
    public static func calmFactor(since s: Double) -> Double {
        if s < 0.1 { return 1 }
        if s >= 0.9 { return 0 }
        let x = s / 0.9
        return 1 - x * x * (3 - 2 * x)
    }

    @objc private func tick(_ l: CADisplayLink) {
        guard canRender else { l.isPaused = true; lastT = 0; return }
        let t = l.timestamp
        let dt = lastT > 0 ? min(0.05, max(0.001, t - lastT)) : 1.0 / 60
        lastT = t
        let now = clock()
        let r = advance(dt: dt, now: now)
        switch motion {
        case .full: applyRate(l, now: now)
        case .calm:
            if calmUsesPacer {
                if r.stop { l.isPaused = true; lastT = 0; appliedRate = 0 } else { applyRate(l, now: now) }
            } else if r.stop { l.isPaused = true; lastT = 0 } else if frameNo < 3 {
                l.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
            }
        case .still: l.isPaused = true; queueStill()
        }
    }

    /// One frame of the motion rules (shared by the display link and the offscreen bench): moves the scene, draws, and says
    /// whether Full needs display rate (`moving`) and whether Calm may stop drawing (`stop`).
    package func advance(dt: Double, now: Double) -> (moving: Bool, stop: Bool) {
        switch motion {
        case .full:
            stepScene(dt: dt, calm: nil)
            drawFrame(animating: true)
            return (sceneEasing || now < boostUntil || now - lastPointerMove < 1.0 || now < drawUntil, false)
        case .calm:
            stepScene(dt: dt, calm: Self.calmFactor(since: now - sampleAt))
            let running = now < drawUntil || !sceneSettled
            let ok = drawFrame(animating: running)
            return (true, ok && ((now >= drawUntil && sceneSettled) || now > drawUntil + 1.0))
        case .still:
            settleScene(); let ok = drawFrame(animating: false)
            return (!ok, ok)
        }
    }

    @discardableResult
    package func drawFrame(animating: Bool, phase: Float? = nil) -> Bool {
        guard rendererDevice != nil else { return false }
        let px = pixelSize
        if metal.metalLayer.drawableSize != px { metal.metalLayer.drawableSize = px }
        if !still.isHidden { still.isHidden = true }
        if !renderFrame(layer: metal.metalLayer, target: debugTarget, phase: phase ?? framePhase(animating: animating)) { missedFrames += 1; return false }
        frameDidDraw()
        frameNo += 1; framesDrawn += 1
        return true
    }

    /// Shows an offscreen render in the image view (tests, shots, bench): never needs a window on screen.
    package func showStill(_ img: CGImage) {
        still.image = NSImage(cgImage: img, size: bounds.size); still.isHidden = false
    }

    // MARK: hooks for tests, shots and the bench (nothing here is used by the app)

    /// Runs the simulation forward without drawing (ambient motion at full speed).
    public func debugAdvance(seconds: Double, fps: Double = 30) { for _ in 0..<Int(seconds * fps) { stepScene(dt: 1 / fps, calm: nil) } }
    /// One display-link tick without a display link (the bench). Returns the same answers the real tick acts on.
    @discardableResult
    public func debugTick(dt: Double) -> (moving: Bool, stop: Bool) {
        let now = clock()
        let r = advance(dt: dt, now: now)
        lastFPSAsked = wantedFPS(now: now)
        return r
    }
    /// What the pacing asked the display for after the last debug tick (bench).
    public var debugFPSAsked: Float { lastFPSAsked }
    public var debugTopFPS: Float { topFPS }
    public var debugPaceDescription: String { "asks \(Int(lastFPSAsked)) fps (display top \(Int(topFPS)))" }
    /// As if the pointer had just moved or pressed (the interaction boost).
    public func debugInteract() { boost(); wake(Self.boostSeconds) }
    /// Tests: draw one frame now.
    public func debugDrawFrame(animating: Bool = false) { drawFrame(animating: animating) }

    // MARK: HeroRecoverable

    /// Still draws once, and a link paused at rest (Calm, nothing moving) waits for a change: neither is a stall.
    public var watchdogExpectsFrames: Bool { motion != .still && canRender && (link.map { !$0.isPaused } ?? true) }

    /// The watchdog saw this picture on screen with nothing presented for over a second: rebuild its link and drawable path.
    public func watchdogRecover() {
        guard let l = link, !l.isPaused else { return }   // paused on purpose (at rest, Still): nothing to recover
        l.invalidate(); link = nil; appliedRate = 0
        let px = metal.metalLayer.drawableSize
        // The next frame sets the right size and gets fresh drawables.
        if px.width > 2 { metal.metalLayer.drawableSize = CGSize(width: px.width - 1, height: px.height) }
        requestFrame()
    }
}
