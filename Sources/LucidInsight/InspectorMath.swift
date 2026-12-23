import Foundation
import LucidCore

/// Pure maths behind the inspector's "Family" line, "Why this much" bars and normal/check tag.
/// No UI here, so the tests can pin the numbers.

// MARK: family

public struct FamilyStep: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case ancestor, me }
    public var pid: Int32
    public var name: String
    /// ProcessRecord.id when the process is in the snapshot (always, for steps built from a snapshot).
    public var id: String
    public var kind: Kind
}

/// What the family line draws: real steps, and "+n" where a long middle part is folded away.
public enum FamilyNode: Sendable, Equatable {
    case step(FamilyStep)
    case folded(Int)
}

public enum Family {
    /// Oldest ancestor first (usually launchd), then each child, ending with the process itself.
    /// Built from the real ppid chain of the snapshot; a pid that is not in the snapshot ends the chain.
    public static func steps(of p: ProcessRecord, in snapshot: Snapshot) -> [FamilyStep] {
        var byPid: [Int32: ProcessRecord] = [:]
        for q in snapshot.processes { byPid[q.pid] = q }
        return steps(of: p, byPid: byPid)
    }

    public static func steps(of p: ProcessRecord, byPid: [Int32: ProcessRecord]) -> [FamilyStep] {
        var out: [FamilyStep] = [FamilyStep(pid: p.pid, name: p.name, id: p.id, kind: .me)]
        var seen: Set<Int32> = [p.pid]
        var cur = p.ppid
        while cur > 0, !seen.contains(cur), out.count < 24, let parent = byPid[cur] {
            out.append(FamilyStep(pid: parent.pid, name: parent.name, id: parent.id, kind: .ancestor))
            seen.insert(cur)
            cur = parent.ppid
        }
        return out.reversed()
    }

    /// At most `limit` nodes: the first step, a folded count, then the last steps.
    public static func nodes(_ steps: [FamilyStep], limit: Int = 5) -> [FamilyNode] {
        guard steps.count > limit, limit >= 3 else { return steps.map { .step($0) } }
        let tail = limit - 2
        let hidden = steps.count - 1 - tail
        return [.step(steps[0]), .folded(hidden)] + steps.suffix(tail).map { .step($0) }
    }
}

// MARK: why this much

public struct WhyRow: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case thisVsApp, appVsMemory, cpuVsCores, energyVsMac, topProcessVsApp }
    public var kind: Kind
    /// 0...1 share, or nil when a number needed for it could not be read (the UI shows "–").
    public var fraction: Double?
    /// The two raw numbers: part and whole (bytes, cores, watts). nil when unknown.
    public var part: Double?
    public var whole: Double?
}

public enum WhyThisMuch {
    static func ratio(_ part: Double?, _ whole: Double?) -> Double? {
        guard let part, let whole, whole > 0, part >= 0 else { return nil }
        return min(part / whole, 1)
    }
    static func row(_ kind: WhyRow.Kind, _ part: Double?, _ whole: Double?) -> WhyRow {
        WhyRow(kind: kind, fraction: ratio(part, whole), part: part, whole: whole)
    }

    /// A process: its memory vs its app, its app vs all memory, CPU vs the cores, energy vs the whole Mac.
    /// A process that is alone in its group has no "vs its app" row (it IS the app).
    public static func rows(process p: ProcessRecord, group g: GroupRecord?, snapshot: Snapshot) -> [WhyRow] {
        var out: [WhyRow] = []
        let total = Double(snapshot.memory.total)
        if let g, g.processes.count > 1 {
            out.append(row(.thisVsApp, p.footprint.map { Double($0) }, g.footprint.map { Double($0) }))
        }
        let appMem = (g?.footprint ?? p.footprint).map { Double($0) }
        out.append(row(.appVsMemory, appMem, total))
        out.append(row(.cpuVsCores, p.cpuCores, Double(snapshot.system.cpuCoresTotal)))
        out.append(row(.energyVsMac, p.energyW, snapshot.system.systemPowerW))
        return out
    }

    /// An app group: its top process vs the app, the app vs all memory, CPU, energy.
    public static func rows(group g: GroupRecord, snapshot: Snapshot) -> [WhyRow] {
        var out: [WhyRow] = []
        if g.processes.count > 1, let top = g.processes.max(by: { ($0.footprint ?? 0) < ($1.footprint ?? 0) }) {
            out.append(row(.topProcessVsApp, top.footprint.map { Double($0) }, g.footprint.map { Double($0) }))
        }
        out.append(row(.appVsMemory, g.footprint.map { Double($0) }, Double(snapshot.memory.total)))
        out.append(row(.cpuVsCores, g.cpuCores, Double(snapshot.system.cpuCoresTotal)))
        out.append(row(.energyVsMac, g.energyW, snapshot.system.systemPowerW))
        return out
    }
}

// MARK: normal / check tag

public enum Verdict: String, Sendable, Equatable { case normal, check, notRated }

public enum InspectorVerdict {
    /// "check" when it is using a lot right now (1 core or more, or 5 % or more of the RAM) and the knowledge base
    /// has no stated reason for that resource. "normal" when the entry exists and either it is not heavy or the
    /// entry explains the heavy use. "notRated" when there is no entry.
    public static func evaluate(entry: KBEntry?, cpuCores: Double?, footprint: UInt64?, totalMemory: UInt64) -> Verdict {
        guard let e = entry else { return .notRated }
        let heavyCPU = (cpuCores ?? 0) >= 1.0
        let heavyMem = totalMemory > 0 && Double(footprint ?? 0) / Double(totalMemory) >= 0.05
        if heavyCPU && e.whyHigh?.cpu == nil { return .check }
        if heavyMem && e.whyHigh?.ram == nil { return .check }
        return .normal
    }
}
