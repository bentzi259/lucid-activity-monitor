import Foundation
import LucidCore

/// A realistic synthetic Snapshot (names, sizes and CPU like a developer's Mac) for tests, shots and the cost bench.
/// Not used by the app itself.
public enum CosmosFixture {
    public static func snapshot(t: Double = 0, pressure: Int = 2, usedGiB: Double = 29.5) -> Snapshot {
        // (id, name, kind, GiB, cores, wave group)
        let rows: [(String, String, GroupKind, Double, Double, Int)] = [
            ("chrome", "Google Chrome", .app, 5.2, 1.10, 1), ("code", "Code", .app, 3.9, 1.56, 0), ("sys", "System", .system, 3.4, 0.50, 2),
            ("docker", "Docker", .app, 3.0, 0.12, 3), ("claude", "Claude", .app, 2.1, 0.70, 0), ("other", "Other", .other, 2.0, 0.30, 2),
            ("safari", "Safari", .app, 1.6, 0.10, 1), ("slack", "Slack", .app, 1.2, 0.20, 1), ("spotify", "Spotify", .app, 0.9, 0.15, 3),
            ("iterm", "iTerm2", .app, 0.8, 0.35, 0), ("notes", "Notes", .app, 0.4, 0.02, 4),
        ]
        var groups: [GroupRecord] = []
        var pid: Int32 = 300
        for (id, name, kind, gib, cores, wave) in rows {
            let n = kind == .app ? (id == "code" ? 14 : 6) : 8
            var procs: [ProcessRecord] = []
            for i in 0..<n {
                pid += 1
                let share = i == 0 ? 0.32 : 0.68 / Double(n - 1)
                let pname = i == 0 ? name : (id == "code" ? ["Code Helper (Renderer)", "Code Helper (Plugin)", "node", "claude", "Code Helper", "Code Helper (GPU)"][(i - 1) % 6] : "\(name) Helper \(i)")
                procs.append(ProcessRecord(id: "\(pid)-1", pid: pid, ppid: i == 0 ? 1 : pid - Int32(i), uid: 501, name: pname,
                                           path: "/Applications/\(name).app/Contents/MacOS/\(name)", startSec: 1, groupID: id, source: .own,
                                           footprint: UInt64(gib * share * 1_073_741_824), cpuCores: cores * (i == 0 ? 0.6 : 0.4 / Double(n - 1))))
            }
            var g = GroupRecord(id: id, name: name, kind: kind, bundlePath: kind == .app ? "/Applications/\(name).app" : nil, processes: procs,
                                footprint: UInt64(gib * 1_073_741_824), cpuCores: cores, energyW: cores * 1.4, diskBytesPerSec: 1e6 * cores)
            g.cpuHistory = (0..<60).map { i in
                let ph = Double(wave) * 1.9
                let w = 0.5 + 0.5 * sin((Double(i) + t) / 4.5 + ph)
                return Float(cores * (0.35 + 0.9 * w) * (0.9 + 0.1 * sin(Double(i * (wave + 3)))))
            }
            groups.append(g)
        }
        var sys = SystemStats()
        sys.cpuCoresUsed = 5.9; sys.cpuCoresTotal = 18
        let total: UInt64 = 36 << 30
        let used = UInt64(usedGiB * 1_073_741_824)
        let mem = SystemMemory(total: total, app: used * 6 / 10, wired: used * 25 / 100, compressed: used * 15 / 100, cached: 4 << 30, free: 1 << 30,
                               swapUsedMiB: 800, swapTotalMiB: 14336, pressureLevel: pressure)
        return Snapshot(timestampNs: 1, groups: groups, memory: mem, processCount: groups.reduce(0) { $0 + $1.processes.count }, system: sys)
    }
}
