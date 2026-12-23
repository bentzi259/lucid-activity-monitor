import Foundation
import LucidCore
import LucidCosmos

/// A realistic synthetic Snapshot (names, sizes, CPU, per-core load and network like a developer's Mac) for tests, shots and the
/// cost bench. Not used by the app itself.
public enum InstrumentsFixture {
    public static func snapshot(t: Double = 0, pressure: Int = 2, usedGiB: Double = 29.5, net: Bool = true) -> Snapshot {
        var s = CosmosFixture.snapshot(t: t, pressure: pressure, usedGiB: usedGiB)
        if net {
            let rates: [String: (Double, Double)] = ["chrome": (118e3, 9e3), "code": (22e3, 3e3), "docker": (40e3, 18e3), "claude": (31e3, 12e3), "safari": (6e3, 1e3), "slack": (9e3, 2e3), "spotify": (11e3, 0.5e3), "sys": (14e3, 4e3)]
            for i in s.groups.indices {
                if let r = rates[s.groups[i].id] {
                    let w = 1 + 0.3 * sin(t / 3 + Double(i))
                    s.groups[i].netInBytesPerSec = r.0 * w; s.groups[i].netOutBytesPerSec = r.1 * w
                }
            }
        }
        var loads: [Double] = []
        for i in 0..<18 {
            let wave: Double = 0.5 + 0.5 * sin(t / 5 + Double(i) * 0.9)
            let gain: Double = i < 6 ? 1.3 : 0.5
            loads.append(min(1, max(0, 0.12 + 0.55 * wave * gain)))
        }
        s.system.coreLoads = loads
        s.system.cpuCoresUsed = s.system.coreLoads.reduce(0, +)
        s.memory.swapUsedMiB = 12_900; s.memory.swapTotalMiB = 14_336
        return s
    }
}
