import Foundation

// Pure logic behind the Overview page (no UI, no clock of its own): stable top lists and a calm event log.

/// Keeps a top list from flickering. Items are re-sorted by value, but an item moves above the one ahead of it only when
/// it beats it by more than `relative` (and by more than `floor` in absolute terms), or when it was ahead of it in
/// `confirm` consecutive samples. An item that enters the list is placed at its true position at once; one that leaves
/// is dropped at once.
public struct RankHysteresis: Sendable {
    public static let relative = 0.15
    public static let confirm = 2
    private var order: [String] = []
    private var streak: [String: Int] = [:]
    public init() {}

    /// `items` in true order (value descending, ties by name). Returns every id in displayed order.
    public mutating func update(_ items: [(id: String, value: Double)], floor: Double) -> [String] {
        var v: [String: Double] = [:]
        v.reserveCapacity(items.count)
        for it in items where v[it.id] == nil { v[it.id] = it.value }
        var kept = order.filter { v[$0] != nil }
        var known = Set(kept)
        for it in items where !known.contains(it.id) {
            known.insert(it.id)
            let idx = kept.firstIndex { v[$0]! < it.value } ?? kept.count
            kept.insert(it.id, at: idx)
        }
        // Count the samples in which an item has been ahead of the one displayed above it.
        var st: [String: Int] = [:]
        if kept.count > 1 {
            for i in 1..<kept.count where v[kept[i]]! > v[kept[i - 1]]! { st[kept[i]] = (streak[kept[i]] ?? 0) + 1 }
        }
        var changed = kept.count > 1
        var passes = 0
        while changed && passes <= kept.count {
            changed = false; passes += 1
            for i in 1..<kept.count {
                let a = kept[i - 1], b = kept[i]
                let va = v[a]!, vb = v[b]!
                guard vb > va else { continue }
                if (vb > va * (1 + Self.relative) && vb - va > floor) || (st[b] ?? 0) >= Self.confirm {
                    kept.swapAt(i - 1, i); st[a] = 0; st[b] = 0; changed = true
                }
            }
        }
        order = kept
        streak = st
        return kept
    }
}

public enum EventKind: Sendable {
    case start, exit, spike, churn
    /// Power notes from the battery feature (charger connected, unplugged, slowed by heat): the title says it all.
    case powerIn, powerOut, powerWarn
}

/// What SwiftUI lays out: changes only when a new distinct row appears, one disappears, or a start row turns into churn.
public struct EventRow: Identifiable, Equatable, Sendable {
    public let id: Int
    public var kind: EventKind
    public let name: String
}

/// What changes while a row exists (count, time, size of the spike): shown through a live value, never a rebuild.
public struct EventText: Equatable, Sendable {
    public var kind: EventKind
    public var count: Int
    public var spike: Double
    public var at: Date

    public var detail: String {
        let n = count > 1 ? " \u{00D7}\(count)" : ""
        switch kind {
        case .start: return "started" + n
        case .exit: return "exited" + n
        case .spike: return String(format: "+%.1f cores", spike) + n
        case .churn: return "\u{00B7} \(count) short-lived run\(count == 1 ? "" : "s")"
        case .powerIn, .powerOut, .powerWarn: return ""
        }
    }
}

/// One row per (kind, name). A process that started and exited within `shortLived` seconds, or a name that keeps
/// repeating, is moved from the start row into the churn row ("sleep \u{00B7} 7 short-lived runs") instead of adding rows.
/// Each row keeps the time of every event in it, so its count covers only the last `window` seconds.
public struct EventCoalescer: Sendable {
    public static let shortLived: TimeInterval = 6
    public static let window: TimeInterval = 60
    public static let maxRows = 80
    private static let maxStamps = 1000
    public private(set) var rows: [EventRow] = []          // newest first
    public private(set) var texts: [Int: EventText] = [:]
    public private(set) var targets: [Int: String] = [:]
    private var stamps: [Int: [Date]] = [:]
    /// Starts of a name that already churns: held back (not shown) until they outlive `shortLived`, so a name that
    /// comes and goes every sample does not make a start row blink in and out.
    private var held: [String: [(count: Int, target: String?, at: Date)]] = [:]
    private var nextID = 0
    public init() {}

    private func find(_ k: EventKind, _ name: String) -> Int? { rows.firstIndex { $0.kind == k && $0.name == name } }

