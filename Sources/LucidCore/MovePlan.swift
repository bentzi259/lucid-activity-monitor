/// Plans the row moves that turn one order of a list into another order of the same elements, so a table can
/// re-sort by moving its rows instead of reloading them. A reload throws away every visible row view and makes
/// new ones; a move keeps them (the reload on each 2 s re-sort was the largest single part of the
/// main-thread work in the Apps and Processes views).
public enum MovePlan {
    public struct Move: Equatable, Sendable {
        public var from: Int
        public var to: Int
    }

    /// The moves, in order. Each move uses the list as it stands after the moves before it, and `to` is the
    /// element's index after the move (remove, then insert): the NSTableView / NSOutlineView `moveRow` rule.
    /// Elements on a longest increasing subsequence stay where they are, so the number of moves is the smallest
    /// possible: `count - LIS`. Returns nil when the lists do not hold the same elements, each once.
    public static func moves<ID: Hashable>(from old: [ID], to new: [ID]) -> [Move]? {
        guard old.count == new.count else { return nil }
        var oldIndex = [ID: Int](minimumCapacity: old.count)
        for (i, id) in old.enumerated() where oldIndex.updateValue(i, forKey: id) != nil { return nil }
        var seq: [Int] = []
        seq.reserveCapacity(new.count)
        var seen = Set<ID>(minimumCapacity: new.count)
        for id in new {
            guard let i = oldIndex[id], seen.insert(id).inserted else { return nil }
            seq.append(i)
        }
        let keep = increasingKeepMask(seq)
        var out: [Move] = []
        var w = old
        for i in new.indices where !keep[i] {
            let id = new[i]
            guard let j = w.firstIndex(of: id) else { return nil }
            // Put it right after the element that comes before it in the new order. Earlier elements are
            // already in their final relative order, so this never needs to move it again.
            var dest = 0
            if i > 0 {
                guard let k = w.firstIndex(of: new[i - 1]) else { return nil }
                dest = k + 1
                if j < dest { dest -= 1 }
            }
            if j != dest {
                w.remove(at: j)
                w.insert(id, at: dest)
                out.append(Move(from: j, to: dest))
            }
        }
        return out
    }

    /// Marks one longest strictly increasing subsequence of `a` (patience sorting, O(n log n)).
    static func increasingKeepMask(_ a: [Int]) -> [Bool] {
        var tails: [Int] = []
        var prev = [Int](repeating: -1, count: a.count)
        for i in a.indices {
            var lo = 0, hi = tails.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if a[tails[mid]] < a[i] { lo = mid + 1 } else { hi = mid }
            }
            if lo > 0 { prev[i] = tails[lo - 1] }
            if lo == tails.count { tails.append(i) } else { tails[lo] = i }
        }
        var mask = [Bool](repeating: false, count: a.count)
        var k = tails.last ?? -1
        while k >= 0 { mask[k] = true; k = prev[k] }
        return mask
    }
}
