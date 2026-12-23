import Foundation

/// How the Memory, Apps and Processes tables group processes.
public enum Grouping: String, CaseIterable, Sendable {
    /// By app (a flat list on the Processes page).
    case app
    /// By git repository: a repo's worktrees, dev servers and Claude Code sessions together.
    case project
    /// By task: one Claude Code session with the programs it started; a dev server with its children.
    case task
}

/// Builds the synthetic groups of the Project and Task views from the app groups and the identities.
/// A process that has no place in a synthetic group stays in its app, as in the app view.
public enum Regroup {
    public struct Result: Sendable {
        public var groups: [GroupRecord]
        /// Synthetic group id -> id of its main process (what the inspector shows when the group row is selected).
        public var leads: [String: String]
    }

    public static func groups(_ groups: [GroupRecord], mode: Grouping, ids: IdentityView) -> Result {
        guard mode != .app, ids.hasAnything else { return Result(groups: groups, leads: [:]) }
        var origin: [Int32: GroupRecord] = [:]
        var procs: [Int32: ProcessRecord] = [:]
        for g in groups { for p in g.processes { origin[p.pid] = g; procs[p.pid] = p } }

        struct Key { var id: String; var rank: Int }
        func own(_ p: ProcessRecord) -> Key? {
            guard let i = ids.identity(pid: p.pid, startSec: p.startSec) else { return nil }
            switch mode {
            case .app: return nil
            case .task:
                if i.kind == .claude { return Key(id: "claude:" + (i.groupKey ?? "pid\(p.pid)"), rank: 0) }
                if i.kind == .tool { return Key(id: "tool:" + (i.project ?? i.title), rank: 1) }
                return nil
            case .project:
                guard (i.kind == .claude || i.kind == .tool), let r = i.repo else { return nil }
                return Key(id: "repo:" + r, rank: 0)
            }
        }
        var keyOf: [Int32: Key] = [:]
        for (pid, p) in procs { if let k = own(p) { keyOf[pid] = k } }
        // A process without a place of its own follows the nearest ancestor that has one (a session's shell commands,
        // a dev server's workers).
        for (pid, p) in procs where keyOf[pid] == nil {
            var cur = p.ppid
            var hops = 0
            while hops < 24, let a = procs[cur] {
                if let k = keyOf[a.pid] ?? own(a) { keyOf[pid] = k; break }
                if a.ppid == cur { break }
                cur = a.ppid; hops += 1
            }
        }
        guard !keyOf.isEmpty else { return Result(groups: groups, leads: [:]) }

        var members: [String: [ProcessRecord]] = [:]
        var order: [String] = []
        for g in groups { for p in g.processes {
            guard let k = keyOf[p.pid] else { continue }
            if members[k.id] == nil { order.append(k.id) }
            members[k.id, default: []].append(p)
        } }

        var out: [GroupRecord] = []
        var leads: [String: String] = [:]
        for g in groups {
            let rest = g.processes.filter { keyOf[$0.pid] == nil }
            if rest.count == g.processes.count { out.append(g) }
            else if !rest.isEmpty {
                var r = aggregate(id: g.id, name: g.name, kind: g.kind, bundlePath: g.bundlePath, processes: rest)
                r.cpuHistory = []                      // `RegroupHistory` rebuilds it without the processes that left
                out.append(r)
            }
        }
        for k in order {
            let ps = members[k]!
            // The lead is the process the label came from (rank 0 first, then the biggest).
            let lead = ps.filter { p in keyOf[p.pid].map { _ in ids.identity(pid: p.pid, startSec: p.startSec) != nil } ?? false }
                .max { ($0.footprint ?? 0) < ($1.footprint ?? 0) } ?? ps[0]
            let idents = ps.compactMap { ids.identity(pid: $0.pid, startSec: $0.startSec) }
            let leadIdent = ids.identity(pid: lead.pid, startSec: lead.startSec)
            let gid = (mode == .task ? "task:" : "proj:") + k
            let name: String, detail: String
            if mode == .project {
                name = String(k.dropFirst(5))
                let trees = Set(idents.compactMap(\.worktree)).sorted()
                let branches = Set(idents.compactMap(\.branch)).sorted()
                var d = ["Project"]
                if !trees.isEmpty { d.append(trees.count == 1 ? "worktree \(trees[0])" : "\(trees.count) worktrees: " + trees.joined(separator: ", ")) }
                if !branches.isEmpty { d.append(branches.count == 1 ? branches[0] : branches.joined(separator: ", ")) }
                detail = d.joined(separator: " \u{00B7} ")
            } else if k.hasPrefix("claude:") {
                let sessions = idents.filter { $0.kind == .claude }
                name = sessions.first?.title ?? leadIdent?.title ?? "Claude Code session"
                var d = ["Claude Code session"]
                if let s = sessions.first?.status { d.append(s) }
                if let pr = sessions.first?.project { d.append(pr) }
                if let b = sessions.first?.branch { d.append(b) }
                detail = d.joined(separator: " \u{00B7} ")
            } else {
                let toolIdents = idents.filter { $0.kind == .tool }
                let titles = Array(Set(toolIdents.map(\.title))).sorted()
                let project = toolIdents.first?.project
                let t = titles.prefix(2).joined(separator: ", ")
                name = project.map { $0 == t || t.isEmpty ? $0 : t + " \u{00B7} " + $0 } ?? t
                var d = ["Dev tools"]
                if let b = toolIdents.first?.branch { d.append(b) }
                let ports = Set(toolIdents.flatMap(\.ports)).sorted()
                if !ports.isEmpty { d.append("listening on " + ports.prefix(3).map { ":\($0)" }.joined(separator: " ")) }
                detail = d.joined(separator: " \u{00B7} ")
            }
            var g = aggregate(id: gid, name: name.isEmpty ? "Group" : name, kind: .other, bundlePath: origin[lead.pid]?.bundlePath, processes: ps)
            g.detail = detail
            out.append(g)
            leads[gid] = lead.id
        }
        return Result(groups: out, leads: leads)
    }

