import AppKit
import SwiftUI
import LucidDesign

/// One curve and one duration for everything that "counts" or "flies": the big numbers (SwiftUI) and the 3D scene's own interpolation use the
/// same cubic-bezier (0.215, 0.61, 0.355, 1) over `duration`, so a number and the picture arrive together.
enum WowMotion {
    static let duration = 0.45
    static let cameraDuration = 0.5          // click -> camera (limit: 0.6 s)
    static let p1 = (x: 0.215, y: 0.61), p2 = (x: 0.355, y: 1.0)

    /// The bezier's y for a progress t in 0...1 (x solved with a few Newton steps, then bisection as a guard).
    static func ease(_ t: Double) -> Double {
        let x = min(1, max(0, t))
        if x == 0 || x == 1 { return x }
        func bx(_ s: Double) -> Double { let u = 1 - s; return 3 * u * u * s * p1.x + 3 * u * s * s * p2.x + s * s * s }
        func by(_ s: Double) -> Double { let u = 1 - s; return 3 * u * u * s * p1.y + 3 * u * s * s * p2.y + s * s * s }
        var lo = 0.0, hi = 1.0, s = x
        for _ in 0..<24 { let v = bx(s); if abs(v - x) < 1e-6 { break }; if v < x { lo = s } else { hi = s }; s = (lo + hi) / 2 }
        return by(s)
    }
    /// SwiftUI's version of the same curve (for the Text only; never on a container).
    static var curve: Animation { .timingCurve(p1.x, p1.y, p2.x, p2.y, duration: duration) }
    /// True when nothing may move on its own: Reduce Motion, or the Still setting.
    @MainActor static var reduce: Bool { MotionSetting.effective == .still }
    /// LUCID_ROLL=0 (measuring only): numbers snap instead of rolling; everything else still moves.
    static let noRoll = ProcessInfo.processInfo.environment["LUCID_ROLL"] == "0"
    /// True when a number must not roll.
    @MainActor static var snapNumbers: Bool { reduce || noRoll }
}

extension View {
    /// A number that counts to its new value: `.numericText()` plus the shared curve, on this Text only and only when `text` changes.
    @MainActor func wowCount(_ text: String) -> some View {
        modifier(WowCountModifier(text: text))
    }
}
private struct WowCountModifier: ViewModifier {
    let text: String
    @State private var gate = RollGate()
    func body(content: Content) -> some View {
        let still = WowMotion.snapNumbers
        let roll = !still && gate.roll(text)
        content
            .contentTransition(still ? .identity : .numericText())
            .animation(roll ? WowMotion.curve : nil, value: text)
            .modifier(RollOnGPU())
    }
}

/// Opt-in (LUCID_ROLL_GROUP=1, for measuring only): draws a rolling number through Metal (`drawingGroup`). It cut CPU
/// redraws 9x but the main thread then waited longer in RBLayer display (16% vs 9% in CABackingStoreSynchronize), so it stays off.
struct RollOnGPU: ViewModifier {
    static let on = ProcessInfo.processInfo.environment["LUCID_ROLL_GROUP"] == "1"
    @ViewBuilder func body(content: Content) -> some View {
        if Self.on { content.drawingGroup() } else { content }
    }
}

/// Decides which changes of a number roll. A roll redraws the text on the CPU every frame (about 40 redraws a second, and the main thread
/// waits on the render server for each: 30-40% main-thread busy on the CPU and GPU pages, measured). A value that changes every
/// second therefore rolls at most every `gap` seconds; the changes in between snap. The same text always gets the same answer, so SwiftUI
/// may evaluate a body several times.
@MainActor final class RollGate {
    static let gap: TimeInterval = 3
    private var last: String?
    private var lastRoll = Date.distantPast
    private var decision = false
    func roll(_ s: String, now: Date = Date()) -> Bool {
        if s == last { return decision }
        last = s
        decision = now.timeIntervalSince(lastRoll) >= Self.gap
        if decision { lastRoll = now }
        return decision
    }
}

