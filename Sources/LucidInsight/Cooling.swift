import Foundation
import LucidCore

// How hard the Mac works to cool down, from the real fan speeds (SMC, read only). Pure logic: no UI, no clock.
// Levels follow the fan's position between its idle speed (Mn) and top speed (Mx): effort = (actual - Mn) / (Mx - Mn).
//   idle     effort <= 10%
//   working  10% ... 60%
//   hard     above 60%
//   maximum  the fan runs at 95% of its top speed or more
// A level changes only when the median of the last 3 samples crosses a limit by a margin (hysteresis), so one odd sample
// does not flip the words. "Ramping up" = the target speed is more than 150 rpm above the actual speed.

public enum CoolingLevel: Int, Comparable, Sendable {
    case idle = 0, working, hard, maximum
    public static func < (a: CoolingLevel, b: CoolingLevel) -> Bool { a.rawValue < b.rawValue }
}

public struct CoolingApp: Equatable, Sendable {
    public let id: String
    public let name: String
    /// Share of the whole CPU (percent of all cores), not of one core.
    public let percent: Int
    public init(id: String, name: String, percent: Int) { self.id = id; self.name = name; self.percent = percent }
}

/// What the Cooling card, the sidebar row and the three pictures show. `hasFans == false` on a Mac that cools silently.
public struct CoolingState: Equatable, Sendable {
    public var hasFans = false
    public var fans: [Fan] = []
    public var level: CoolingLevel = .idle
    /// Effort of the busiest fan (median of the last 3 samples), 0...1: the number the pictures map to their own parameters.
    public var effort = 0.0
    /// Actual speed of the busiest fan and its share of the top speed.
    public var rpm = 0.0
    public var ratioOfMax = 0.0
    public var rampingUp = false
    public var dieTempC: Double? = nil
    public var thermalState = 0
    /// Apps using the most CPU right now (only filled when the fans are working or harder).
    public var busiest: [CoolingApp] = []
    public init() {}

    public static let none = CoolingState()

    /// macOS slows the chip down only from "serious" on; before that the fans are the only response.
    public var throttling: Bool { thermalState >= 2 }

    public var rpmText: String { CoolingText.rpm(rpm) }
    /// Apple silicon MacBook Pros switch the fans off entirely when cool: the SMC then reports 0 rpm while the
    /// minimum speed still reads ~2,300. Below 100 rpm the fans are off, not "idle at 0 rpm".
    public var stopped: Bool { hasFans && rpm < 100 }
    public var percentOfMax: Int { Int((ratioOfMax * 100).rounded()) }

    /// "Fans idle", "Fans working", "Fans working hard to cool the Mac", "Fans at maximum" (+ " and speeding up").
    public var headline: String {
        guard hasFans else { return "No fans \u{2014} this Mac cools silently" }
        if stopped { return "Fans off \u{2014} the Mac is cool enough without them" }
        switch level {
        case .idle: return rampingUp ? "Fans idle, starting to speed up" : "Fans idle"
        case .working: return rampingUp ? "Fans working, speeding up" : "Fans working"
        case .hard: return rampingUp ? "Fans working hard to cool the Mac, speeding up" : "Fans working hard to cool the Mac"
        case .maximum: return "Fans at maximum speed"
        }
    }

    /// For the answer lines of the pictures: "fans idle", "fans working", "fans working hard", "fans at maximum"; nil without fans.
    public var shortLine: String? {
        guard hasFans else { return nil }
        if stopped { return "fans off" }
        switch level {
        case .idle: return "fans idle"
        case .working: return "fans working"
        case .hard: return "fans working hard"
        case .maximum: return "fans at maximum"
        }
    }

    /// The one-line summary: "Fans idle \u{00B7} 2,390 rpm (31% of max)".
    public var line: String {
        guard hasFans, !stopped else { return headline }
        return "\(headline) \u{00B7} \(rpmText) rpm (\(percentOfMax)% of max)"
    }

    /// "busiest now: Xcode 17%, node 9%, Chrome 4% of the CPU"; nil when nothing is worth naming. Says what is busy, not what caused the heat.
    public var busiestText: String? {
        guard level >= .working, !busiest.isEmpty else { return nil }
        return "busiest now: " + busiest.map { "\($0.name) \($0.percent)%" }.joined(separator: ", ") + " of the CPU"
    }

    /// The heat side: die temperature and the one case where macOS holds the chip back.
    public var heatText: String? {
        var parts: [String] = []
        if let t = dieTempC { parts.append(String(format: "chip %.0f \u{00B0}C", t)) }
        if throttling { parts.append("macOS is slowing the chip to cool it") }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }

    /// The full sentence for the card and the answer lines.
    public var detail: String {
        guard hasFans else { return headline }
        var s = line
        if let b = busiestText { s += " \u{2014} " + b }
        if let h = heatText { s += " \u{00B7} " + h }
        return s
    }
}

public enum CoolingText {
    /// How fast a drawn rotor turns: one turn per second for every 3,000 rpm. The real speed (40 to 130 turns a second)
    /// cannot be shown on a screen; this keeps the order of the speeds and stays readable at 30 and 60 frames a second.
    public static func spinRevPerSec(rpm: Double) -> Double { max(0, rpm) / 3000 }

