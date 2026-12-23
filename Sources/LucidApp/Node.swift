import Foundation
import LucidCore
import LucidInsight

/// One row of the outline view (an app group or one process). Reference type: the outline view
/// keeps rows by identity, and values change in place every second.
@MainActor
final class Node {
    let id: String
    let isGroup: Bool
    var name: String
    var sortName: String
    var path = ""
    var cwd: String?
    var pid: Int32 = 0
    var bundlePath: String?
    var bundleName = ""
    var kind: GroupKind = .other
    var footprint: UInt64?
    var cpu: Double?
    var energy: Double?
    var gpu: Double?
    var disk: Double?
    var netIn: Double?
    var netOut: Double?
    var threads: Int?
    var cpuHistory: [Float] = []
    private var demoSeries: [Float] = []
    static let demoSpark = ProcessInfo.processInfo.environment["LUCID_DEMO_SPARK"] == "1"
    var procCount = 1
    var startSec = 0
    var unavailable = 0
    var children: [Node] = []
    /// Lower-cased text the search field matches against (name, path, bundle name, identity title and project).
    var haystack = ""
    private var haystackBase = ""
    /// What this process is doing (Claude Code session title, tool and project, VS Code role ...), if a provider knows.
    private(set) var identity: ProcessIdentity?
    /// "idle 120 h \u{00B7} quit frees about 450 MB" / "growing about 4 MB/min": shown instead of the identity's own second line.
    private(set) var insight: String?
    /// Group rows: "includes 2 Claude Code sessions \u{00B7} VS Code file watcher 2.4 GB".
    private(set) var groupNote: String?
    /// Synthetic (project / task) groups: what the group is, e.g. "Claude Code session \u{00B7} idle".
    private(set) var groupDetail: String?
    /// The main line of the row: the identity title when there is one, else the process name.
    var displayName: String { identity?.title ?? name }

    init(id: String, isGroup: Bool, name: String) {
        self.id = id
        self.isGroup = isGroup
        self.name = name
        self.sortName = name.lowercased()
    }

