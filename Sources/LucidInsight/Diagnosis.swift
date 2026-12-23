import Foundation
import LucidCore

public enum Severity: Int, Sendable, Comparable {
    case info = 0, warning = 1, critical = 2
    public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
}

/// One finding of "Why is my Mac slow?". Rules only (no AI). Every number in `evidence` comes from the snapshot.
public struct Finding: Sendable, Identifiable, Equatable {
    /// Stable per rule + subject, e.g. "memory-pressure" or "cpu-hog:<groupID>".
    public var id: String
    public var severity: Severity
    /// Short, plain: "Memory is full".
    public var title: String
    /// One or two sentences with the numbers: "30.4 of 36 GB in use and 15.8 GB swapped to disk."
    public var detail: String
    /// What the user can do, plain imperative sentences.
    public var advice: [String]
    /// Group or process ids this finding is about (the UI can select them).
    public var relatedIDs: [String]

    public init(id: String, severity: Severity, title: String, detail: String, advice: [String] = [], relatedIDs: [String] = []) {
        self.id = id; self.severity = severity; self.title = title; self.detail = detail
        self.advice = advice; self.relatedIDs = relatedIDs
    }
}

/// Thresholds of every rule. Reasons are in docs/DIAGNOSIS.md. Public so tests and the UI can cite them.
public enum DiagnosisThresholds {
    /// kern.memorystatus_vm_pressure_level: 2 = warning, 4 = critical.
    public static let memoryWarningLevel = 2
    public static let memoryCriticalLevel = 4
    /// Whole-Mac CPU use as a fraction of all cores.
    public static let cpuSaturationWarning = 0.85
    public static let cpuSaturationCritical = 0.95
    /// Runaway group: mean of the last 30 one-second values, in cores, and the share of those values
    /// that must be at or above `runawayFloorCores` (so a short burst does not count).
    public static let runawayWindow = 30
    public static let runawayMeanCores = 0.9
    public static let runawayFloorCores: Float = 0.5
    public static let runawayShare = 0.9
    /// Whole-Mac power (SMC PSTR), watts, when the core count is not known.
    public static let systemPowerWatts = 40.0
    /// "A lot of power" scales with the machine: 3 W per CPU core, at least 20 W and at most 120 W
    /// (8 cores: 24 W, a fanless Air peaks near 30 W; 16 cores: 48 W; 32 cores: 96 W). 40 W for every Mac fired all the time on a Max or
    /// Ultra and never on an Air. Unknown core count (0): `systemPowerWatts`.
    public static func systemPowerWatts(cores: Int) -> Double {
        cores > 0 ? min(120, max(20, 3.0 * Double(cores))) : systemPowerWatts
    }
    /// A group is named in the power finding only above this many watts.
    public static let energyGroupWatts = 0.5
    /// ProcessInfo.thermalState: 2 serious, 3 critical.
    public static let thermalSerious = 2
    public static let thermalCritical = 3
    /// Disk read + write of one group, bytes per second (100 MiB/s).
    public static let diskBytesPerSec = 100.0 * 1024 * 1024
    /// GPU time share of one group, percent of the whole GPU.
    public static let gpuPercent = 50.0
}

/// Rule-based diagnosis. Pure: same input, same output. Cheap enough to run every few seconds.
public enum Diagnosis {
    private typealias T = DiagnosisThresholds
    private struct Entry { var finding: Finding; var impact: Double }

    /// Sorted most severe first, then by impact (share of the resource), then by id.
    public static func run(_ snapshot: Snapshot) -> [Finding] {
        var out: [Entry] = []
        memory(snapshot, &out)
        cpuSaturation(snapshot, &out)
        runaway(snapshot, &out)
        power(snapshot, &out)
        thermal(snapshot, &out)
        disk(snapshot, &out)
        gpu(snapshot, &out)
        helper(snapshot, &out)
        out.sort {
            if $0.finding.severity != $1.finding.severity { return $0.finding.severity > $1.finding.severity }
            if $0.impact != $1.impact { return $0.impact > $1.impact }
            return $0.finding.id < $1.finding.id
        }
        return out.map(\.finding)
    }

    // MARK: formatting

    private static let gib = 1024.0 * 1024 * 1024
    private static func gb(_ bytes: UInt64) -> String { String(format: "%.1f GB", Double(bytes) / gib) }
    private static func gbd(_ bytes: Double) -> String { String(format: "%.1f GB", bytes / gib) }
    private static func cores(_ c: Double) -> String { String(format: "%.1f", c) }
    private static func mbps(_ b: Double) -> String { String(format: "%.0f MB/s", b / 1e6) }
    private static func isApp(_ g: GroupRecord) -> Bool { g.kind == .app }

