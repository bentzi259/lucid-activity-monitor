import Foundation
import LucidCore
import LucidInsight

/// Pure mappings from the real numbers to what the heroes draw. No UI, so they are unit-tested.
enum HeroFlow {
    /// Particle density 0...1 from watts: nothing under 0.3 W, 5 W = 0.22, 19 W = 0.44, 100 W and up = 1.
    static func density(watts: Double) -> Double { watts < 0.3 ? 0 : min(1, (watts / 100).squareRoot()) }
    /// Cycles per second of a particle stream for a density.
    static func speed(_ d: Double) -> Double { d > 0 ? 0.25 + 0.6 * d : 0 }
}

enum EnergyHeroMap {
    struct Parts: Equatable {
        var total: Double, cpu: Double, gpu: Double, ane: Double, system: Double
        var list: [Double] { [cpu, gpu, ane, system] }
    }
    /// The package parts as read, and the rest of the whole-Mac power (display, SSD, fans, losses) as "System & display".
    /// The total is never below the sum of the parts. Nothing readable gives nil.
    static func parts(cpu: Double?, gpu: Double?, ane: Double?, total: Double?) -> Parts? {
        let c = max(0, cpu ?? 0), g = max(0, gpu ?? 0), a = max(0, ane ?? 0)
        guard total != nil || cpu != nil || gpu != nil || ane != nil else { return nil }
        let sum = c + g + a
        let t = max(total ?? sum, sum)
        return Parts(total: t, cpu: c, gpu: g, ane: a, system: t - sum)
    }
    static let maxBeam = 0.80
    /// Width of the white beam (scene units): 0.16 at nothing, 0.80 from 60 W.
    static func incidentWidth(total: Double) -> Double { 0.16 + (maxBeam - 0.16) * min(1, total / 60) }
    /// Each split beam's width is its share of the white beam, so the widths add up to the incident width.
    static func beamWidths(_ p: Parts) -> [Double] {
        guard p.total > 0 else { return [0, 0, 0, 0] }
        let w = incidentWidth(total: p.total)
        return p.list.map { w * $0 / p.total }
    }
    static let maxPillar = 1.3
    /// Pillar height = watts: 30 W is the full height; above that the scale grows with the biggest part.
    static func pillarHeights(_ p: Parts) -> [Double] {
        let scale = max(30, (p.list.max() ?? 0) * 1.1)
        return p.list.map { maxPillar * $0 / scale }
    }
    static func densities(_ p: Parts) -> [Double] { p.list.map { HeroFlow.density(watts: $0) } }
    /// The words: under 15 W is efficient, up to the Diagnosis limit (40 W) moderate, above it heavy.
    static func verdict(total: Double) -> String { total < 15 ? "Efficient" : (total < DiagnosisThresholds.systemPowerWatts ? "Moderate" : "Heavy") }
    static func topApps(_ groups: [GroupRecord]) -> [String] {
        groups.filter { $0.kind == .app && ($0.energyW ?? 0) >= 0.3 }.sorted { ($0.energyW ?? 0) > ($1.energyW ?? 0) }.prefix(3).map(\.name)
    }
}

enum FansHeroMap {
    /// Arc fill 0...1: rpm on the 0 to max scale.
    static func arc(rpm: Double, max m: Double) -> Double { m > 0 ? min(1, Swift.max(0, rpm / m)) : 0 }
    /// Heat 0...1 of the CPU die block: 30 degC is cold, 95 degC is full.
    static func heat(dieC: Double?) -> Double { dieC.map { min(1, Swift.max(0, ($0 - 30) / 65)) } ?? 0 }
    /// Airflow density 0...1: nothing when the fans are off, else the share of the top speed (with a floor so it is visible).
    static func airDensity(rpm: Double, ratio: Double) -> Double { rpm < 100 ? 0 : 0.18 + 0.82 * min(1, ratio) }
    /// Turn of a rotor over `dt` (the Overview's FanMotion, so the pictures agree).
    static func advance(angle: Double, rpm: Double, dt: Double) -> Double { FanMotion.advance(angle: angle, rpm: rpm, dt: dt) }
}

enum BatteryHeroMap {
    struct Flow: Equatable {
        /// Watts straight from the charger to the Mac, watts into the cell, watts out of the cell to the Mac.
        var direct: Double, intoCell: Double, outOfCell: Double
    }
    /// From the telemetry (the same smoothed numbers as the charging card): wall = adapter input, load = what the Mac draws, battery = + into / - out.
    static func flow(plugged: Bool, wallW: Double?, loadW: Double?, batteryW: Double) -> Flow {
        let into = max(0, batteryW), out = max(0, -batteryW)
        if plugged {
            let wall = wallW ?? 0
            return Flow(direct: max(0, min(wall - into, loadW ?? max(0, wall - into))), intoCell: into, outOfCell: out)
        }
        return Flow(direct: 0, intoCell: 0, outOfCell: max(out, loadW ?? 0))
    }
    /// Lit length of the cell as a share of its full length: charge % of the usable part (health %). Health unknown = whole cell usable.
    static func lit(percent: Int, health: Int?) -> Double { Double(min(100, max(0, percent))) / 100 * usable(health: health) }
    static func usable(health: Int?) -> Double { health.map { min(1, max(0, Double($0) / 100)) } ?? 1 }
    static func loadGlow(loadW: Double?) -> Double { loadW.map { min(1, max(0, $0 / 60)) } ?? 0 }
}
