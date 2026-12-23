import Foundation

/// Holds NotificationCenter block-observer tokens and removes them when the owner goes away.
/// `removeObserver(self, name:)` does nothing for the block API: only the returned token can remove the observer,
/// so an owner that re-registers (a view that moves to another window, a page that appears again) must give the old token back first.
final class ObserverBag: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: NSObjectProtocol] = [:]
    private let center: NotificationCenter

    init(center: NotificationCenter = .default) { self.center = center }
    deinit { removeAll() }

    var count: Int { lock.lock(); defer { lock.unlock() }; return tokens.count }

    /// Registers a block observer under `slot`. An observer already in that slot is removed first.
    func set(_ slot: String, name: Notification.Name, object: Any? = nil, using block: @escaping @Sendable (Notification) -> Void) {
        let token = center.addObserver(forName: name, object: object, queue: .main, using: block)
        lock.lock(); let old = tokens.updateValue(token, forKey: slot); lock.unlock()
        if let old { center.removeObserver(old) }
    }

    func remove(_ slot: String) {
        lock.lock(); let old = tokens.removeValue(forKey: slot); lock.unlock()
        if let old { center.removeObserver(old) }
    }

    func removeAll() {
        lock.lock(); let all = tokens; tokens = [:]; lock.unlock()
        for t in all.values { center.removeObserver(t) }
    }
}