    /// 2390 -> "2,390".
    public static func rpm(_ v: Double) -> String {
        let n = Int(v.rounded())
        if n >= 1000 { return "\(n / 1000),\(String(format: "%03d", n % 1000))" }
        return "\(n)"
    }
}

/// Keeps the last three effort values and the level with its hysteresis. One per Overview model.
public struct FanTracker: Sendable {
    public static let idleMax = 0.10, hardMin = 0.60, maxRatio = 0.95
    /// Margin before a level is left again (effort for idle and hard, share of top speed for maximum).
    public static let margin = 0.04
    public static let rampRPM = 150.0
    private var efforts: [Double] = []
    private var ratios: [Double] = []
    private var recent: [[Double]] = []   // last 3 actual rpm per fan: every page shows the same smoothed reading
    private var level: CoolingLevel = .idle
    public init() {}

    static func median3(_ v: [Double]) -> Double {
        let t = v.suffix(3).sorted()
        return t.isEmpty ? 0 : t[t.count / 2]
    }

    /// Level from the smoothed effort and share of top speed, given the current level (hysteresis).
    public static func level(effort e: Double, ratio r: Double, current: CoolingLevel) -> CoolingLevel {
        let m = margin
        if r >= maxRatio || (current == .maximum && r >= maxRatio - m) { return .maximum }
        if e > hardMin || (current >= .hard && e > hardMin - m) { return .hard }
        if e > idleMax || (current >= .working && e > idleMax - m) { return .working }
        return .idle
    }

    public mutating func update(_ s: Snapshot) -> CoolingState {
        var st = CoolingState()
        st.thermalState = s.system.thermalState
        st.dieTempC = s.system.hottestSensorC
        let fans = s.system.fans
        guard !fans.isEmpty else { efforts = []; ratios = []; recent = []; level = .idle; return st }
        st.hasFans = true
        // One reading for the sidebar, Overview, Apps/Processes and the Fans page: the median of the last 3 samples per fan, so a
        // single 0 / 2,500 rpm flicker of the SMC cannot make two pages disagree.
        if recent.count != fans.count { recent = Array(repeating: [], count: fans.count) }
        var smooth = fans
        for i in fans.indices {
            recent[i].append(fans[i].actual)
            if recent[i].count > 3 { recent[i].removeFirst(recent[i].count - 3) }
            smooth[i].actual = Self.median3(recent[i])
        }
        st.fans = smooth
        let busiest = fans.max { $0.effort < $1.effort } ?? fans[0]
        efforts.append(busiest.effort); ratios.append(fans.map(\.ratioOfMax).max() ?? 0)
        if efforts.count > 3 { efforts.removeFirst(efforts.count - 3); ratios.removeFirst(ratios.count - 3) }
        st.effort = Self.median3(efforts)
        let ratio = Self.median3(ratios)
        level = Self.level(effort: st.effort, ratio: ratio, current: level)
        st.level = level
        st.rpm = smooth.first { $0.index == busiest.index }?.actual ?? busiest.actual
        st.ratioOfMax = busiest.max > 0 ? st.rpm / busiest.max : 0
        st.rampingUp = fans.contains { ($0.target ?? 0) > $0.actual + Self.rampRPM }
        if level >= .working {
            let cores = max(1, s.system.cpuCoresTotal)
            st.busiest = s.groups.filter { $0.kind == .app && ($0.cpuCores ?? 0) > 0.05 }
                .sorted { ($0.cpuCores ?? 0) > ($1.cpuCores ?? 0) }.prefix(3)
                .map { CoolingApp(id: $0.id, name: $0.name, percent: max(1, Int(($0.cpuCores ?? 0) / Double(cores) * 100 + 0.5))) }
        }
        return st
    }
}

public extension CoolingState {
    /// FIXTURE for shots, benches and tests only (never a real reading): two fans (idle 2317 rpm, top 7826 rpm) at the given effort (0...1).
    /// `ramping` sets the target 400 rpm above the actual speed.
    static func preview(effort: Double, thermal: Int = 0, temp: Double? = 48, ramping: Bool = false, apps: [CoolingApp] = []) -> CoolingState {
        let e = min(1, max(0, effort))
        let rpm = 2317 + e * (7826 - 2317)
        var sys = SystemStats()
        sys.cpuCoresTotal = 18; sys.thermalState = thermal; sys.hottestSensorC = temp
        sys.fans = [Fan(index: 0, actual: rpm, min: 2317, max: 7826, target: ramping ? rpm + 400 : rpm),
                    Fan(index: 1, actual: rpm * 0.97, min: 2317, max: 7826, target: ramping ? rpm + 400 : rpm * 0.97)]
        let snap = Snapshot(timestampNs: 1, groups: [], memory: SystemMemory(total: 1, app: 0, wired: 0, compressed: 0, cached: 0, free: 0, swapUsedMiB: 0, swapTotalMiB: 0, pressureLevel: 1),
                            processCount: 0, system: sys)
        var t = FanTracker()
        var st = CoolingState()
        for _ in 0..<4 { st = t.update(snap) }
        st.busiest = apps
        return st
    }
}
