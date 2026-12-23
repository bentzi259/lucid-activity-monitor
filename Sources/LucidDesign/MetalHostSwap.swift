import AppKit
import QuartzCore

/// Gives a Metal host's memory back for real: a CAMetalLayer keeps its last drawable (an IOSurface) as `contents` for as long as the layer
/// lives, and neither `contents = nil` (blank pictures, a 1 s first `nextDrawable`) nor `device = nil` (a black picture) can be used to drop it.
/// So `release()` throws the whole host view away and puts a brand-new one in the same place; the old layer and its surfaces are freed.
@MainActor public enum MetalHostSwap {
    /// Replaces `old` by `new` in `old`'s superview: same frame, autoresizing, visibility and z-order slot (right above `old`, so the labels and
    /// overlays above it stay above). Layer geometry (contentsScale, drawableSize) is carried over. The old host is detached and forgotten by the
    /// watchdog. Returns `new`; if `old` is not installed, `new` is returned untouched.
    @discardableResult
    public static func replace<V: NSView>(_ old: V, with new: V) -> V {
        guard let parent = old.superview else { return new }
        new.frame = old.frame; new.autoresizingMask = old.autoresizingMask; new.isHidden = old.isHidden
        if let o = old.layer as? CAMetalLayer, let n = new.layer as? CAMetalLayer {
            n.contentsScale = o.contentsScale; n.drawableSize = o.drawableSize
        }
        parent.addSubview(new, positioned: .above, relativeTo: old)
        if let o = old.layer as? CAMetalLayer { HeroWatchdog.forget(o) }
        old.removeFromSuperview()
        return new
    }
}
