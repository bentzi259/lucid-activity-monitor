import Foundation
import LucidCore
import LucidCosmos

/// A realistic synthetic Snapshot (names, sizes and CPU like a developer's Mac) plus its last minute of history, for tests, shots and the
/// cost bench. Built on the cosmos fixture. Not used by the app itself.
public enum VitalsFixture {
    public static func snapshot(t: Double = 0, pressure: Int = 2, usedGiB: Double = 29.5) -> Snapshot {
        var s = CosmosFixture.snapshot(t: t, pressure: pressure, usedGiB: usedGiB)
        s.system.cpuCoresUsed = 6.0 + 2.2 * sin(t / 9) + 0.8 * sin(t / 3.1)
        s.system.cpuCoresTotal = 18
        s.memory.swapUsedMiB = 12_900 + 40 * sin(t / 20)
        s.memory.swapTotalMiB = 14_336
        let net = 60_000 + 90_000 * max(0, sin(t / 6)) + (sin(t / 2.3) > 0.95 ? 5_500_000 : 0)
        for i in s.groups.indices {
            let w = Double(i == 0 ? 6 : (i == 1 ? 2 : 1)) / 14
            s.groups[i].netInBytesPerSec = net * 0.9 * w
            s.groups[i].netOutBytesPerSec = net * 0.1 * w
        }
        return s
    }
    /// The model's history after a minute of samples every 2 s ending at `t`.
    /// `fanEffort`: the busiest fan's effort now; the minute before it is a gentle climb towards it (nil = a Mac without fans).
    public static func history(upTo t: Double = 0, pressure: Int = 2, fanEffort: Double? = nil) -> VitalsHistory {
        var h = VitalsHistory()
        for k in stride(from: 29, through: 0, by: -1) {
            let tt = t - Double(k) * 2
            var s = snapshot(t: tt, pressure: pressure, usedGiB: 29.5 + 1.3 * sin(tt / 15))
            if let e = fanEffort {
                let eff = max(0, min(1, e * (0.55 + 0.45 * Double(29 - k) / 29) + 0.03 * sin(tt / 4)))
                s.system.fans = [Fan(index: 0, actual: 2317 + eff * 5509, min: 2317, max: 7826)]
            }
            h.push(s)
        }
        return h
    }
}
