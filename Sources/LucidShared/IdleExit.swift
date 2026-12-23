import Foundation

/// Ends the daemon a while after the last client leaves (launchd starts it again on the next connection).
/// Keeps the idle cost at zero and lets a replaced helper binary take effect.
public final class IdleExit: @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.github.bentzi259.lucid.helper.idle")
    private let delay: TimeInterval
    private let onIdle: @Sendable () -> Void
    private var active = 0
    private var generation = 0

    public init(delay: TimeInterval = 30, onIdle: @escaping @Sendable () -> Void = { exit(0) }) {
        self.delay = delay
        self.onIdle = onIdle
    }

    /// Counts the connection before returning, so an idle timer that is already queued cannot fire
    /// between "accepted" and "counted".
    public func opened() { queue.sync { active += 1; generation += 1 } }
    public func closed() { queue.async { self.active -= 1; self.arm() } }
    public func start() { queue.async { self.arm() } }
    /// Waits until everything queued so far has run (tests).
    public func drain() { queue.sync {} }

    private func arm() {  // runs on queue
        generation += 1
        let armed = generation
        queue.asyncAfter(deadline: .now() + delay) {
            if self.active <= 0 && self.generation == armed { self.onIdle() }
        }
    }
}
