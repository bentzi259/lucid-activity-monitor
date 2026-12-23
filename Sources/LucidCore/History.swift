import Foundation

/// Ring buffers of recent values: one per group id and process id, all Metrics interleaved in one flat
/// buffer, 300 values per metric (one per second). Thread-safe so charts can read while the sampler writes.
///
/// Cost notes (measured with `LucidBench bench --ablate`): the first version built a [String: [Float]]
/// per pass and did one dictionary lookup per id per metric (~5,000 string hashes per second). This one
/// does one in-place dictionary access per id and allocates nothing per pass once the rings exist.
final class HistoryStore: @unchecked Sendable {
    static let capacity = 300
    static let metrics: Int = {
        // `Ring.push` writes a fixed tuple of 6 values: a new Metric needs a new slot there.
        precondition(Metric.allCases.count == 6, "HistoryStore.Ring.push writes 6 metrics")
        return Metric.allCases.count   // cpu, memory, energy, gpu, disk, network
    }()

    private struct Ring {
        var buf: [Float] = []
        var count = 0
        var head = 0          // next write slot
        var generation = 0    // last push generation that touched this id

        mutating func push(_ v: (Float, Float, Float, Float, Float, Float), slots: Int, generation gen: Int) {
            generation = gen
            if buf.isEmpty { buf = [Float](repeating: 0, count: HistoryStore.capacity * HistoryStore.metrics) }
            for _ in 0..<slots {
                let b = head * HistoryStore.metrics
                buf[b] = v.0; buf[b + 1] = v.1; buf[b + 2] = v.2; buf[b + 3] = v.3; buf[b + 4] = v.4; buf[b + 5] = v.5
                head = (head + 1) % HistoryStore.capacity
                if count < HistoryStore.capacity { count += 1 }
            }
        }

        func last(_ n: Int, metric m: Int) -> [Float] {
            let take = min(n, count)
            guard take > 0 else { return [] }
            var out = [Float]()
            out.reserveCapacity(take)
            var i = (head - take + HistoryStore.capacity) % HistoryStore.capacity
            for _ in 0..<take {
                out.append(buf[i * HistoryStore.metrics + m])
                i = (i + 1) % HistoryStore.capacity
            }
            return out
        }
    }

    private let lock = NSLock()
    private var rings: [String: Ring] = [:]
    private var lastPushNs: UInt64 = 0
    private var generation = 0

    private static func index(_ m: Metric) -> Int { Metric.allCases.firstIndex(of: m)! }

    /// How many one-second slots to fill (1 normally, more after a gap, capped at 10), or 0 to skip
    /// a pass that comes less than ~1 s after the last push.
    func slots(at ns: UInt64) -> Int {
        lock.lock(); defer { lock.unlock() }
        if lastPushNs == 0 { return 1 }
        let gap = Double(ns &- lastPushNs) / 1e9
        if gap < 0.9 { return 0 }
        return min(10, max(1, Int(gap + 0.3)))
    }

    /// Records one sample per id. `fill` calls `add(id, cpu, memory, energy, gpu, disk, network)` for every
    /// live id (Metric.allCases order). Ids that `fill` does not add are dropped.
    func push(slots: Int, at ns: UInt64,
              _ fill: (_ add: (String, Float, Float, Float, Float, Float, Float) -> Void) -> Void) {
        lock.lock(); defer { lock.unlock() }
        lastPushNs = ns
        generation &+= 1
        let gen = generation
        var touched = 0
        fill { id, cpu, mem, en, gpu, disk, net in
            rings[id, default: Ring()].push((cpu, mem, en, gpu, disk, net), slots: slots, generation: gen)
            touched += 1
        }
        if rings.count > touched {
            rings = rings.filter { $0.value.generation == gen }
        }
    }

    func series(id: String, metric: Metric, seconds: Int) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        return rings[id]?.last(seconds, metric: Self.index(metric)) ?? []
    }

    var idCount: Int { lock.lock(); defer { lock.unlock() }; return rings.count }
}
