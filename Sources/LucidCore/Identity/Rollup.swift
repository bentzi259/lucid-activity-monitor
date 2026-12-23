import Foundation

/// Which number a ranking is by.
public enum RollupMetric: Sendable { case cpu, memory, energy }

/// What the biggest named parts of one app are (Overview "Using the most" second line and tooltip).
public enum IdentityRollup {
    public struct Contributor: Sendable, Equatable {
        public var title: String
        public var value: Double
        public var count: Int
    }

    /// Below this a part is not worth naming (same floors as the Overview ranking).
    static func floor(_ m: RollupMetric) -> Double {
        switch m { case .cpu: return 0.02; case .memory: return Double(32 << 20); case .energy: return 0.02 }
    }

    /// The processes of `group` that have an identity, summed per label (two processes with the same Claude session or
    /// the same title are one entry), biggest first by `metric`. Parts under the floor are left out.
    public static func contributors(of group: GroupRecord, ids: IdentityView, metric: RollupMetric) -> [Contributor] {
        guard ids.hasAnything else { return [] }
        var byKey: [String: Contributor] = [:]
        for p in group.processes {
            guard let i = ids.identity(pid: p.pid, startSec: p.startSec) else { continue }
            let v: Double?
            switch metric {
            case .cpu: v = p.cpuCores
            case .memory: v = p.footprint.map { Double($0) }
            case .energy: v = p.energyW
            }
            guard let v else { continue }
            let key = i.groupKey.map { "s:" + $0 } ?? "t:" + i.title
            var c = byKey[key] ?? Contributor(title: i.title, value: 0, count: 0)
            c.value += v; c.count += 1
            byKey[key] = c
        }
        let f = floor(metric)
        return byKey.values.filter { $0.value >= f }.sorted { ($0.value, $1.title) > ($1.value, $0.title) }
    }

    /// "Example chat prompt 517 MB \u{00B7} file watcher 2.4 GB": the top `top` parts, titles cut at `maxTitle`.
    public static func line(_ parts: [Contributor], top: Int = 2, maxTitle: Int = 34, format: (Double) -> String) -> String {
        parts.prefix(top).map { clip($0.title, maxTitle) + " " + format($0.value) }.joined(separator: " \u{00B7} ")
    }

    /// One part per line, for the hover text.
    public static func list(_ parts: [Contributor], limit: Int = 8, format: (Double) -> String) -> String {
        var lines = parts.prefix(limit).map { ($0.count > 1 ? "\($0.title) (\($0.count))" : $0.title) + "  " + format($0.value) }
        if parts.count > limit { lines.append("and \(parts.count - limit) more") }
        return lines.joined(separator: "\n")
    }

    static func clip(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n - 1)) + "\u{2026}" : s }
}