    /// The same sums the sampler makes for an app group.
    public static func aggregate(id: String, name: String, kind: GroupKind, bundlePath: String?, processes ps: [ProcessRecord]) -> GroupRecord {
        var fp: UInt64?, cpu: Double?, en: Double?, disk: Double?, gpu: Double?, nin: Double?, nout: Double?
        var unavailable = 0
        var start = Int.max
        for p in ps {
            if let v = p.footprint { fp = (fp ?? 0) &+ v } else { unavailable += 1 }
            if let v = p.cpuCores { cpu = (cpu ?? 0) + v }
            if let v = p.energyW { en = (en ?? 0) + v }
            if let v = p.diskBytesPerSec { disk = (disk ?? 0) + v }
            if let v = p.gpuPercent { gpu = (gpu ?? 0) + v }
            if let v = p.netInBytesPerSec { nin = (nin ?? 0) + v }
            if let v = p.netOutBytesPerSec { nout = (nout ?? 0) + v }
            if p.startSec > 0 { start = min(start, p.startSec) }
        }
        var g = GroupRecord(id: id, name: name, kind: kind, bundlePath: bundlePath, processes: ps, footprint: fp, cpuCores: cpu,
                            energyW: en, diskBytesPerSec: disk, unavailableCount: unavailable, startSec: start == Int.max ? 0 : start)
        g.gpuPercent = gpu; g.netInBytesPerSec = nin; g.netOutBytesPerSec = nout
        return g
    }
}

/// Sparkline history for the Project and Task views. The sampler keeps one CPU series per app group, so a group that lost processes
/// to another group would still draw their CPU, and a synthetic group has no series at all. This keeps a short ring per moved
/// process (one value per sample while grouping is on) and rebuilds both: a synthetic group is the sum of its members, an app group
/// that gave processes away is its own series minus theirs. Only the span the rings cover is drawn (it grows to 60 s).
public struct RegroupHistory: Sendable {
    public static let capacity = 60
    private var rings: [Int32: [Float]] = [:]
    public init() {}

    public func ring(_ pid: Int32) -> [Float] { rings[pid] ?? [] }

    /// Call once per sample with the regrouped list and the app groups it came from. Fills `cpuHistory` of every group that changed.
    public mutating func apply(_ out: inout [GroupRecord], original: [GroupRecord]) {
        let synthetic = out.indices.filter { out[$0].id.hasPrefix("task:") || out[$0].id.hasPrefix("proj:") }
        var moved = Set<Int32>()
        for i in synthetic { for p in out[i].processes { moved.insert(p.pid); var r = rings[p.pid] ?? []; r.append(Float(p.cpuCores ?? 0)); if r.count > Self.capacity { r.removeFirst(r.count - Self.capacity) }; rings[p.pid] = r } }
        for k in rings.keys where !moved.contains(k) { rings[k] = nil }
        func sum(_ pids: [Int32]) -> [Float] {
            let n = pids.map { rings[$0]?.count ?? 0 }.min() ?? 0
            guard n > 0 else { return [] }
            var s = [Float](repeating: 0, count: n)
            for pid in pids { let r = rings[pid]!; for i in 0..<n { s[i] += r[r.count - n + i] } }
            return s
        }
        for i in synthetic { out[i].cpuHistory = sum(out[i].processes.map(\.pid)) }
        let origByID = Dictionary(original.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for i in out.indices where !synthetic.contains(i) {
            guard let o = origByID[out[i].id], o.processes.count != out[i].processes.count else { continue }
            let kept = Set(out[i].processes.map(\.pid))
            let gone = o.processes.map(\.pid).filter { !kept.contains($0) }
            let m = sum(gone)
            let n = min(m.count, o.cpuHistory.count)
            // a moved process with no ring yet (grouping just turned on): nothing honest to draw
            guard n > 0, gone.allSatisfy({ rings[$0] != nil }) else { out[i].cpuHistory = []; continue }
            out[i].cpuHistory = (0..<n).map { k in max(0, o.cpuHistory[o.cpuHistory.count - n + k] - m[m.count - n + k]) }
        }
    }
}
