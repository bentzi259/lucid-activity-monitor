import AppKit
import LucidCore

// The API between the Overview page and the process cloud. The Overview only calls this; keep it source-compatible (add, do not rename).

/// One process shown in the cloud.
public struct CloudNode: Sendable, Equatable, Identifiable {
    /// The id that `PanelsDelegate.panels(select:)` takes (ProcessRecord.id).
    public let id: String
    public let name: String
    public let groupID: String
    public let groupName: String
    /// The parent's id when the parent is also a node in the same update, else nil.
    public let parentID: String?
    /// nil = not readable (no helper). Never guess.
    public let footprintBytes: UInt64?
    public let cpuCores: Double?
    public let oneLiner: String?
    /// The hub of the cloud (launchd, pid 1); the layout puts it in the middle.
    public let isHub: Bool
    public init(id: String, name: String, groupID: String, groupName: String, parentID: String?, footprintBytes: UInt64?, cpuCores: Double?, oneLiner: String?, isHub: Bool = false) {
        self.isHub = isHub; self.id = id; self.name = name; self.groupID = groupID; self.groupName = groupName; self.parentID = parentID
        self.footprintBytes = footprintBytes; self.cpuCores = cpuCores; self.oneLiner = oneLiner
    }
}

/// Full = ambient motion; Calm = animate only on a new sample or a user action, then rest; Still = no animation.
public enum CloudMotion: String, Sendable, CaseIterable { case full, calm, still }

public enum CloudEvent: Sendable { case start, exit, spike }

public enum CloudNodes {
    typealias Pair = (ProcessRecord, GroupRecord)

    /// Picks the nodes for one snapshot: top by footprint ∪ top by CPU ∪ the selected process, capped at `cap`.
    /// No memory between snapshots: use `CloudMembership` to keep the set from flickering.
    public static func make(from s: Snapshot, selected: String?, cap: Int = 160, oneLiner: (ProcessRecord) -> String?) -> [CloudNode] {
        var m = CloudMembership(keepFor: 0)
        return m.make(from: s, selected: selected, cap: cap, oneLiner: oneLiner)
    }

    static func node(_ p: ProcessRecord, _ g: GroupRecord, _ pidToID: [Int32: String], _ oneLiner: (ProcessRecord) -> String?) -> CloudNode {
        CloudNode(id: p.id, name: p.name, groupID: g.id, groupName: g.name, parentID: pidToID[p.ppid].flatMap { $0 == p.id ? nil : $0 },
                  footprintBytes: p.footprint, cpuCores: p.cpuCores, oneLiner: oneLiner(p), isHub: p.pid == 1)
    }
}

/// Cloud membership with memory: many processes sit near zero CPU and swap places at the cut every sample. A node that
/// was shown stays until it is clearly out (outside the top 1.5 x cap for `keepFor` samples in a row, or gone).
public struct CloudMembership: Sendable {
    public static let band = 1.5
    private let keepFor: Int
    private var outside: [String: Int] = [:]      // shown id -> samples in a row outside the wide band
    /// The node the selection resolved to: the process itself, or the largest process of a selected app group.
    public private(set) var resolvedSelected: String?
    public init(keepFor: Int = 3) { self.keepFor = keepFor }

    public mutating func make(from s: Snapshot, selected: String?, cap: Int = 160, oneLiner: (ProcessRecord) -> String?) -> [CloudNode] {
        var byID: [String: CloudNodes.Pair] = [:]
        for g in s.groups { for p in g.processes { byID[p.id] = (p, g) } }
        let all = Array(byID.values)
        let byMem = all.sorted { ($0.0.footprint ?? 0) > ($1.0.footprint ?? 0) }
        let byCPU = all.sorted { ($0.0.cpuCores ?? 0) > ($1.0.cpuCores ?? 0) }
        let half = cap / 2, wideHalf = Int((Double(cap) * Self.band / 2).rounded(.up))
        var chosen: [String: CloudNodes.Pair] = [:]
        for x in byMem.prefix(half) { chosen[x.0.id] = x }
        for x in byCPU.prefix(half) where chosen.count < cap { chosen[x.0.id] = x }
        var next: [String: Int] = [:]
        for id in chosen.keys { next[id] = 0 }
        if keepFor > 0 {
            var wide = Set<String>()
            for x in byMem.prefix(wideHalf) { wide.insert(x.0.id) }
            for x in byCPU.prefix(wideHalf) { wide.insert(x.0.id) }
            // Kept nodes fill only the room left under the cap, the least-missed first (then the largest).
            var keep: [(String, Int, CloudNodes.Pair)] = []
            for (id, misses) in outside where chosen[id] == nil {
                guard let x = byID[id] else { continue }               // gone: out at once
                let m = wide.contains(id) ? 0 : misses + 1
                if m < keepFor { keep.append((id, m, x)) }
            }
            keep.sort { $0.1 != $1.1 ? $0.1 < $1.1 : ($0.2.0.footprint ?? 0) > ($1.2.0.footprint ?? 0) }
            for (id, m, x) in keep where chosen.count < cap { chosen[id] = x; next[id] = m }
        }
        // The selection may be a process id or an app-group id (Apps list, Overview rows): a group shows its largest process.
        resolvedSelected = nil
        if let sel = selected {
            let x = byID[sel] ?? s.groups.first(where: { $0.id == sel })?.processes
                .max(by: { ($0.footprint ?? 0) < ($1.footprint ?? 0) }).map { p in (p, s.groups.first { $0.id == sel }!) }
            if let x { chosen[x.0.id] = x; next[x.0.id] = next[x.0.id] ?? 0; resolvedSelected = x.0.id }
        }
        // launchd (pid 1) stays in as the root that the parent links hang from.
        if let hub = all.first(where: { $0.0.pid == 1 }) { chosen[hub.0.id] = hub; next[hub.0.id] = next[hub.0.id] ?? 0 }
        outside = next
        let pidToID = Dictionary(chosen.values.map { ($0.0.pid, $0.0.id) }, uniquingKeysWith: { a, _ in a })
        return chosen.values.map { CloudNodes.node($0.0, $0.1, pidToID, oneLiner) }.sorted { $0.id < $1.id }
    }
}