/// A SwiftUI Text for a `Live` value: the view re-evaluates only when the displayed string differs from the last one.
@MainActor @Observable
final class WowLiveString {
    private(set) var text: String
    private var started = false
    init(_ s: String) { text = s }
    func start<T: Equatable>(_ live: Live<T>, _ format: @escaping (T) -> String) {
        guard !started else { return }
        started = true
        text = format(live.value)
        live.subscribe(self) { o, v in
            let s = format(v)
            guard s != o.text else { return }
            o.text = s   // RollingNumber decides whether it rolls
        }
    }
}

/// A `Live` value as a big rolling number (Core Animation, see RollingNumberView): SwiftUI re-evaluates only when the string changes.
struct WowLiveCount<T: Equatable>: View {
    let live: Live<T>
    var size: CGFloat
    let format: (T) -> String
    @State private var box = WowLiveString("")
    var body: some View {
        HeroNumber(text: box.text, size: size).onAppear { box.start(live, format) }
    }
}

/// Interpolation of a vector of values over `WowMotion.duration` with the shared curve. A new target starts from wherever the value is now.
struct WowTween {
    private(set) var value: [Double] = []
    private var from: [Double] = [], to: [Double] = []
    private var elapsed = WowMotion.duration
    var active: Bool { elapsed < WowMotion.duration }
    mutating func start(from now: [Double], to target: [Double], animated: Bool) {
        to = target
        if !animated || now.count != target.count { value = target; from = target; elapsed = WowMotion.duration; return }
        from = now; value = now; elapsed = 0
    }
    mutating func step(dt: Double) {
        guard active else { return }
        elapsed = min(WowMotion.duration, elapsed + dt)
        let k = WowMotion.ease(elapsed / WowMotion.duration)
        for i in value.indices where i < to.count && i < from.count { value[i] = from[i] + (to[i] - from[i]) * k }
        if !active { value = to }
    }
}

/// The scene camera of a hero as a uniform-driven zoom: the platter's centre and radius are scaled about a focus point. At zoom 1 it is the identity.
struct WowCam {
    private(set) var zoom = 1.0, fx = 0.5, fy = 0.5
    private var z0 = 1.0, z1 = 1.0, x0 = 0.5, x1 = 0.5, y0 = 0.5, y1 = 0.5, elapsed = WowMotion.cameraDuration
    var moving: Bool { elapsed < WowMotion.cameraDuration }
    var engaged: Bool { zoom != 1 || z1 != 1 }
    static let maxZoom = 1.5
    /// Zoom of a click-to-explain fly-in. The hero subjects now fill about 90% of the scene width, so the old 1.32 pushed the platter past the
    /// card edge; the zoom is the room left (0.97 / fill), never below 1.06.
    static let subjectFill = 0.90
    static let clickZoom = min(1.32, max(1.06, 0.97 / subjectFill))

    /// Fly towards the point (fractions of the view, y from the top). Reduce Motion: it jumps.
    mutating func go(zoom z: Double, fx x: Double, fy y: Double, animated: Bool) {
        z0 = zoom; x0 = fx; y0 = fy
        z1 = min(Self.maxZoom, max(1, z)); x1 = min(1, max(0, x)); y1 = min(1, max(0, y))
        elapsed = animated ? 0 : WowMotion.cameraDuration
        if !animated { zoom = z1; fx = x1; fy = y1 }
    }
    mutating func reset(animated: Bool) { go(zoom: 1, fx: fx, fy: fy, animated: animated) }
    mutating func step(dt: Double) {
        guard moving else { return }
        elapsed = min(WowMotion.cameraDuration, elapsed + dt)
        let k = WowMotion.ease(elapsed / WowMotion.cameraDuration)
        zoom = z0 + (z1 - z0) * k; fx = x0 + (x1 - x0) * k; fy = y0 + (y1 - y0) * k
    }
    func centre(_ c: CGPoint, in size: CGSize) -> CGPoint {
        guard zoom != 1 else { return c }
        let f = CGPoint(x: fx * size.width, y: fy * size.height)
        return CGPoint(x: f.x + (c.x - f.x) * zoom, y: f.y + (c.y - f.y) * zoom)
    }
    func radius(_ r: CGFloat) -> CGFloat { r * zoom }
}
