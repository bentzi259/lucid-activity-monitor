import Testing
import LucidCore

private func apply(_ moves: [MovePlan.Move], to list: [Int]) -> [Int] {
    var w = list
    for m in moves { let x = w.remove(at: m.from); w.insert(x, at: m.to) }
    return w
}

/// Independent O(n^2) longest strictly increasing subsequence length.
private func lisLength(_ a: [Int]) -> Int {
    guard !a.isEmpty else { return 0 }
    var best = [Int](repeating: 1, count: a.count)
    for i in a.indices { for j in 0..<i where a[j] < a[i] { best[i] = max(best[i], best[j] + 1) } }
    return best.max()!
}

@Test func movePlanSmallCases() {
    #expect(MovePlan.moves(from: [Int](), to: [])! == [])
    #expect(MovePlan.moves(from: [1, 2, 3], to: [1, 2, 3])! == [])
    // one element from the top to the bottom is one move, not three
    let m = MovePlan.moves(from: [1, 2, 3, 4], to: [2, 3, 4, 1])!
    #expect(m.count == 1)
    #expect(apply(m, to: [1, 2, 3, 4]) == [2, 3, 4, 1])
    // the case that breaks "move to target index" (an unprocessed mover sits in front)
    let m2 = MovePlan.moves(from: [9, 8, 7], to: [7, 8, 9])!
    #expect(apply(m2, to: [9, 8, 7]) == [7, 8, 9])
    #expect(m2.count == 2)
}

@Test func movePlanRejectsDifferentElements() {
    #expect(MovePlan.moves(from: [1, 2, 3], to: [1, 2]) == nil)
    #expect(MovePlan.moves(from: [1, 2, 3], to: [1, 2, 4]) == nil)
    #expect(MovePlan.moves(from: [1, 1, 2], to: [1, 2, 1]) == nil)
    #expect(MovePlan.moves(from: [1, 2, 3], to: [1, 1, 2]) == nil)
}

@Test func movePlanRandomPermutationsAreCorrectAndMinimal() {
    var rng = SplitMix(seed: 0x5EED)
    for n in 0...40 {
        for _ in 0..<60 {
            let old = Array(0..<n).shuffled(using: &rng)
            var new = old
            // mostly near-sorted changes (what a re-sort by CPU looks like), sometimes a full shuffle
            if rng.next() % 4 == 0 { new.shuffle(using: &rng) } else {
                for _ in 0..<Int(rng.next() % 4) where n > 1 {
                    let a = Int(rng.next() % UInt64(n)), b = Int(rng.next() % UInt64(n))
                    new.swapAt(a, b)
                }
            }
            guard let m = MovePlan.moves(from: old, to: new) else { Issue.record("nil for a permutation"); return }
            #expect(apply(m, to: old) == new)
            let pos = Dictionary(uniqueKeysWithValues: old.enumerated().map { ($1, $0) })
            #expect(m.count == n - lisLength(new.map { pos[$0]! }))
        }
    }
}

@Test func movePlanLargeNearSortedIsCheap() {
    // 750 rows (the Processes view), 20 swaps: far fewer moves than rows
    var rng = SplitMix(seed: 42)
    let old = Array(0..<750)
    var new = old
    for _ in 0..<20 { new.swapAt(Int(rng.next() % 750), Int(rng.next() % 750)) }
    let m = MovePlan.moves(from: old, to: new)!
    #expect(apply(m, to: old) == new)
    #expect(m.count <= 40)
}

private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
