import Foundation
import LucidCore

// Charging logic with no UI: what state the battery is in, how fast it charges, why it is slow, what to say.
// Only fields that were read are used. A field whose meaning Apple does not document is not interpreted
// (ChargerData.NotChargingReason and SlowChargingReason are never shown).

public enum BatteryState: Sendable, Equatable {
    case full
    case chargingFast, chargingNormal, chargingSlow
    /// Plugged in, below 100%, not charging.
    case onHold
    case onBattery
    /// Plugged in, but the battery still gives power (charger too weak for what the Mac uses).
    case pluggedDraining

    public var isCharging: Bool { self == .chargingFast || self == .chargingNormal || self == .chargingSlow }
    public var isPlugged: Bool { self != .onBattery }
}

/// Thresholds. The C-rates are conventional (fast >= 0.7C, normal >= 0.25C) and the others are starting values:
/// they have not been calibrated against measured charges on many chargers.
public enum BatteryRules {
    /// Charge current / design capacity at or above which charging is "fast".
    public static let fastC = 0.7
    /// ... "normal"; below it "slow".
    public static let normalC = 0.25
    /// Plugged in and the battery current is this far below zero: the battery is feeding the Mac.
    public static let drainMA = 100
    /// A charger whose rated watts leave less than this over what the Mac uses is "weak".
    public static let weakHeadroomW = 10.0
    /// How long after the heat counter last rose we still say charging is slowed by heat.
    public static let heatMemorySeconds = 300.0
    /// Meter scale: the bar is full at this C-rate.
    public static let meterMaxC = 1.0

    /// Charge current relative to capacity (1.0 = a full charge in an hour). nil without a capacity.
    public static func chargeRateC(_ b: BatterySnapshot) -> Double? {
        guard let cap = b.designCapacityMAh ?? b.nominalCapacityMAh, cap > 0 else { return nil }
        return Double(b.amperageMA) / Double(cap)
    }

    public static func state(_ b: BatterySnapshot) -> BatteryState {
        guard b.externalConnected else { return .onBattery }
        // Draining first: at 100% on a charger weaker than the load the battery still gives power, which is not "Full".
        if b.amperageMA < -drainMA { return .pluggedDraining }
        if b.fullyCharged || (b.percent >= 100 && !b.isCharging) { return .full }
        if b.isCharging {
            let c = chargeRateC(b) ?? 0
            if c >= fastC { return .chargingFast }
            if c >= normalC { return .chargingNormal }
            return .chargingSlow
        }
        return .onHold
    }

    /// The charger cannot cover what the Mac uses plus a margin. nil when either number is unknown.
    public static func isWeakCharger(_ b: BatterySnapshot) -> Bool? {
        guard let a = b.adapter, let load = b.systemLoadMW else { return nil }
        return Double(a.watts) - Double(load) / 1000 < weakHeadroomW
    }
}

// MARK: text

public enum BatteryText {
    /// 5 -> "5 min", 70 -> "1 h 10 min", 120 -> "2 h".
    public static func duration(minutes m: Int) -> String {
        if m < 60 { return "\(m) min" }
        let h = m / 60, r = m % 60
        return r == 0 ? "\(h) h" : "\(h) h \(r) min"
    }

    /// Short form for the sidebar: 190 -> "3 h 10 m".
    public static func shortDuration(minutes m: Int) -> String {
        if m < 60 { return "\(m) m" }
        let h = m / 60, r = m % 60
        return r == 0 ? "\(h) h" : "\(h) h \(r) m"
    }

    public static func watts(_ w: Double) -> String { w < 0.05 ? "0 W" : (w >= 100 ? String(format: "%.0f W", w) : String(format: "%.1f W", w)) }