    private mutating func add(_ id: Int, _ n: Int, now: Date) {
        var st = stamps[id] ?? []
        st.append(contentsOf: repeatElement(now, count: max(0, n)))
        if st.count > Self.maxStamps { st.removeFirst(st.count - Self.maxStamps) }
        stamps[id] = st
        texts[id]!.count = st.count; texts[id]!.at = now
    }

    private mutating func insert(_ k: EventKind, _ name: String, count: Int, spike: Double = 0, target: String?, now: Date) {
        let id = nextID; nextID += 1
        rows.insert(EventRow(id: id, kind: k, name: name), at: 0)
        texts[id] = EventText(kind: k, count: 0, spike: spike, at: now)
        add(id, count, now: now)
        if let target { targets[id] = target }
        if rows.count > Self.maxRows { for r in rows.suffix(rows.count - Self.maxRows) { drop(r.id) }; rows.removeLast(rows.count - Self.maxRows) }
    }
    private mutating func drop(_ id: Int) { texts[id] = nil; targets[id] = nil; stamps[id] = nil }

    /// A power note always gets its own fresh row (they are rare and each one matters).
    public mutating func note(_ kind: EventKind, title: String, now: Date) {
        insert(kind, title, count: 1, target: nil, now: now)
    }

    public mutating func start(name: String, count: Int, target: String?, now: Date) {
        if find(.churn, name) != nil { held[name, default: []].append((count, target, now)); return }
        showStart(name: name, count: count, target: target, now: now)
    }

    private mutating func showStart(name: String, count: Int, target: String?, now: Date) {
        if let i = find(.start, name) {
            let id = rows[i].id
            add(id, count, now: now)
            if let target { targets[id] = target }
        } else { insert(.start, name, count: count, target: target, now: now) }
    }

    /// `lifetime` = seconds the process was seen alive (nil when unknown, e.g. it was already running at launch).
    public mutating func exit(name: String, count: Int, target: String?, lifetime: TimeInterval?, now: Date) {
        if let l = lifetime, l <= Self.shortLived {
            // These runs were counted as starts: take them back from the held starts first, then from the start row,
            // and move them into the churn row (later starts that keep running still show as starts).
            var left = count
            if var h = held[name] {
                while left > 0, !h.isEmpty {
                    let take = min(left, h[0].count); left -= take; h[0].count -= take
                    if h[0].count == 0 { h.removeFirst() }
                }
                held[name] = h.isEmpty ? nil : h
            }
            if left > 0, let i = find(.start, name) {
                let id = rows[i].id
                var st = stamps[id] ?? []
                st.removeLast(min(left, st.count))
                if st.isEmpty { drop(id); rows.remove(at: i) } else { stamps[id] = st; texts[id]!.count = st.count }
            }
            if let i = find(.churn, name) {
                add(rows[i].id, count, now: now)
            } else { insert(.churn, name, count: count, target: target, now: now) }
        } else if let i = find(.exit, name) {
            let id = rows[i].id
            add(id, count, now: now)
            if let target { targets[id] = target }
        } else { insert(.exit, name, count: count, target: target, now: now) }
    }

    public mutating func spike(name: String, delta: Double, target: String?, now: Date) {
        if let i = find(.spike, name) {
            let id = rows[i].id
            add(id, 1, now: now); texts[id]!.spike = max(texts[id]!.spike, delta)
            if let target { targets[id] = target }
        } else { insert(.spike, name, count: 1, spike: delta, target: target, now: now) }
    }

    /// Drops events older than the window; a row with no event left goes away, the others show their count in the window.
    public mutating func expire(now: Date) {
        // Held starts that outlived `shortLived` are real starts: show them now, stamped with their start time.
        for (name, h) in held {
            let due = h.filter { now.timeIntervalSince($0.at) > Self.shortLived }
            guard !due.isEmpty else { continue }
            for d in due { showStart(name: name, count: d.count, target: d.target, now: d.at) }
            let rest = h.filter { now.timeIntervalSince($0.at) <= Self.shortLived }
            held[name] = rest.isEmpty ? nil : rest
        }
        var dead = Set<Int>()
        for r in rows {
            let id = r.id
            let st = (stamps[id] ?? []).filter { now.timeIntervalSince($0) <= Self.window }
            if st.isEmpty { dead.insert(id); continue }
            if st.count != texts[id]?.count { stamps[id] = st; texts[id]?.count = st.count }
        }
        guard !dead.isEmpty else { return }
        for id in dead { drop(id) }
        rows.removeAll { dead.contains($0.id) }
    }
}
