import Foundation
import LucidCore

// Pure sample-to-sample logic of the Overview (no UI, no clock of its own): what changed between two snapshots, and
// which apps a ranked list shows. The app's OverviewModel only wires these to its views.

public enum OverviewPulse: Sendable, Equatable { case start, exit, spike }

/// Compares each snapshot with the one before: new and gone processes, short-lived runs, CPU spikes.
public struct SampleDiffer: Sendable {
    public static let spikeCores = 0.3
    /// Pulses older than this are not worth playing (the Overview was hidden meanwhile).
    public static let pulseMaxAge: TimeInterval = 5
    public static let pulseLimit = 6

    struct Entry: Sendable { var name: String; var group: String; var cpu: Double? }
    private var prev: [String: Entry] = [:]
    private var seen: [String: Date] = [:]
    private var primed = false
    private var pending: [(id: String, kind: OverviewPulse, at: Date)] = []
    public init() {}

    /// Feeds one snapshot: updates the coalescer (event log). Returns the id of one process per exited name (to pulse at once).
    public mutating func ingest(_ s: Snapshot, now: Date, coalescer: inout EventCoalescer) -> [String] {
        var cur: [String: Entry] = [:]
        cur.reserveCapacity(prev.count + 16)
        for g in s.groups { for p in g.processes { cur[p.id] = Entry(name: p.name, group: g.id, cpu: p.cpuCores) } }
        var exitPulses: [String] = []
        if primed {
            var starts: [String: [String]] = [:], exits: [String: [String]] = [:]
            for (id, v) in cur where prev[id] == nil { starts[v.name, default: []].append(id) }
            for (id, v) in prev where cur[id] == nil { exits[v.name, default: []].append(id) }
            for (name, ids) in starts.sorted(by: { $0.key < $1.key }) {
                let first = ids.min()
                coalescer.start(name: name, count: ids.count, target: first, now: now)
                if let first { pending.append((first, .start, now)) }
            }
            for (name, ids) in exits.sorted(by: { $0.key < $1.key }) {
                let ids = ids.sorted()
                let grp = prev[ids[0]]?.group
                let target = grp.flatMap { g in s.groups.contains { $0.id == g } ? g : nil }
                // Seen alive for no longer than the short-lived limit: one of the runs of a name that keeps coming and going.
                let short = ids.filter { id in seen[id].map { now.timeIntervalSince($0) <= EventCoalescer.shortLived } ?? false }.count
                if short > 0 { coalescer.exit(name: name, count: short, target: target, lifetime: 0, now: now) }
                if ids.count > short { coalescer.exit(name: name, count: ids.count - short, target: target, lifetime: nil, now: now) }
                exitPulses.append(ids[0])
            }
            // A spike needs a real reading in both samples: nil (first sample of a process) is not 0.
            var spikes: [(String, String, Double)] = []
            for (id, v) in cur {
                if let o = prev[id], let a = o.cpu, let b = v.cpu, b - a >= Self.spikeCores { spikes.append((id, v.name, b - a)) }
            }
            for (id, name, d) in spikes.sorted(by: { $0.2 != $1.2 ? $0.2 > $1.2 : $0.0 < $1.0 }).prefix(4) {
                coalescer.spike(name: name, delta: d, target: id, now: now)
                pending.append((id, .spike, now))
            }
        }
        coalescer.expire(now: now)
        // First time each process is seen (only after the first sample, so processes that were already running are not "short-lived").
        if primed { for id in cur.keys where seen[id] == nil && prev[id] == nil { seen[id] = now } }
        if seen.count > cur.count { seen = seen.filter { cur[$0.key] != nil } }
        // Pulses waiting for a page that is not shown: keep only the recent ones, never a backlog.
        pending.removeAll { now.timeIntervalSince($0.at) > Self.pulseMaxAge }
        if pending.count > Self.pulseLimit { pending.removeFirst(pending.count - Self.pulseLimit) }
        prev = cur
        primed = true
        return exitPulses
    }

    /// The pulses to play now (at most `pulseLimit`, none older than `pulseMaxAge`); clears the queue.
    public mutating func takePulses(now: Date) -> [(id: String, kind: OverviewPulse)] {
        defer { pending.removeAll() }
        return pending.filter { now.timeIntervalSince($0.at) <= Self.pulseMaxAge }.suffix(Self.pulseLimit).map { ($0.id, $0.kind) }
    }
    public var pendingCount: Int { pending.count }
}

public struct RankedApp: Equatable, Sendable {
    public let id: String
    public let name: String
    public let bundlePath: String?
    public let value: Double
    public let fraction: Double
    /// Changes only when the row moved up in the ranking (the sample count at that time).
    public let flash: Int
}

/// Top-N lists for the Overview: membership by value, displayed order by `RankHysteresis`, flash on an up-move.
public struct OverviewRanker: Sendable {
    private var hyst: [String: RankHysteresis] = [:]
    private var lastRank: [String: [String: Int]] = [:]
    private var flashes: [String: [String: Int]] = [:]
    private var lastNs: UInt64?
    public private(set) var tick = 0
    public init() {}

    /// Call once per publish. false = this snapshot was already published (the same sample again, for example
    /// after a findings change): do not rank again, or the hysteresis would count one sample twice.
    public mutating func begin(timestampNs: UInt64) -> Bool {
        if lastNs == timestampNs { return false }
        lastNs = timestampNs
        tick += 1
        return true
    }

    public mutating func rank(_ key: String, _ groups: [GroupRecord], value: (GroupRecord) -> Double?,
                              minV: Double, floor: Double, limit: Int, appsOnly: Bool = false) -> [RankedApp] {
        var r: [(GroupRecord, Double)] = []
        for g in groups where !appsOnly || g.kind == .app { if let v = value(g), v > minV { r.append((g, v)) } }
        r.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.name < $1.0.name }
        // Displayed order follows the hysteresis (near ties do not flip); membership follows the values.
        var h = hyst[key] ?? RankHysteresis()
        let order = h.update(r.map { (id: $0.0.id, value: $0.1) }, floor: floor)
        hyst[key] = h
        let byID = Dictionary(r.map { ($0.0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let top = order.prefix(limit).compactMap { byID[$0] }
        let maxV = top.map(\.1).max() ?? 1
        let old = lastRank[key] ?? [:]
        var fl = flashes[key] ?? [:]
        var ranks: [String: Int] = [:]
        var out: [RankedApp] = []
        for (i, (g, v)) in top.enumerated() {
            ranks[g.id] = i
            if let o = old[g.id], i < o { fl[g.id] = tick }
            out.append(RankedApp(id: g.id, name: g.name, bundlePath: g.bundlePath, value: v, fraction: max(0.02, v / maxV), flash: fl[g.id] ?? 0))
        }
        lastRank[key] = ranks
        flashes[key] = fl.filter { ranks[$0.key] != nil }
        return out
    }
}
