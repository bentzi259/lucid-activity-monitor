import Foundation

/// Where the window is: the page and the selected row. Two pushes of the same place count as one.
struct NavState: Equatable {
    var kind: ViewKind
    var selectedID: String?
}

/// Back / Forward history (Finder, Safari). Pure value type; the shell restores the states.
struct NavHistory {
    /// Older places are dropped: Back through a day of row clicks is not useful, and the list must not grow without bound.
    static let limit = 100
    private(set) var entries: [NavState] = []
    private(set) var index = -1

    var current: NavState? { entries.indices.contains(index) ? entries[index] : nil }
    var canGoBack: Bool { index > 0 }
    var canGoForward: Bool { index >= 0 && index < entries.count - 1 }

    /// A new place. Same as the current one: ignored. Otherwise it drops everything ahead (the forward list).
    @discardableResult
    mutating func push(_ s: NavState) -> Bool {
        if s == current { return false }
        entries.removeSubrange((index + 1)...)
        entries.append(s)
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        index = entries.count - 1
        return true
    }

    /// The current entry changed in place (for example the row selected on the same page): no new entry.
    mutating func replaceCurrent(_ s: NavState) {
        if index >= 0 { entries[index] = s } else { _ = push(s) }
    }

    mutating func back() -> NavState? {
        guard canGoBack else { return nil }
        index -= 1
        return entries[index]
    }

    mutating func forward() -> NavState? {
        guard canGoForward else { return nil }
        index += 1
        return entries[index]
    }
}