    private static func top(_ groups: [GroupRecord], by value: (GroupRecord) -> Double?, min: Double = 0, n: Int = 3) -> [(GroupRecord, Double)] {
        var items: [(GroupRecord, Double)] = []
        for g in groups {
            if let v = value(g), v > min { items.append((g, v)) }
        }
        items.sort { a, b in
            if a.1 != b.1 { return a.1 > b.1 }
            return a.0.id < b.0.id
        }
        return Array(items.prefix(n))
    }

    /// "Quit X (6.2 GB)" for apps; a plain sentence for macOS rows.
    private static func advice(for g: GroupRecord, _ amount: String) -> String {
        isApp(g) ? "Quit \(g.name) (\(amount)) if you are done with it." : "\(g.name) belongs to macOS. It settles down when the apps that use it quit."
    }

    // MARK: rules

    private static func memory(_ s: Snapshot, _ out: inout [Entry]) {
        let m = s.memory
        guard m.pressureLevel >= T.memoryWarningLevel, m.total > 0 else { return }
        let critical = m.pressureLevel >= T.memoryCriticalLevel
        let topGroups = top(s.groups, by: { g in g.footprint.map { Double($0) } })
        let list = topGroups.map { "\($0.0.name) \(gbd($0.1))" }.joined(separator: ", ")
        var detail = "Memory pressure is \(critical ? "critical" : "high"): \(gb(m.used)) of \(gb(m.total)) in use "
            + "(apps \(gb(m.app)), wired \(gb(m.wired)), compressed \(gb(m.compressed))) and "
            + String(format: "%.1f GB", m.swapUsedMiB / 1024) + " swapped to disk."
        if !list.isEmpty { detail += " Biggest: \(list)." }
        var adv = topGroups.filter { isApp($0.0) }.map { advice(for: $0.0, gbd($0.1)) }
        if adv.isEmpty { adv = ["Quit apps you are not using to free memory."] }
        adv.append("Closing browser tabs and windows you no longer need also frees memory.")
        out.append(Entry(finding: Finding(id: "memory-pressure", severity: critical ? .critical : .warning,
                                          title: critical ? "Memory is critically full" : "Memory is under pressure",
                                          detail: detail, advice: adv, relatedIDs: topGroups.map(\.0.id)),
                         impact: Double(m.used) / Double(m.total)))
    }

    private static func cpuSaturation(_ s: Snapshot, _ out: inout [Entry]) {
        guard let used = s.system.cpuCoresUsed, s.system.cpuCoresTotal > 0 else { return }
        let total = Double(s.system.cpuCoresTotal)
        let frac = used / total
        guard frac >= T.cpuSaturationWarning else { return }
        let topGroups = top(s.groups, by: { $0.cpuCores }, min: 0.05)
        var detail = "\(cores(used)) of \(s.system.cpuCoresTotal) CPU cores are busy (\(Int((frac * 100).rounded()))%)."
        if !topGroups.isEmpty {
            detail += " Biggest: " + topGroups.map { "\($0.0.name) \(cores($0.1)) cores" }.joined(separator: ", ") + "."
        }
        var adv = topGroups.filter { isApp($0.0) }.map { "Quit \($0.0.name) (\(cores($0.1)) cores) if you are done with it." }
        if adv.isEmpty { adv = ["Wait for the work to finish, or quit apps you are not using."] }
        out.append(Entry(finding: Finding(id: "cpu-saturated", severity: frac >= T.cpuSaturationCritical ? .critical : .warning,
                                          title: "The processor is almost fully busy", detail: detail, advice: adv,
                                          relatedIDs: topGroups.map(\.0.id)),
                         impact: frac))
    }

    private static func runaway(_ s: Snapshot, _ out: inout [Entry]) {
        for g in s.groups {
            let w = g.cpuHistory.suffix(T.runawayWindow)
            guard w.count == T.runawayWindow else { continue }
            let mean = w.reduce(0.0) { $0 + Double($1) } / Double(w.count)
            let share = Double(w.filter { $0 >= T.runawayFloorCores }.count) / Double(w.count)
            guard mean >= T.runawayMeanCores - 1e-6, share >= T.runawayShare else { continue }
            let detail = "\(g.name) has used \(cores(mean)) CPU cores on average for the last \(T.runawayWindow) seconds"
                + " and was never idle for long."
            let adv = isApp(g)
                ? ["If you are not waiting for \(g.name) to finish something, quit it. If it is stuck, use Force Quit."]
                : ["\(g.name) belongs to macOS. It usually settles down by itself; if it does not, restart the Mac."]
            let total = Double(max(s.system.cpuCoresTotal, 1))
            out.append(Entry(finding: Finding(id: "cpu-runaway:\(g.id)", severity: .warning,
                                              title: "\(g.name) keeps the processor busy", detail: detail, advice: adv,
                                              relatedIDs: [g.id]),
                             impact: mean / total))
        }
    }

