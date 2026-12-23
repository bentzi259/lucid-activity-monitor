import AppKit
import QuartzCore

/// Debug-only frame and stall logger (LUCID_PERF_LOG=1). Off: every entry point returns at once.
/// Per hero it logs, every 5 s window: frame intervals between PRESENTED frames (p50, p95, max, count over 33 ms), plus the time from
/// the page switch and from the view going live to its first presented frame, and any main-thread stall over 50 ms.
/// Output goes to stderr, or to the file named by LUCID_PERF_FILE.
public enum PerfLog {
    public static let enabled = ProcessInfo.processInfo.environment["LUCID_PERF_LOG"] == "1"
    fileprivate static let lock = NSLock()
    nonisolated(unsafe) private static var last: [ObjectIdentifier: Double] = [:]
    nonisolated(unsafe) private static var names: [ObjectIdentifier: String] = [:]
    nonisolated(unsafe) private static var win: [String: [Double]] = [:]
    nonisolated(unsafe) private static var pendingShown: [String: Double] = [:]
    nonisolated(unsafe) private static var pagePending: [String: Double] = [:]
    nonisolated(unsafe) private static var pageAt = 0.0, pageName = ""
    nonisolated(unsafe) private static var started = false
    nonisolated(unsafe) private static var out: FileHandle?
    nonisolated(unsafe) private static var observer: CFRunLoopObserver?
    nonisolated(unsafe) private static var loopStart = 0.0, busy = 0.0, iters = 0, lastFlush = 0.0

    fileprivate static func emit(_ s: String) {
        let line = String(format: "%.3f ", CACurrentMediaTime()) + s + "\n"
        if let o = out { o.write(Data(line.utf8)) } else { FileHandle.standardError.write(Data(line.utf8)) }
    }

    /// Call once, from the main thread, at launch.
    public static func start() {
        guard enabled, !started else { return }
        started = true
        if let raw = ProcessInfo.processInfo.environment["LUCID_PERF_FILE"], let p = SafeOutput.checked(raw, for: "LUCID_PERF_FILE") {
            FileManager.default.createFile(atPath: p, contents: nil); out = FileHandle(forWritingAtPath: p)
        }
        emit("start")
        traceLayers()
        let obs = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, a in
            let now = CACurrentMediaTime()
            if a == .afterWaiting { loopStart = now }
            else if loopStart > 0, { busy += now - loopStart; iters += 1; return now - loopStart > 0.05 }() { emit(String(format: "stall ms=%.0f page=%@", (now - loopStart) * 1000, pageName)) }
        }
        observer = obs
        CFRunLoopAddObserver(CFRunLoopGetMain(), obs, .commonModes)
        let t = Timer(timeInterval: 5, repeats: true) { _ in flush() }
        RunLoop.main.add(t, forMode: .common)
    }

    public static func note(_ s: String) { if enabled { emit(s) } }

    /// A page switch (ShellController.show).
    public static func page(_ name: String) {
        guard enabled else { return }
        lock.lock(); pageAt = CACurrentMediaTime(); pageName = name; lock.unlock()
        emit("page \(name)")
    }

    /// A hero went live (visible). The next presented frame reports the delay.
    @MainActor public static func shown(_ v: NSView) {
        guard enabled else { return }
        let n = String(describing: type(of: v)), now = CACurrentMediaTime()
        lock.lock(); pendingShown[n] = now; pagePending[n] = pageAt; lock.unlock()
    }

    private static func name(for layer: CALayer) -> String {
        let id = ObjectIdentifier(layer)
        lock.lock(); let known = names[id]; lock.unlock()
        if let n = known { return n }
        var n = "?"
        if let host = layer.delegate as? NSView { n = String(describing: type(of: host.superview ?? host)) }
        lock.lock(); names[id] = n; lock.unlock()
        return n
    }

    /// Hooks the drawable's presented time. Main thread, from every renderer's draw.
    public static func present(_ d: CAMetalDrawable, layer: CAMetalLayer) {
        guard enabled else { return }
        let n = name(for: layer)
        d.addPresentedHandler { dr in
            let t = dr.presentedTime > 0 ? dr.presentedTime : CACurrentMediaTime()
            lock.lock()
            let id = ObjectIdentifier(layer)
            var firstMsg: String?
            if let s = pendingShown.removeValue(forKey: n) {
                let p = pagePending.removeValue(forKey: n) ?? 0
                firstMsg = String(format: "first %@ sinceShown=%.0fms sincePage=%.0fms", n, (t - s) * 1000, p > 0 ? (t - p) * 1000 : -1)
            }
            if let l = last[id] {
                let dt = t - l
                if dt < 1.0 { win[n, default: []].append(dt * 1000) }
                else { win[n, default: []].append(-dt * 1000) }   // negative = a pause, reported apart
            }
            last[id] = t
            lock.unlock()
            if let m = firstMsg { emit(m) }
        }
    }

    public static func flush() {
        let now = CACurrentMediaTime()
        if lastFlush > 0 { emit(String(format: "main busy=%.1f%% iters=%d page=%@", busy / (now - lastFlush) * 100, iters, pageName)) }
        busy = 0; iters = 0; lastFlush = now
        flushLayers()
        lock.lock(); let w = win; win = [:]; lock.unlock()
        for (n, v) in w.sorted(by: { $0.key < $1.key }) {
            let a = v.filter { $0 >= 0 }.sorted(), gaps = v.filter { $0 < 0 }.count
            guard !a.isEmpty else { emit("frames \(n) n=0 gaps=\(gaps)"); continue }
            func q(_ p: Double) -> Double { a[min(a.count - 1, Int(Double(a.count) * p))] }
            emit(String(format: "frames %@ n=%d p50=%.1f p95=%.1f max=%.1f over33=%d gaps=%d page=%@", n, a.count, q(0.5), q(0.95), a.last!, a.filter { $0 > 33 }.count, gaps, pageName))
        }
    }
}