    /// SF Symbol for the sidebar. A plugged-in Mac gets the bolt symbol (only the 100% one has a bolt variant).
    public static func symbol(_ b: BatterySnapshot) -> String {
        if b.externalConnected { return "battery.100percent.bolt" }
        switch b.percent {
        case 88...: return "battery.100percent"
        case 63..<88: return "battery.75percent"
        case 38..<63: return "battery.50percent"
        case 13..<38: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    /// Sidebar value: "100% · full", "42% · +66 W", "80% · paused", "58% · 3 h 10 m".
    /// Short enough for the sidebar column (it truncated "100% · plugged in"): the row's icon already shows the plug.
    public static func sidebar(_ b: BatterySnapshot) -> String {
        let p = "\(b.percent)%"
        switch BatteryRules.state(b) {
        case .full: return "\(p) \u{00B7} full"
        case .onHold: return "\(p) \u{00B7} paused"
        case .chargingFast, .chargingNormal, .chargingSlow:
            let w = b.batteryWatts
            return w >= 0.5 ? "\(p) \u{00B7} +\(Int(w.rounded())) W" : "\(p) \u{00B7} charging"
        case .pluggedDraining: return "\(p) \u{00B7} draining"
        case .onBattery:
            if let m = b.minutesToEmpty { return "\(p) \u{00B7} \(shortDuration(minutes: m))" }
            return p
        }
    }
}

// MARK: card content

public enum BatteryTone: Sendable, Equatable { case teal, green, amber, red, purple, grey, white, lime }

public struct BatteryFlowItem: Sendable, Equatable {
    public var label: String, value: String, tip: String
    public var tone: BatteryTone
}
public struct BatteryReasonBox: Sendable, Equatable {
    public var symbol: String, text: String
    public var tone: BatteryTone
}
public struct BatteryCharger: Sendable, Equatable {
    public var name: String
    /// "20 V \u{00D7} 4.7 A" (voltage and current the charger announces).
    public var electrical: String
    /// "right charger for this Mac"; nil when it cannot be judged for certain.
    public var verdict: String? = nil
    /// false = the adapter is not enough for this Mac (drawn amber).
    public var verdictOK: Bool = true
}
public struct PowerUser: Sendable, Equatable {
    public var name: String
    public var watts: Double
    public init(name: String, watts: Double) { self.name = name; self.watts = watts }
}

/// Everything the card shows, as strings and tones. The view only draws it.
public struct BatteryCardContent: Sendable, Equatable {
    public var state: BatteryState
    public var percent: Int
    public var pill: String
    public var tone: BatteryTone
    public var title: String
    public var sub: String
    public var showBolt: Bool
    /// Position on the slow/normal/fast meter, 0...1; nil when not charging.
    public var meter: Double?
    /// Where the meter would be with an idle Mac (0...1), when that is above the current position.
    public var idleMeter: Double?
    /// "Into the battery 3.8 W (about 5 %/h)"; nil when not charging.
    public var intake: String?
    public var cause: ChargeCause
    public var flow: [BatteryFlowItem]
    public var reasons: [BatteryReasonBox]
    public var charger: BatteryCharger?
    public var health: String?
    public var cycles: String?
    public var temperature: String?
}

public enum BatteryPresenter {
    /// `heatSlowedNow`: the heat counter rose in the last few minutes (see `BatteryEventDetector`).
    /// `biggestUser`: the app that used most while on battery, if the caller knows it.
    /// `power`: smoothed watts (default: this snapshot's raw numbers). `topUsers`: the apps using most power now (plugged in).
    /// `cause`: the debounced cause from `ChargeCauseTracker` (default: decided from this snapshot alone).
    public static func content(_ b: BatterySnapshot, heatSlowedNow: Bool = false, biggestUser: (name: String, watts: Double)? = nil,
                               power: SmoothedPower? = nil, topUsers: [PowerUser] = [], cause: ChargeCause? = nil) -> BatteryCardContent {
        let st = BatteryRules.state(b)
        let p = power ?? .raw(b)
        let why = cause ?? ChargeDiagnosis.cause(b, power: p, heatNow: heatSlowedNow)
        var c = BatteryCardContent(state: st, percent: b.percent, pill: "", tone: .grey, title: "", sub: "", showBolt: false,
                                   meter: nil, idleMeter: nil, intake: nil, cause: .none, flow: [], reasons: [], charger: nil, health: nil, cycles: nil, temperature: nil)
        let toFull = b.minutesToFull.map { "Full in about \(BatteryText.duration(minutes: $0))" }
        switch st {
        case .full:
            c.pill = "FULL"; c.tone = .teal; c.title = "Plugged in \u{00B7} Full"
            c.sub = "Not charging: the battery is full. The Mac runs straight from the charger."
        case .chargingFast:
            c.pill = "FAST"; c.tone = .green; c.title = "Fast charging"; c.sub = toFull ?? "Charging"; c.showBolt = true
        case .chargingNormal:
            c.pill = "NORMAL"; c.tone = .teal; c.title = "Charging"; c.sub = toFull ?? "Charging"; c.showBolt = true
        case .chargingSlow:
            c.pill = "SLOW"; c.tone = .amber; c.title = "Charging slowly"; c.sub = toFull ?? "Charging"; c.showBolt = true
        case .onHold:
            c.pill = "ON HOLD"; c.tone = .lime; c.title = "Plugged in \u{00B7} On hold at \(b.percent)%"
            c.sub = "Plugged in, not charging at \(b.percent)%"
        case .onBattery:
            c.pill = "ON BATTERY"; c.tone = .purple; c.title = "On battery"
            c.sub = b.minutesToEmpty.map { "About \(BatteryText.duration(minutes: $0)) left at this pace" } ?? "Running on the battery"
        case .pluggedDraining:
            c.pill = "DRAINING"; c.tone = .red; c.title = "Plugged in \u{00B7} Draining"
            c.sub = "The charger cannot keep up: the battery is still being used"
        }
        c.cause = why
        // The label names the cause; the C-rate only says how fast it is.
        if st.isCharging, st != .chargingFast || why == .weakCharger {
            switch why {
            case .chargerAtLimit: c.pill = "SLOWED: MAC BUSY"; c.tone = .amber; c.title = "Mac busy"
            case .tapering: c.pill = "TOPPING UP"; c.tone = .teal; c.title = "Topping up"
            case .heat: c.pill = "SLOWED: HEAT"; c.tone = .red; c.title = "Too warm"
            case .weakCharger: c.pill = "SLOW: WEAK CHARGER"; c.tone = .amber; c.title = "Slow"
            case .none, .held: break
            }
        }
        if st.isCharging, let r = BatteryRules.chargeRateC(b) {
            c.meter = min(1, max(0, r / BatteryRules.meterMaxC))
            if let w = ChargeDiagnosis.idlePotentialW(b), b.voltageMV > 0, let cap = b.designCapacityMAh ?? b.nominalCapacityMAh, cap > 0 {
                let idleC = w * 1_000_000 / Double(b.voltageMV) / Double(cap)
                let f = min(1, max(0, idleC / BatteryRules.meterMaxC))
                if let m = c.meter, f > m + 0.03, why == .chargerAtLimit || why == .heat { c.idleMeter = f }
            }
        }
        if st.isCharging || st == .pluggedDraining {
            let w = p.batteryW
            if st.isCharging {
                var t = "Into the battery \(BatteryText.watts(max(0, w)))"
                if let ph = ChargeDiagnosis.percentPerHour(b, batteryW: w), ph >= 0.5 { t += " (about \(Int(ph.rounded())) %/h)" }
                c.intake = t
            }
        }

        // power flow
        // Wall and load come from the smoothed (median of 3) readings; nil when stale.
        func mw(_ v: Int?) -> Double? { v.map { Double($0) / 1000 } }
        let wallW: Double? = power != nil ? p.wallW : mw(b.systemPowerInMW), loadW: Double? = power != nil ? p.loadW : mw(b.systemLoadMW)
        let staleTip = p.stale ? "Not refreshed by macOS for a while: hidden" : nil
        func item(_ label: String, _ w: Double?, _ tone: BatteryTone, _ tip: String) -> BatteryFlowItem {
            BatteryFlowItem(label: label, value: w.map(BatteryText.watts) ?? "\u{2013}", tip: w == nil ? (staleTip ?? "Not reported by this Mac") : tip, tone: w == nil ? .grey : tone)
        }
        switch st {
        case .onBattery:
            c.flow = [item("from the battery", max(0, -b.batteryWatts), .purple, "Battery voltage x current (AppleSmartBattery)")]
            if let u = biggestUser { c.flow.append(BatteryFlowItem(label: "biggest user: \(u.name)", value: BatteryText.watts(u.watts), tip: "Energy of the app while on battery (ri_energy_nj)", tone: .white)) }
        case .pluggedDraining:
            c.flow = [item("from the charger", wallW, .white, "PowerTelemetryData.SystemPowerIn (median of the last 3 readings)"),
                      item("into the Mac", loadW, .teal, "PowerTelemetryData.SystemLoad (median of the last 3 readings)"),
                      item("from the battery", max(0, -p.batteryW), .red, "Battery voltage x current")]
        default:
            c.flow = [item("from the charger", wallW, .white, "PowerTelemetryData.SystemPowerIn (median of the last 3 readings)"),
                      item("into the Mac", loadW, .teal, "PowerTelemetryData.SystemLoad (median of the last 3 readings)"),
                      item("into the battery", max(0, p.batteryW), st.isCharging ? c.tone : .grey, "Battery voltage x current")]
            if st == .full || st == .onHold, b.adapterLossMW != nil {
                c.flow.append(item("lost as heat in the charger", mw(b.adapterLossMW), .grey, "PowerTelemetryData.AdapterEfficiencyLoss"))
            }
        }

        // reasons: only what the numbers prove
        let fit = b.adapter.flatMap { ChargeDiagnosis.fit($0, b) }
        func whole(_ w: Double) -> String { w < 1 ? "less than 1 W" : "\(Int(w.rounded())) W" }
        if st.isPlugged, st != .full, st != .onHold, let a = b.adapter {
            switch why {
            case .weakCharger:
                if let load = loadW {
                    let tail = st == .pluggedDraining ? "so the battery is still draining." : "so little is left for the battery."
                    c.reasons.append(BatteryReasonBox(symbol: "exclamationmark.triangle.fill",
                                                      text: "This charger gives only \(a.watts) W and the Mac uses \(Int(load.rounded())) W, \(tail)", tone: .amber))
                } else {
                    c.reasons.append(BatteryReasonBox(symbol: "exclamationmark.triangle.fill",
                                                      text: "This charger gives only \(a.watts) W, less than this Mac needs to charge at speed.", tone: .amber))
                }
            case .chargerAtLimit:
                let who = fit?.fit == .right || fit?.fit == .enough ? "Your \(adapterBrandWatts(a)) charger is fine but at its limit" : "Your \(adapterBrandWatts(a)) charger is at its limit"
                var text = who
                if let wall = wallW, let load = loadW {
                    if st == .pluggedDraining {
                        text += ": it gives \(whole(wall)) but the Mac is using \(whole(load)), so the battery is giving \(whole(max(0, -p.batteryW))) as well."
                    } else {
                        text += ": it gives \(whole(wall)) and the Mac itself is using \(whole(load)), so only \(whole(max(0, p.batteryW))) goes into the battery."
                    }
                } else if let wall = wallW { text += ": it gives \(whole(wall)), nearly all it can." } else { text += "." }
                c.reasons.append(BatteryReasonBox(symbol: st == .pluggedDraining ? "exclamationmark.triangle.fill" : "gauge.with.dots.needle.100percent",
                                                  text: text, tone: st == .pluggedDraining ? .red : .amber))
                let users = topUsers.filter { $0.watts >= 0.5 }.prefix(3)
                if !users.isEmpty {
                    c.reasons.append(BatteryReasonBox(symbol: "chart.bar.fill",
                                                      text: "Using the most power now: " + users.map { "\($0.name) \(BatteryText.watts($0.watts))" }.joined(separator: ", ") + ".", tone: .white))
                    c.reasons.append(BatteryReasonBox(symbol: "lightbulb.fill",
                                                      text: st == .pluggedDraining ? "The battery stops draining when \(users[users.startIndex].name) finishes or is quit."
                                                                                   : "Charging speeds up when \(users[users.startIndex].name) finishes or is quit.", tone: .teal))
                }
            case .tapering:
                var facts = ""
                if let cell = b.cellVoltageMaxMV, let lim = ChargeDiagnosis.cellLimitMV(b), cell >= lim - ChargeDiagnosis.taperMV {
                    facts = String(format: " The cells are at %.2f V of a %.2f V limit.", Double(cell) / 1000, Double(lim) / 1000)
                } else if b.percent >= ChargeDiagnosis.taperPercent { facts = " The battery is at \(b.percent)%." }
                c.reasons.append(BatteryReasonBox(symbol: "checkmark.circle.fill",
                                                  text: "Charging gently as the battery fills, which is normal and protects the battery." + facts, tone: .teal))
            case .heat:
                if !heatSlowedNow, let code = b.slowChargingReason, code != 0 {
                    c.reasons.append(BatteryReasonBox(symbol: "flame.fill", text: "The battery reports it is limiting charging (code \(code)), which usually means it is too warm.", tone: .red))
                }
            case .none, .held: break
            }
        }
        if st == .onHold, let code = b.notChargingReason, code != 0 {
            c.reasons.append(BatteryReasonBox(symbol: "pause.circle.fill",
                                              text: "The battery reports a reason for holding the charge (code \(code); Apple does not document the codes). Optimized Battery Charging and a charge limit are the usual causes: see System Settings > Battery.", tone: .lime))
        }
        if heatSlowedNow, st.isCharging {
            c.reasons.append(BatteryReasonBox(symbol: "flame.fill", text: "Charging was slowed by heat", tone: .red))
        }

        if st.isPlugged, let a = b.adapter {
            c.charger = BatteryCharger(name: adapterTitle(a), electrical: electrical(a), verdict: fit?.text, verdictOK: fit.map { $0.fit == .right || $0.fit == .enough } ?? true)
        }
        if let h = b.healthPercent { c.health = "Health \(h)%" }
        if let n = b.cycleCount { c.cycles = b.designCycleCount.map { "\(n) of \($0) cycles" } ?? "\(n) cycles" }
        if let t = b.temperatureC { c.temperature = String(format: "%.1f \u{00B0}C", t) }
        return c
    }

    static func electrical(_ a: AdapterInfo) -> String {
        guard let v = a.voltageMV, let i = a.currentMA else { return "\(a.watts) W" }
        return String(format: "%g V \u{00D7} %.1f A", Double(v) / 1000, Double(i) / 1000)
    }

    /// The rated number in the adapter's name ("96W USB-C Power Adapter" -> 96); the negotiated watts when the name has none.
    static func ratedWatts(_ a: AdapterInfo) -> Int {
        if let r = a.name.range(of: #"\d+(?=\s?W)"#, options: .regularExpression), let n = Int(a.name[r]) { return n }
        return a.watts
    }
    static func brand(_ a: AdapterInfo) -> String? {
        a.manufacturer.map { $0.replacingOccurrences(of: " Inc.", with: "").trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
    }
    /// "Apple 96 W".
    static func adapterBrandWatts(_ a: AdapterInfo) -> String { [brand(a), "\(ratedWatts(a)) W"].compactMap { $0 }.joined(separator: " ") }
    /// "Apple 96 W USB-C" from manufacturer "Apple Inc." and name "96W USB-C Power Adapter".
    static func adapterTitle(_ a: AdapterInfo) -> String {
        var n = a.name.replacingOccurrences(of: " Power Adapter", with: "")
        n = n.replacingOccurrences(of: #"(\d)W\b"#, with: "$1 W", options: .regularExpression)
        if let b = brand(a), !n.hasPrefix(b) { n = "\(b) \(n)" }
        return n
    }
}

// MARK: events

public struct BatteryEvent: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case chargerConnected, unplugged, heatSlowed }
    public var kind: Kind
    public var title: String
}

/// Turns the change between two readings into events. The first reading is only a baseline.
public struct BatteryEventDetector: Sendable {
    private var prev: BatterySnapshot?
    private var lastHeat: Date?
    public init() {}

    /// The heat counter rose within `BatteryRules.heatMemorySeconds`.
    public func heatSlowedNow(at now: Date) -> Bool {
        lastHeat.map { now.timeIntervalSince($0) <= BatteryRules.heatMemorySeconds } ?? false
    }

    public mutating func ingest(_ s: BatterySnapshot, at now: Date = Date()) -> [BatteryEvent] {
        defer { prev = s }
        guard let p = prev else { return [] }
        var out: [BatteryEvent] = []
        if s.externalConnected, !p.externalConnected || (p.adapter != nil && s.adapter != nil && p.adapter != s.adapter && (p.adapter?.name != s.adapter?.name || p.adapter?.watts != s.adapter?.watts)) {
            if let a = s.adapter { out.append(BatteryEvent(kind: .chargerConnected, title: "Charger connected: \(a.name) (\(a.watts) W)")) }
            else { out.append(BatteryEvent(kind: .chargerConnected, title: "Charger connected")) }
        }
        if !s.externalConnected, p.externalConnected {
            out.append(BatteryEvent(kind: .unplugged, title: "Unplugged at \(s.percent)%"))
        }
        // The counter's unit and reset rule are undocumented: only a rise between two readings proves heat is limiting now.
        if let a = p.thermallyLimitedCounter, let b = s.thermallyLimitedCounter, b > a {
            if !heatSlowedNow(at: now) { out.append(BatteryEvent(kind: .heatSlowed, title: "Charging slowed by heat")) }
            lastHeat = now
        }
        return out
    }
}

// MARK: history, chargers, energy

/// Charge % over the last 24 hours, one point per minute.
public struct BatteryHistory: Sendable, Equatable, Codable {
    public struct Point: Sendable, Equatable, Codable {
        public var t: Double; public var percent: Int; public var plugged: Bool
        public init(t: Double, percent: Int, plugged: Bool) { self.t = t; self.percent = percent; self.plugged = plugged }
    }
    public static let spacing = 60.0
    public static let window = 24.0 * 3600
    public private(set) var points: [Point] = []
    public init() {}
    public init(points: [Point]) { self.points = points }

    /// The points that make sense at `now`: not older than 24 h and not from the future (a clock that went back).
    public func trimmed(now: Double) -> BatteryHistory {
        BatteryHistory(points: points.filter { now - $0.t <= Self.window && $0.t <= now })
    }

    /// Adds a point when at least a minute passed since the last one; drops points older than 24 h or later than `t`.
    /// Returns true when a point was added.
    @discardableResult
    public mutating func add(t: Double, percent: Int, plugged: Bool) -> Bool {
        // Drop points older than 24 h, and points from the future: the wall clock went back (a manual change or an
        // NTP step), and a "last" point ahead of now would otherwise refuse every new point until the clock caught up.
        points.removeAll { t - $0.t > Self.window || $0.t > t }
        if let l = points.last, t - l.t < Self.spacing { return false }
        points.append(Point(t: t, percent: percent, plugged: plugged))
        return true
    }
}

/// Chargers seen, newest first.
public struct ChargerLog: Sendable, Equatable, Codable {
    public struct Entry: Sendable, Equatable, Codable {
        public var name: String, manufacturer: String?
        public var watts: Int
        public var first: Double, last: Double
    }
    public static let limit = 20
    public private(set) var entries: [Entry] = []
    public init() {}
    public init(entries: [Entry]) { self.entries = entries }

    /// Refresh of "last seen" for the charger already on top: at most once a minute, so a sample every 2 s does not
    /// rewrite the log (and redraw the page that shows it) 30 times a minute.
    public static let refresh = 60.0

    /// Records the charger. Returns true when the log changed.
    @discardableResult
    public mutating func seen(_ a: AdapterInfo, at t: Double) -> Bool {
        if let i = entries.firstIndex(where: { $0.name == a.name && $0.watts == a.watts && $0.manufacturer == a.manufacturer }) {
            if i == 0, t >= entries[0].last, t - entries[0].last < Self.refresh { return false }
            var e = entries.remove(at: i); e.last = t; entries.insert(e, at: 0)
        } else {
            entries.insert(Entry(name: a.name, manufacturer: a.manufacturer, watts: a.watts, first: t, last: t), at: 0)
            if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
        }
        return true
    }
}

/// Energy per app while unplugged, from the apps' own watts times the sample interval.
public struct BatteryEnergyLedger: Sendable, Equatable {
    public private(set) var joules: [String: Double] = [:]
    public init() {}
    public mutating func add(app: String, watts: Double, seconds: Double) {
        guard watts > 0, seconds > 0 else { return }
        joules[app, default: 0] += watts * seconds
    }
    public mutating func reset() { joules = [:] }
    public func top(_ n: Int) -> [(name: String, wattHours: Double)] {
        joules.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(n).map { ($0.key, $0.value / 3600) }
    }
}
