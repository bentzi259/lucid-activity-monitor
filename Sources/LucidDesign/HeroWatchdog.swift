import LucidShared
import AppKit
import LucidShared
import QuartzCore

/// A Metal picture host that can rebuild its frame path (display link and drawable size) when it stopped presenting.
@MainActor public protocol HeroRecoverable: AnyObject {
    /// Called when the host is visible but has presented no frame for a while. It must do nothing if it is legitimately at rest
    /// (link paused, Still) and otherwise recreate its display link and reset its drawable size.
    func watchdogRecover()
    /// False while the host deliberately presents nothing (display link paused at rest, Still, cannot render yet). The watchdog then neither
    /// counts nor logs a stall: a resting picture is not a stuck one. True means the host wants frames, so none for a while is a real stall.
    var watchdogExpectsFrames: Bool { get }
}

public extension HeroRecoverable { var watchdogExpectsFrames: Bool { true } }

/// Every renderer reports each frame it submits here (replacing the direct PerfLog hook). Once a second, a host that is on screen but has
/// submitted nothing for 1.2 s is asked to recover, so a stuck picture comes back by itself instead of staying frozen.
public enum HeroWatchdog {
    private struct Entry { weak var layer: CAMetalLayer?; var last: Double; var visibleSince: Double? }
    private static let lock = NSLock()
    // `entries` and `_recoveries` are only touched with `lock` held; `timer` only on the main thread.
    nonisolated(unsafe) private static var entries: [ObjectIdentifier: Entry] = [:]
    nonisolated(unsafe) private static var timer: Timer?
    nonisolated(unsafe) private static var _recoveries = 0
    public static var recoveries: Int { lock.lock(); defer { lock.unlock() }; return _recoveries }
    public static let stallAfter = 1.2
    /// The timer ticks every second. A tick later than this after the previous one means the whole process was not running (system or display
    /// sleep, App Nap coalescing, a main-thread hang): no picture presented either, so nobody is "stuck" and nothing is recovered.
    public static let suspendGap = 2.5
    nonisolated(unsafe) private static var lastCheck: Double?
    /// Called (main thread) each time a stalled picture is asked to rebuild; the app counts it as a problem event for its anonymous reports.
    nonisolated(unsafe) public static var onRecovery: (() -> Void)?

    /// From a renderer's draw (main thread), just before it presents.
    public static func present(_ d: CAMetalDrawable, layer: CAMetalLayer) {
        assert(Thread.isMainThread, "HeroWatchdog.present is called from the main thread")
        record(layer: layer, at: CACurrentMediaTime())
        if timer == nil { DispatchQueue.main.async { start() } }
        PerfLog.present(d, layer: layer)
    }

    /// Notes that `layer` presented a frame at `now`.
    static func record(layer: CAMetalLayer, at now: Double) {
        lock.lock(); entries[ObjectIdentifier(layer)] = Entry(layer: layer, last: now, visibleSince: entries[ObjectIdentifier(layer)]?.visibleSince); lock.unlock()
    }

    /// A host was thrown away (see MetalHostSwap): stop tracking its layer.
    public static func forget(_ layer: CAMetalLayer) { lock.lock(); entries[ObjectIdentifier(layer)] = nil; lock.unlock() }

    @MainActor private static func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { check() } }
        RunLoop.main.add(t, forMode: .common); timer = t
    }

    /// Whether a host is on screen: its window is visible and nothing above it hides it.
    @MainActor static func isOnScreen(_ host: NSView) -> Bool {
        host.window?.occlusionState.contains(.visible) == true && !host.isHiddenOrHasHiddenAncestor
    }

    /// `onScreen` is replaceable so tests can run without a window on screen.
    @MainActor static func check(now: Double = CACurrentMediaTime(), onScreen: @MainActor (NSView) -> Bool = isOnScreen) {
        let gap = lastCheck.map { now - $0 } ?? 0
        lastCheck = now
        lock.lock()
        if gap > suspendGap { for k in entries.keys { entries[k]?.last = now; entries[k]?.visibleSince = nil } }   // everything starts a fresh grace period
        var list: [(ObjectIdentifier, CAMetalLayer, Double)] = []
        for (k, e) in entries { if let l = e.layer { list.append((k, l, e.last)) } else { entries[k] = nil } }
        lock.unlock()
        for (k, layer, last0) in list {
            // A stall is time spent VISIBLE without a frame: a picture that was away for a minute and just came back has an old `last`, not a stall.
            let host = layer.delegate as? NSView
            let vis = host.map(onScreen) ?? false
            lock.lock()
            if vis { if entries[k]?.visibleSince == nil { entries[k]?.visibleSince = now } } else { entries[k]?.visibleSince = nil }
            let since = entries[k]?.visibleSince ?? now
            lock.unlock()
            let last = max(last0, since)
            guard vis, now - last > stallAfter else { continue }
            guard let host, let owner = host.superview as? HeroRecoverable else { continue }
            // A deliberate pause is not a stall; the clock restarts so the first frames after it get the full grace period.
            guard owner.watchdogExpectsFrames else { lock.lock(); entries[k]?.last = now; lock.unlock(); continue }
            lock.lock(); entries[k]?.last = now; _recoveries += 1; lock.unlock()   // at most once per stall window
            PerfLog.note("watchdog: \(type(of: owner)) presented nothing for \(Int((now - last) * 1000)) ms, recovering")
            LucidLog.warning(.watchdogRebuild, in: .app, "\(type(of: owner)) stalled")
            onRecovery?()
            owner.watchdogRecover()
        }
    }
}