// MARK: - layer redraw tracing (LUCID_PERF_LAYERS=1): which CALayers are redrawn on the CPU, and how often
extension PerfLog {
    nonisolated(unsafe) static var layerCounts: [String: Int] = [:]
    static let layersOn = enabled && ProcessInfo.processInfo.environment["LUCID_PERF_LAYERS"] == "1"

    public static func traceLayers() {
        guard layersOn else { return }
        // Which layers are marked for CPU redraw, and how often (setNeedsDisplay / setNeedsDisplayInRect:).
        for (selName, isRect) in [("setNeedsDisplay", false), ("setNeedsDisplayInRect:", true)] {
            guard let m = class_getInstanceMethod(CALayer.self, NSSelectorFromString(selName)) else { continue }
            let orig = method_getImplementation(m)
            func note(_ obj: AnyObject) {
                guard let l = obj as? CALayer else { return }
                var o = l.frame.origin, p = l.superlayer; while let q = p, q.superlayer != nil { o.x += q.frame.origin.x; o.y += q.frame.origin.y; p = q.superlayer }
                let key = "\(type(of: l)) \(Int(l.bounds.width))x\(Int(l.bounds.height)) at \(Int(o.x)),\(Int(o.y)) del=\(l.delegate.map { String(describing: type(of: $0)) } ?? "-")"
                lock.lock(); layerCounts[key, default: 0] += 1; lock.unlock()
            }
            if isRect {
                typealias Fn = @convention(c) (AnyObject, Selector, CGRect) -> Void
                let f = unsafeBitCast(orig, to: Fn.self)
                let sel = NSSelectorFromString(selName)
                let blk: @convention(block) (AnyObject, CGRect) -> Void = { o, r in note(o); f(o, sel, r) }
                method_setImplementation(m, imp_implementationWithBlock(blk))
            } else {
                typealias Fn = @convention(c) (AnyObject, Selector) -> Void
                let f = unsafeBitCast(orig, to: Fn.self)
                let sel = NSSelectorFromString(selName)
                let blk: @convention(block) (AnyObject) -> Void = { o in note(o); f(o, sel) }
                method_setImplementation(m, imp_implementationWithBlock(blk))
            }
        }
    }

    static func flushLayers() {
        guard layersOn else { return }
        lock.lock(); let c = layerCounts; layerCounts = [:]; lock.unlock()
        for (k, v) in c.sorted(by: { $0.value > $1.value }).prefix(8) where v > 3 { emit("redraw \(v)x \(k)") }
    }
}
