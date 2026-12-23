import Foundation
import LucidInsight

/// The GPU hero's data mapping (pure, unit-tested). Windows are the apps that really use the GPU (their share of its time), the lit tiles are
/// the busy share of the real core count, the display shows the real refresh rate. Which tile belongs to which app is a picture: macOS does not
/// say which shader core runs what, so the lit tiles are spread out and only their number and their owners' shares are real.
enum GPUHeroMap {
    struct Sheet: Equatable {
        var name: String
        var percent: Double          // share of the whole GPU's time
        var isRest = false
    }
    static let maxSheets = 5

    /// The top four users as they are, and everything else as one window (the part of the busy share nobody is named for).
    static func sheets(apps: [GPUApp], busy: Double) -> [Sheet] {
        var out = apps.filter { $0.percent >= 0.5 }.prefix(maxSheets - 1).map { Sheet(name: $0.name, percent: $0.percent) }
        let rest = busy - out.reduce(0) { $0 + $1.percent }
        if rest >= 1 || (out.isEmpty && busy >= 1) { out.append(Sheet(name: "Everything else", percent: max(0, rest), isRest: true)) }
        return out
    }

    /// Tiles in the order they light up: spread over the array (a stride that is co-prime with the count) so the light is not one block.
    static func order(_ n: Int) -> [Int] {
        guard n > 1 else { return Array(0..<max(0, n)) }
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        let s = [11, 7, 5, 3].first { gcd($0, n) == 1 } ?? 1
        return (0..<n).map { ($0 * s) % n }
    }

    /// Per tile: the owning window (-1 = dark) and the brightness. Lit tiles = busy share of the cores; the last one is partly lit when the share is a fraction.
    static func tiles(cores: Int, busy: Double, sheets: [Sheet]) -> (owner: [Int], level: [Double]) {
        var owner = [Int](repeating: -1, count: cores), level = [Double](repeating: 0, count: cores)
        guard cores > 0, !sheets.isEmpty else { return (owner, level) }
        let litF = min(Double(cores), max(0, busy / 100 * Double(cores)))
        let slots = Int(litF.rounded(.up))
        guard slots > 0 else { return (owner, level) }
        let total = sheets.reduce(0) { $0 + max(0, $1.percent) }
        // largest remainder: every slot goes to a window, in proportion to its share
        var count = [Int](repeating: 0, count: sheets.count)
        if total > 0 {
            let exact = sheets.map { max(0, $0.percent) / total * Double(slots) }
            for i in exact.indices { count[i] = Int(exact[i].rounded(.down)) }
            var left = slots - count.reduce(0, +)
            for i in exact.indices.sorted(by: { exact[$0] - Double(count[$0]) > exact[$1] - Double(count[$1]) }) where left > 0 { count[i] += 1; left -= 1 }
        } else { count[sheets.count - 1] = slots }
        var seq: [Int] = []
        for (i, c) in count.enumerated() { seq += [Int](repeating: i, count: c) }
        let ord = order(cores)
        for (j, o) in seq.enumerated() where j < cores {
            owner[ord[j]] = o
            level[ord[j]] = (j == slots - 1 && litF - Double(slots - 1) < 0.999) ? max(0.25, litF - Double(slots - 1)) : 1
        }
        return (owner, level)
    }
    static func lit(_ level: [Double]) -> Int { level.filter { $0 > 0 }.count }

    /// Grid of the array: columns x rows for a core count (8 x 4 for 32).
    static func grid(_ n: Int) -> (cols: Int, rows: Int) {
        guard n > 0 else { return (1, 1) }
        let cols = max(1, Int(Double(n * 2).squareRoot().rounded(.up)))
        return (cols, (n + cols - 1) / cols)
    }
    static func memFill(used: UInt64?, total: UInt64?) -> Double? {
        guard let used, let total, total > 0 else { return nil }
        return min(1, Double(used) / Double(total))
    }
    /// The panel's refresh rate: what the screen can do at most (ProMotion: 120).
    static func refreshHz(maxFPS: Int?) -> Int { max(1, maxFPS ?? 60) }
    /// Clock as 0...1 of its top speed; nil when it is not measured (the pulse then keeps a calm pace).
    static func clockRatio(_ s: GPUState) -> Double? {
        guard let f = s.freqMHz, let m = s.maxFreqMHz, m > 0 else { return nil }
        return min(1, max(0, f / m))
    }
}
