import Foundation
import LucidCore

// Why charging is as fast or slow as it is, decided from readings only (no UI).
// Order: weak charger, heat (the battery says so), charger at its limit, battery tapering, else nothing found.
// The C-rate alone never decides: 0.23C near full is a taper, not a slow charger.

public enum ChargeCause: Sendable, Equatable {
    /// Nothing limits charging, or nothing could be proven.
    case none
    /// The adapter delivers (nearly) all it can and the Mac itself takes most of it.
    case chargerAtLimit
    /// The charger has headroom; the battery asks for less because it is filling up.
    case tapering
    /// The battery reports a slowdown reason or the heat counter rose.
    case heat
    /// Plugged in, below 100%, not charging.
    case held
    /// The adapter is clearly below what this Mac needs.
    case weakCharger
}

/// Power numbers after smoothing (median of the last 3 telemetry readings). nil = not known or stale.
public struct SmoothedPower: Sendable, Equatable {
    public var wallW: Double?
    public var loadW: Double?
    /// Into (+) or out of (-) the battery, Voltage x Amperage.
    public var batteryW: Double
    /// PowerTelemetryData has not refreshed for longer than `PowerSmoother.staleSeconds`: wallW/loadW are nil.
    public var stale: Bool
    public init(wallW: Double? = nil, loadW: Double? = nil, batteryW: Double = 0, stale: Bool = false) {
        self.wallW = wallW; self.loadW = loadW; self.batteryW = batteryW; self.stale = stale
    }
    /// The readings of one snapshot, unsmoothed.
    public static func raw(_ b: BatterySnapshot) -> SmoothedPower {
        SmoothedPower(wallW: b.systemPowerInMW.map { Double($0) / 1000 }, loadW: b.systemLoadMW.map { Double($0) / 1000 }, batteryW: b.batteryWatts)
    }
}

/// Median of the last 3 telemetry readings (a reading = a refresh of PowerTelemetryData, told apart by `telemetryStamp`).
/// PowerTelemetryData refreshes only every ~20-60 s, so a tick without a new stamp adds no telemetry sample.
public struct PowerSmoother: Sendable {
    public static let staleSeconds = 150.0
    private var tele: [(wall: Double, load: Double)] = []
    private var bat: [Double] = []
    private var lastStamp: Int?
    private var lastChange: Date?
    public init() {}

    public static func median(_ v: [Double]) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted(); let n = s.count
        return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
    }

    public mutating func reset() { self = PowerSmoother() }

    public mutating func ingest(_ b: BatterySnapshot, at now: Date) -> SmoothedPower {
        bat.append(b.batteryWatts); if bat.count > 3 { bat.removeFirst() }
        var stale = false
        if let inMW = b.systemPowerInMW, let loadMW = b.systemLoadMW {
            let fresh = b.telemetryStamp == nil || b.telemetryStamp != lastStamp
            if fresh {
                tele.append((Double(inMW) / 1000, Double(loadMW) / 1000)); if tele.count > 3 { tele.removeFirst() }
                lastStamp = b.telemetryStamp; lastChange = now
            } else if let t = lastChange, now.timeIntervalSince(t) > Self.staleSeconds {
                stale = true
            }
        } else { tele.removeAll(); stale = false }
        return SmoothedPower(wallW: stale ? nil : Self.median(tele.map(\.wall)), loadW: stale ? nil : Self.median(tele.map(\.load)),
                             batteryW: Self.median(bat) ?? b.batteryWatts, stale: stale)
    }
}

/// Keeps the shown cause from flip-flopping: a different cause must be the raw answer 3 ticks in a row.
public struct ChargeCauseTracker: Sendable {
    public static let confirmTicks = 3
    public private(set) var shown: ChargeCause = .none
    private var candidate: ChargeCause = .none
    private var count = 0
    private var primed = false
    public init() {}
    public mutating func update(raw: ChargeCause, active: Bool) -> ChargeCause {
        guard active else { shown = .none; candidate = .none; count = 0; primed = false; return .none }
        // The first answer after plugging in is taken at once; only later changes need to be confirmed.
        if !primed { primed = true; shown = raw; candidate = raw; count = 0; return shown }
        if raw == shown { candidate = raw; count = 0; return shown }
        if raw == candidate { count += 1 } else { candidate = raw; count = 1 }
        if count >= Self.confirmTicks { shown = raw; count = 0 }
        return shown
    }
}

public enum ChargeDiagnosis {
    /// The charger is at its limit when the wall power is at least this share of the adapter's rated watts
    /// (a 94 W adapter wastes ~2.6 W as heat, so 91-94% is its practical maximum) ...
    public static let limitShare = 0.90
    /// ... and, once flagged, stays flagged until it falls below this (hysteresis).
    public static let limitReleaseShare = 0.86
    /// Tapering: highest cell within this many mV of the charger's per-cell limit, or the state of charge at/above this.
    public static let taperMV = 60
    public static let taperPercent = 80
    /// Typical load of an idle Mac, used for "what would be possible".
    public static let idleLoadW = 10.0

    /// Approximate design energy in Wh (3.85 V nominal per cell; 3 cells when the pack does not report its cells).
    /// Only used to tell Mac classes apart.
    public static func designWh(_ b: BatterySnapshot) -> Double? {
        (b.designCapacityMAh ?? b.nominalCapacityMAh).map { Double($0) * 3.85 * Double(b.cellCount ?? 3) / 1000 }
    }