    private static func bundleName(_ p: String?) -> String {
        guard let p else { return "" }
        return ((p as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    func update(group g: GroupRecord, note: String? = nil) {
        groupNote = note
        groupDetail = g.detail
        var renamed = false
        if name != g.name { name = g.name; sortName = g.name.lowercased(); renamed = true }
        bundlePath = g.bundlePath
        kind = g.kind
        footprint = g.footprint
        cpu = g.cpuCores
        energy = g.energyW
        gpu = g.gpuPercent
        disk = g.diskBytesPerSec
        netIn = g.netInBytesPerSec
        netOut = g.netOutBytesPerSec
        cpuHistory = g.cpuHistory
        if Node.demoSpark && cpuHistory.isEmpty {
            // Test hook LUCID_DEMO_SPARK=1 only: synthetic history so the sparkline drawing can be checked
            // while the engine has no history yet. Never used in normal runs.
            if demoSeries.isEmpty { demoSeries = (0..<60).map { Float(abs(sin(Double($0 + id.hashValue % 17) / 5)) * (g.cpuCores ?? 0)) } }
            demoSeries.append(Float(g.cpuCores ?? 0)); demoSeries.removeFirst()
            cpuHistory = demoSeries
        }
        procCount = g.processes.count
        startSec = g.startSec
        unavailable = g.unavailableCount
        var t = 0, any = false
        for p in g.processes { if let x = p.threads { t += x; any = true } }
        threads = any ? t : nil
        if haystack.isEmpty || renamed { haystack = (name + " " + (g.bundlePath ?? "") + " " + Node.bundleName(g.bundlePath)).lowercased() }
    }

    func update(process p: ProcessRecord, group g: GroupRecord, identity ident: ProcessIdentity? = nil, insight text: String? = nil) {
        if name != p.name { name = p.name }
        let shown = (ident?.title ?? p.name).lowercased()
        if sortName != shown { sortName = shown }
        identity = ident
        insight = text
        if path != p.path || kbName != p.name {
            kbName = p.name
            kbLine = KB.entry(for: p)?.oneLiner
        }
        path = p.path
        cwd = p.cwd
        pid = p.pid
        bundlePath = g.bundlePath
        kind = g.kind
        footprint = p.footprint
        cpu = p.cpuCores
        energy = p.energyW
        gpu = p.gpuPercent
        disk = p.diskBytesPerSec
        netIn = p.netInBytesPerSec
        netOut = p.netOutBytesPerSec
        threads = p.threads
        startSec = p.startSec
        unavailable = p.footprint == nil ? 1 : 0
        if haystackBase.isEmpty { haystackBase = (name + " " + p.path + " " + Node.bundleName(g.bundlePath) + " " + g.name).lowercased() }
        let hs = ident.map { haystackBase + " " + ($0.title + " " + ($0.project ?? "") + " " + ($0.branch ?? "")).lowercased() } ?? haystackBase
        if haystack != hs { haystack = hs }
    }

    /// Hover text of the name cell: the label, where it came from, and the real process.
    var tooltip: String {
        if isGroup { return bundlePath ?? name }
        guard let i = identity else { return path }
        var lines = [i.title]
        if let s = i.subtitle { lines.append(s) }
        lines.append("Why this label? \(i.source)")
        lines.append("Process: \(name) \u{00B7} pid \(pid)")
        if !path.isEmpty { lines.append(path) }
        if let t = insight { lines.append(t) }
        return lines.joined(separator: "\n")
    }

    private var subtitleKey = ""
    private var subtitleText = ""
    /// The curated one-liner for this process (KB), looked up when its path or name changes.
    private var kbLine: String?
    private var kbName = ""

    /// Small grey second line. Built only when its inputs change (abbreviatingWithTildeInPath is slow).
    var subtitle: String {
        let key = isGroup ? "g\(kind)\(procCount)|\(groupNote ?? "")|\(groupDetail ?? "")" : "p\(cwd ?? "")|\(path)|\(pid)|\(kbLine ?? "")|\(identity?.subtitle ?? "")|\(insight ?? "")"
        if key == subtitleKey { return subtitleText }
        subtitleKey = key
        if isGroup {
            let k = groupDetail ?? (kind == .app ? "App" : (kind == .system ? "System" : "Other"))
            subtitleText = "\(k) \u{00B7} " + (procCount == 1 ? "1 process" : "\(procCount) processes")
            if let n = groupNote { subtitleText += " \u{00B7} " + n }
        } else if let i = identity, i.title != name {
            // The label is the main line; the real process name stays on the small line.
            // Claude Code's CLI names its process after its version ("2.1.339"): show that as "v2.1.339", not a bare number.
            let shown = name.range(of: #"^\d+\.\d+(\.\d+)*$"#, options: .regularExpression) != nil ? "v" + name : name
            subtitleText = [insight ?? i.subtitle, shown].compactMap { $0 }.joined(separator: " \u{00B7} ")
        } else if let t = insight {
            subtitleText = t + " \u{00B7} " + ((cwd.flatMap { $0.isEmpty || $0 == "/" ? nil : "in " + ($0 as NSString).abbreviatingWithTildeInPath }) ?? (path as NSString).abbreviatingWithTildeInPath)
        } else if let c = cwd, !c.isEmpty, c != "/" {
            // A working folder says more about a tool (node, python) than its general description.
            subtitleText = "in " + (c as NSString).abbreviatingWithTildeInPath
        } else if let k = kbLine {
            subtitleText = k
        } else if path.isEmpty {
            subtitleText = "pid \(pid)"
        } else {
            subtitleText = (path as NSString).abbreviatingWithTildeInPath
        }
        return subtitleText
    }
}

enum SortKey: String {
    case name, cpu, memory, energy, gpu, disk, netIn, netOut, threads, procs, running, pid
}