    private static func power(_ s: Snapshot, _ out: inout [Entry]) {
        guard let w = s.system.systemPowerW, w >= T.systemPowerWatts(cores: s.system.cpuCoresTotal) else { return }
        let topGroups = top(s.groups, by: { $0.energyW }, min: T.energyGroupWatts)
        var detail = String(format: "The whole Mac is drawing %.0f W.", w)
        if !topGroups.isEmpty {
            detail += " Biggest energy users: " + topGroups.map { String(format: "%@ %.1f W", $0.0.name, $0.1) }.joined(separator: ", ") + "."
        }
        var adv = topGroups.filter { isApp($0.0) }.map { String(format: "Quit %@ (%.1f W) if you are done with it.", $0.0.name, $0.1) }
        if adv.isEmpty { adv = ["Quit apps you are not using, or plug in the charger."] }
        out.append(Entry(finding: Finding(id: "power-high", severity: .warning, title: "The Mac is using a lot of power",
                                          detail: detail, advice: adv, relatedIDs: topGroups.map(\.0.id)),
                         impact: w / 100))
    }

    private static func thermal(_ s: Snapshot, _ out: inout [Entry]) {
        let t = s.system.thermalState
        guard t >= T.thermalSerious else { return }
        let critical = t >= T.thermalCritical
        var detail = "macOS reports the thermal state as \(critical ? "critical" : "serious"), so it is slowing the processor down to cool off."
        if let c = s.system.hottestSensorC { detail += String(format: " Hottest sensor: %.0f °C.", c) }
        let topGroups = top(s.groups, by: { $0.cpuCores }, min: 0.05)
        if !topGroups.isEmpty { detail += " Biggest CPU users: " + topGroups.map { "\($0.0.name) \(cores($0.1)) cores" }.joined(separator: ", ") + "." }
        var adv = topGroups.filter { isApp($0.0) }.map { "Quit \($0.0.name) (\(cores($0.1)) cores) to let the Mac cool down." }
        adv.append("Make sure the vents are not covered and the Mac is not in direct sun.")
        out.append(Entry(finding: Finding(id: "thermal", severity: critical ? .critical : .warning,
                                          title: "The Mac is too hot", detail: detail, advice: adv,
                                          relatedIDs: topGroups.map(\.0.id)),
                         impact: Double(t) / 3))
    }

    private static func disk(_ s: Snapshot, _ out: inout [Entry]) {
        for g in s.groups {
            guard let d = g.diskBytesPerSec, d >= T.diskBytesPerSec else { continue }
            let adv = isApp(g)
                ? ["Wait for \(g.name) to finish, or quit it if you did not expect this disk activity."]
                : ["\(g.name) belongs to macOS (indexing, backup or an update). It stops when its work is done."]
            out.append(Entry(finding: Finding(id: "disk-heavy:\(g.id)", severity: .warning,
                                              title: "\(g.name) is using the disk heavily",
                                              detail: "\(g.name) is reading and writing \(mbps(d)) right now.",
                                              advice: adv, relatedIDs: [g.id]),
                             impact: d / gib))
        }
    }

    private static func gpu(_ s: Snapshot, _ out: inout [Entry]) {
        for g in s.groups {
            guard let p = g.gpuPercent, p >= T.gpuPercent else { continue }
            let adv = isApp(g)
                ? ["Quit \(g.name) if you are not using it. Games, video editors and many browser tabs keep the graphics chip busy."]
                : ["\(g.name) belongs to macOS. It uses the graphics chip to draw your screen and effects."]
            out.append(Entry(finding: Finding(id: "gpu-heavy:\(g.id)", severity: .warning,
                                              title: "\(g.name) is using the graphics chip heavily",
                                              detail: String(format: "%@ uses %.0f%% of the graphics chip.", g.name, p),
                                              advice: adv, relatedIDs: [g.id]),
                             impact: p / 100))
        }
    }

    private static func helper(_ s: Snapshot, _ out: inout [Entry]) {
        let action = "Turn it on in System Settings > General > Login Items & Extensions."
        switch s.system.helper {
        case .needsApproval:
            out.append(Entry(finding: Finding(id: "helper-approval", severity: .info,
                                              title: "Lucid's helper is switched off",
                                              detail: "Without the helper, Lucid cannot read memory and CPU of processes that belong to macOS or other users.",
                                              advice: [action]), impact: 0))
        case .enabledNotAnswering:
            out.append(Entry(finding: Finding(id: "helper-not-answering", severity: .info,
                                              title: "Lucid's helper does not answer",
                                              detail: "The helper is switched on but is not responding, usually because macOS needs a fresh approval after an update of Lucid.",
                                              advice: ["Turn it off and on again in System Settings > General > Login Items & Extensions."]), impact: 0))
        default: break
        }
    }
}
