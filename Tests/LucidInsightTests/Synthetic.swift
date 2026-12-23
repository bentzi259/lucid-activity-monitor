import Foundation
import LucidCore
@testable import LucidInsight

/// Builders for synthetic snapshots. An idle Mac by default.
enum Syn {
    static let GiB: UInt64 = 1 << 30

    static func memory(total: UInt64 = 36 * GiB, app: UInt64 = 10 * GiB, wired: UInt64 = 4 * GiB, compressed: UInt64 = 2 * GiB,
                       swapMiB: Double = 0, level: Int = 1) -> SystemMemory {
        SystemMemory(total: total, app: app, wired: wired, compressed: compressed, cached: 6 * GiB,
                     free: total - app - wired - compressed - 6 * GiB, swapUsedMiB: swapMiB, swapTotalMiB: 14336, pressureLevel: level)
    }

    static func process(_ pid: Int32, _ name: String, uid: UInt32 = 501, path: String? = nil, ppid: Int32 = 1,
                        start: Int = 1_000, group: String, footprint: UInt64? = nil, cpu: Double? = nil) -> ProcessRecord {
        ProcessRecord(id: "\(pid)-\(start)", pid: pid, ppid: ppid, uid: uid, name: name,
                      path: path ?? "/Applications/\(name).app/Contents/MacOS/\(name)",
                      startSec: start, groupID: group, source: .own, footprint: footprint, cpuCores: cpu)
    }

    static func group(_ id: String, _ name: String, kind: GroupKind = .app, footprint: UInt64? = nil, cpu: Double? = nil,
                      energy: Double? = nil, disk: Double? = nil, gpu: Double? = nil, history: [Float] = [],
                      processes: [ProcessRecord]? = nil) -> GroupRecord {
        var g = GroupRecord(id: id, name: name, kind: kind, bundlePath: kind == .app ? "/Applications/\(name).app" : nil,
                            processes: processes ?? [process(100, name, group: id, footprint: footprint, cpu: cpu)],
                            footprint: footprint, cpuCores: cpu, energyW: energy, diskBytesPerSec: disk)
        g.gpuPercent = gpu
        g.cpuHistory = history
        return g
    }

    static func snapshot(groups: [GroupRecord] = [], memory: SystemMemory = Syn.memory(), cpuUsed: Double? = 1.0, cores: Int = 18,
                         power: Double? = 8, thermal: Int = 0, helper: HelperHealth = .running(version: "1")) -> Snapshot {
        var sys = SystemStats()
        sys.cpuCoresUsed = cpuUsed; sys.cpuCoresTotal = cores; sys.systemPowerW = power
        sys.thermalState = thermal; sys.helper = helper
        return Snapshot(timestampNs: 1, groups: groups, memory: memory,
                        processCount: groups.reduce(0) { $0 + $1.processes.count }, system: sys)
    }

    /// A believable idle Mac: a few small groups, nothing near any threshold.
    static func idle() -> Snapshot {
        snapshot(groups: [
            group("sys", "System", kind: .system, footprint: 3 * GiB, cpu: 0.3, energy: 0.4, disk: 2e6, gpu: 3,
                  history: Array(repeating: 0.3, count: 60)),
            group("safari", "Safari", footprint: 1 * GiB, cpu: 0.1, energy: 0.2, disk: 1e5,
                  history: Array(repeating: 0.1, count: 60)),
        ])
    }
}