    /// Adapter watts below which the charger is "weak" for this Mac. Known models: 85% of the adapter Apple ships with it,
    /// at most 60 W (so Apple's own charger is never weak, and a 96 W charger on a 16-inch Mac is "short", not "weak").
    /// Unknown models: only below 25 W, because a pack of about 60-85 Wh fits both a 15-inch Air (35 W) and a 14-inch Pro (67 W+).
    public static func weakBelowW(_ b: BatterySnapshot) -> Int {
        if let need = AppleChargers.suppliedWatts(model: b.modelIdentifier) { return min(60, need * 85 / 100) }
        if let wh = designWh(b), wh >= 85 { return 60 }
        return 25
    }

    public enum Fit: Sendable, Equatable { case right, enough, short, weak }

    /// Whether this adapter fits this Mac. nil when the Mac or the adapter is unknown. Says "right" or "short" only for a
    /// model in `AppleChargers`, or a 16-inch-class pack (about 100 Wh, 140 W). Anything else can only be "weak" (below 25 W).
    public static func fit(_ a: AdapterInfo, _ b: BatterySnapshot) -> (fit: Fit, text: String)? {
        guard !a.isWireless, a.watts > 0 else { return nil }
        if a.watts < weakBelowW(b), b.modelIdentifier != nil || designWh(b) != nil { return (.weak, "weaker than this Mac needs") }
        let need: Int
        if let known = AppleChargers.suppliedWatts(model: b.modelIdentifier) { need = known }
        else if let wh = designWh(b), wh >= 85 { need = 140 }
        else { return nil }
        // An adapter reports the negotiated watts, which can be a little under its label (94 for a 96 W adapter).
        if a.watts >= need * 95 / 100 { return (.right, "right charger for this Mac") }
        if need >= 100 { return (.short, "works, but fast charging on this Mac needs \(need) W") }
        return (.short, "less than the \(need) W this Mac is made for")
    }

    /// Wall power share check with hysteresis. nil when the readings are missing.
    static func atLimit(_ b: BatterySnapshot, _ p: SmoothedPower, previous: ChargeCause?) -> Bool? {
        guard let a = b.adapter, a.watts > 0, let wall = p.wallW else { return nil }
        let rated = Double(a.watts)
        let share = previous == .chargerAtLimit ? limitReleaseShare : limitShare
        if wall >= share * rated { return true }
        if let load = p.loadW {
            let loss = b.adapterLossMW.map { Double($0) / 1000 } ?? 2.6
            if load + max(0, p.batteryW) >= rated - loss - (previous == .chargerAtLimit ? 4 : 0) { return true }
        }
        return false
    }

    /// Per-cell charge limit in mV. ChargerData.ChargingVoltage is per cell on the Macs checked (4184); a value above 6 V
    /// is a pack value, divided by the pack's cell count (3 when it does not report one).
    static func cellLimitMV(_ b: BatterySnapshot) -> Int? {
        guard let v = b.chargingVoltageMV, v > 0 else { return nil }
        return v > 6000 ? v / (b.cellCount ?? 3) : v
    }

    public static func cause(_ b: BatterySnapshot, power p: SmoothedPower, heatNow: Bool = false, previous: ChargeCause? = nil) -> ChargeCause {
        let st = BatteryRules.state(b)
        switch st {
        case .onBattery, .full: return .none
        case .onHold: return .held
        default: break
        }
        if let a = b.adapter, !a.isWireless, a.watts > 0, a.watts < weakBelowW(b) { return .weakCharger }
        if heatNow || (b.slowChargingReason ?? 0) != 0 { return .heat }
        let limit = atLimit(b, p, previous: previous)
        if limit == true { return st == .chargingFast ? .none : .chargerAtLimit }
        if st == .chargingFast { return .none }
        // Taper: the charger has headroom (or it is unknown and the battery's own numbers say it is filling up).
        if b.percent >= taperPercent { return .tapering }
        if let cell = b.cellVoltageMaxMV, let lim = cellLimitMV(b), cell >= lim - taperMV { return .tapering }
        if limit == false, let target = b.chargingCurrentMA, target > 0, Double(b.amperageMA) < Double(target) * 0.8 { return .tapering }
        return .none
    }

    /// Where the battery's intake could be with an idle Mac, in watts: adapter watts minus a typical idle load, capped by
    /// the charger target current (ChargerData.ChargingCurrent) times the pack voltage. nil without an adapter.
    public static func idlePotentialW(_ b: BatterySnapshot) -> Double? {
        guard let a = b.adapter, a.watts > 0 else { return nil }
        var w = Double(a.watts) - idleLoadW
        if let t = b.chargingCurrentMA, t > 0, b.voltageMV > 0 { w = min(w, Double(t) * Double(b.voltageMV) / 1_000_000) }
        return max(0, w)
    }

    /// Percent of the full-charge capacity gained per hour at this battery power.
    public static func percentPerHour(_ b: BatterySnapshot, batteryW: Double) -> Double? {
        guard b.voltageMV > 0, let cap = b.nominalCapacityMAh ?? b.designCapacityMAh, cap > 0 else { return nil }
        let mA = batteryW * 1_000_000 / Double(b.voltageMV)
        return mA / Double(cap) * 100
    }
}
