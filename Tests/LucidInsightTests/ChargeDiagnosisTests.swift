import Testing
import Foundation
@testable import LucidCore
@testable import LucidInsight

// The four readings measured on a 14-inch MacBook Pro (Apple 96 W adapter, 94 W negotiated, 72%),
// plus the cases around them. 1C = 6249 mA (design capacity).

private func mac(pct: Int = 72, charging: Bool = true, mA: Int, wallW: Double?, loadW: Double?, target: Int? = 2315,
                 cellMax: Int? = 4130, limit: Int? = 4150, adapterW: Int = 94, adapterName: String = "96W USB-C Power Adapter",
                 design: Int = 6249, slow: Int? = 0, notCharging: Int? = 0, counter: Int? = 0, stamp: Int? = nil,
                 plugged: Bool = true, model: String? = "MacBookPro18,3") -> BatterySnapshot {
    var snap = BatterySnapshot(externalConnected: plugged, isCharging: charging, percent: pct, voltageMV: 12400, amperageMA: mA,
                    minutesToFull: 104, cycleCount: 200, designCycleCount: 1000, nominalCapacityMAh: 5600, designCapacityMAh: design,
                    adapter: plugged ? AdapterInfo(name: adapterName, manufacturer: "Apple Inc.", watts: adapterW, voltageMV: 20000, currentMA: 4690) : nil,
                    systemPowerInMW: wallW.map { Int($0 * 1000) }, systemLoadMW: loadW.map { Int($0 * 1000) }, adapterLossMW: 2600,
                    chargingCurrentMA: target, chargingVoltageMV: limit, thermallyLimitedCounter: counter,
                    slowChargingReason: slow, notChargingReason: notCharging, cellVoltageMaxMV: cellMax, telemetryStamp: stamp)
    snap.modelIdentifier = model
    return snap
}
private func cause(_ b: BatterySnapshot, heat: Bool = false, previous: ChargeCause? = nil) -> ChargeCause {
    ChargeDiagnosis.cause(b, power: .raw(b), heatNow: heat, previous: previous)
}
private let xcode = PowerUser(name: "Xcode", watts: 11.8), node = PowerUser(name: "node", watts: 9.1), chrome = PowerUser(name: "Chrome", watts: 6.4)

// MARK: the four real readings

@Test func readingA_chargerAtItsLimit() {
    let b = mac(mA: 1417, wallW: 85.6, loadW: 69.7)
    #expect(BatteryRules.state(b) == .chargingSlow)         // 0.23C: the old rule said only "SLOW"
    #expect(cause(b) == .chargerAtLimit)
    let c = BatteryPresenter.content(b, topUsers: [xcode, node, chrome])
    #expect(c.pill == "SLOWED: MAC BUSY" && c.tone == .amber)
    #expect(c.reasons[0].text == "Your Apple 96 W charger is fine but at its limit: it gives 86 W and the Mac itself is using 70 W, so only 18 W goes into the battery.")
    #expect(c.reasons[1].text == "Using the most power now: Xcode 11.8 W, node 9.1 W, Chrome 6.4 W.")
    #expect(c.reasons[2].text == "Charging speeds up when Xcode finishes or is quit.")
    #expect(c.intake == "Into the battery 17.6 W (about 25 %/h)")
    #expect(c.sub == "Full in about 1 h 44 min")
    #expect(c.charger?.name == "Apple 96 W USB-C" && c.charger?.electrical == "20 V \u{00D7} 4.7 A" && c.charger?.verdict == "right charger for this Mac")
}

@Test func readingsBandC_chargerAtItsLimit() {
    let b = mac(mA: 307, wallW: 87.7, loadW: 94.8, target: nil, cellMax: nil)
    #expect(cause(b) == .chargerAtLimit)
    let c = BatteryPresenter.content(b, topUsers: [node])
    #expect(c.reasons[0].text.hasPrefix("Your Apple 96 W charger is fine but at its limit: it gives 88 W and the Mac itself is using 95 W, so only 4 W goes"))
    let c2 = mac(mA: 306, wallW: 85.7, loadW: 77.3)
    #expect(cause(c2) == .chargerAtLimit)
    #expect(BatteryPresenter.content(c2).reasons[0].text.hasSuffix("it gives 86 W and the Mac itself is using 77 W, so only 4 W goes into the battery."))
}

@Test func readingD_dischargingWhilePluggedIn() {
    let b = mac(charging: false, mA: -1520, wallW: 88.1, loadW: 103.1, cellMax: 4070)
    #expect(BatteryRules.state(b) == .pluggedDraining)
    #expect(cause(b) == .chargerAtLimit)
    let c = BatteryPresenter.content(b, topUsers: [xcode])
    #expect(c.pill == "DRAINING" && c.tone == .red)
    #expect(c.reasons[0].text == "Your Apple 96 W charger is fine but at its limit: it gives 88 W but the Mac is using 103 W, so the battery is giving 19 W as well.")
    #expect(c.reasons[2].text == "The battery stops draining when Xcode finishes or is quit.")
}

@Test func idleMarkerShowsWhatIsPossible() {
    let b = mac(mA: 1417, wallW: 85.6, loadW: 69.7)
    // 94 W - 10 W = 84 W, capped by target 2315 mA x 12.4 V = 28.7 W
    let w = ChargeDiagnosis.idlePotentialW(b)!
    #expect(abs(w - 28.706) < 0.01)
    let c = BatteryPresenter.content(b)
    #expect(c.idleMeter != nil && c.idleMeter! > c.meter! + 0.1)
    // without a charger target: adapter - 10 W
    #expect(ChargeDiagnosis.idlePotentialW(mac(mA: 1000, wallW: 80, loadW: 70, target: nil)) == 84)
    // the marker is only for slowed charging
    #expect(BatteryPresenter.content(mac(pct: 85, mA: 1200, wallW: 40, loadW: 20)).idleMeter == nil)
}

// MARK: taper, heat, weak, hold

@Test func taperAt85PercentWithHeadroomIsTealAndNeverSlow() {
    let b = mac(pct: 85, mA: 1100, wallW: 40, loadW: 20, cellMax: 4000)
    #expect(cause(b) == .tapering)
    let c = BatteryPresenter.content(b)
    #expect(c.pill == "TOPPING UP" && c.tone == .teal && c.title == "Topping up")
    #expect(c.reasons[0].text == "Charging gently as the battery fills, which is normal and protects the battery. The battery is at 85%.")
    let all = ([c.pill, c.title, c.sub] + c.reasons.map(\.text)).joined(separator: " ").lowercased()
    #expect(!all.contains("slow"))
    #expect(c.reasons.allSatisfy { $0.tone == .teal })
}

@Test func taperFromCellVoltageAndFromTargetCurrent() {
    // 60% but the highest cell is 20 mV under its limit
    let v = mac(pct: 60, mA: 1500, wallW: 40, loadW: 20, cellMax: 4130)
    #expect(cause(v) == .tapering)
    #expect(BatteryPresenter.content(v).reasons[0].text.hasSuffix("The cells are at 4.13 V of a 4.15 V limit."))
    // 60%, cells low, but the battery takes less than the charger target while the charger has headroom
    let t = mac(pct: 60, mA: 1000, wallW: 40, loadW: 20, cellMax: 3900)
    #expect(cause(t) == .tapering)
    // no headroom claim without readings: 60%, cells low, no telemetry -> nothing is blamed
    #expect(cause(mac(pct: 60, mA: 1000, wallW: nil, loadW: nil, cellMax: 3900)) == .none)
    // a pack-level ChargingVoltage (3 cells, 12.45 V) is read per cell
    #expect(cause(mac(pct: 60, mA: 1500, wallW: 40, loadW: 20, cellMax: 4130, limit: 12450)) == .tapering)
}

@Test func fastChargingIsJustFast() {
    let b = mac(pct: 40, mA: 4800, wallW: 60, loadW: 12, target: 4800, cellMax: 3900)
    #expect(cause(b) == .none)
    let c = BatteryPresenter.content(b)
    #expect(c.pill == "FAST" && c.reasons.isEmpty && c.idleMeter == nil)
    // even at the charger's limit a fast rate stays "FAST"
    #expect(BatteryPresenter.content(mac(pct: 40, mA: 4500, wallW: 88, loadW: 20, target: 4800, cellMax: 3900)).pill == "FAST")
}

@Test func heatFromSlowChargingReasonOrRisingCounter() {
    let b = mac(pct: 50, mA: 2000, wallW: 40, loadW: 20, cellMax: 3900, slow: 3)
    #expect(cause(b) == .heat)
    let c = BatteryPresenter.content(b)
    #expect(c.pill == "SLOWED: HEAT" && c.tone == .red)
    #expect(c.reasons[0].text.contains("code 3") && c.reasons[0].text.contains("too warm"))
    // the counter rising (heatNow) with no reason code
    let h = mac(pct: 50, mA: 2000, wallW: 40, loadW: 20, cellMax: 3900)
    #expect(cause(h, heat: true) == .heat)
    #expect(BatteryPresenter.content(h, heatSlowedNow: true).reasons.contains { $0.text == "Charging was slowed by heat" })
    // zero reason, flat counter: no heat
    #expect(cause(h) != .heat)
}

@Test func weakThirtyWattChargerIsBlamedOnlyThen() {
    let b = mac(pct: 63, mA: 500, wallW: 28, loadW: 24, adapterW: 30, adapterName: "30W USB-C Power Adapter", model: "MacBookPro18,2")
    #expect(cause(b) == .weakCharger)
    let c = BatteryPresenter.content(b)
    #expect(c.pill == "SLOW: WEAK CHARGER")
    #expect(c.reasons[0].text == "This charger gives only 30 W and the Mac uses 24 W, so little is left for the battery.")
    #expect(c.charger?.verdict == "weaker than this Mac needs" && c.charger?.verdictOK == false)
    // the good charger at its limit is never called weak
    #expect(cause(mac(mA: 1417, wallW: 85.6, loadW: 69.7)) != .weakCharger)
}

@Test func onHoldGivesTheBatterysReasonIfKnown() {
    let plain = BatteryPresenter.content(mac(pct: 80, charging: false, mA: 0, wallW: 20, loadW: 18))
    #expect(plain.state == .onHold && plain.title == "Plugged in \u{00B7} On hold at 80%" && plain.sub == "Plugged in, not charging at 80%")
    #expect(plain.reasons.isEmpty)
    let known = mac(pct: 80, charging: false, mA: 0, wallW: 20, loadW: 18, notCharging: 5)
    #expect(cause(known) == .held)
    let c = BatteryPresenter.content(known)
    #expect(c.reasons.count == 1 && c.reasons[0].text.contains("code 5") && c.reasons[0].tone == .lime)
}

@Test func chargerFitIsCarefulAboutWhatItSays() {
    let mbp14 = mac(mA: 1000, wallW: 50, loadW: 20)                     // 14-inch Pro (ships with 67 W or more)
    let a96 = mbp14.adapter!
    #expect(ChargeDiagnosis.fit(a96, mbp14)?.fit == .right)
    #expect(ChargeDiagnosis.fit(a96, mac(mA: 1000, wallW: 50, loadW: 20, model: nil)) == nil, "an unlisted 72 Wh Mac is not judged")
    let mbp16 = mac(mA: 1000, wallW: 50, loadW: 20, design: 8700, model: "MacBookPro18,2")
    #expect(ChargeDiagnosis.fit(a96, mbp16)?.text == "works, but fast charging on this Mac needs 140 W")
    var a140 = a96; a140.watts = 140
    #expect(ChargeDiagnosis.fit(a140, mbp16)?.fit == .right)
    // a 16-inch-class pack of an unlisted model is still judged by its size
    let big = mac(mA: 1000, wallW: 50, loadW: 20, design: 8700, model: nil)
    #expect(ChargeDiagnosis.fit(a140, big)?.fit == .right)
    var w = a96; w.isWireless = true
    #expect(ChargeDiagnosis.fit(w, mbp14) == nil)
    var none = mbp14; none.designCapacityMAh = nil; none.nominalCapacityMAh = nil; none.modelIdentifier = nil
    #expect(ChargeDiagnosis.fit(a96, none) == nil)
}

// MARK: charger rules per model

@Test func appleSuppliedChargerIsNeverWeak() {
    // MacBook Air 15-inch (66.5 Wh pack, 35 W charger): the 3-cell Wh guess used to put it in the 14-inch class.
    let air15 = mac(pct: 40, mA: 2500, wallW: 33, loadW: 8, adapterW: 35, adapterName: "35W Dual USB-C Port Compact Power Adapter", design: 5800, model: "Mac14,15")
    #expect(ChargeDiagnosis.designWh(air15)! > 60)
    #expect(cause(air15) != .weakCharger)
    let f = ChargeDiagnosis.fit(air15.adapter!, air15)
    #expect(f?.fit == .right && f?.text == "right charger for this Mac")
    // the same Mac on a 20 W phone charger is weak
    var weak = air15; weak.adapter!.watts = 20
    #expect(ChargeDiagnosis.fit(weak.adapter!, weak)?.fit == .weak)
    // Air 13-inch with its 30 W charger (reported as 29 W): right
    var air13 = mac(pct: 40, mA: 2500, wallW: 28, loadW: 6, adapterW: 29, design: 4400, model: "Mac14,2")
    #expect(ChargeDiagnosis.fit(air13.adapter!, air13)?.fit == .right)
    air13.adapter!.watts = 30
    #expect(ChargeDiagnosis.weakBelowW(air13) == 25)
}

@Test func unknownModelOnlyCallsAClearlyTooSmallChargerWeak() {
    var b = mac(pct: 40, mA: 800, wallW: 20, loadW: 15, adapterW: 20, model: "Mac99,1")
    #expect(ChargeDiagnosis.weakBelowW(b) == 25)
    #expect(ChargeDiagnosis.fit(b.adapter!, b)?.fit == .weak)
    b.adapter!.watts = 30
    #expect(ChargeDiagnosis.fit(b.adapter!, b) == nil)
    b.modelIdentifier = nil
    #expect(AppleChargers.suppliedWatts(model: nil) == nil)
}

@Test func cellCountScalesTheDesignEnergyAndTheCellLimit() {
    var b = mac(mA: 1000, wallW: 50, loadW: 20, design: 6000)
    let three = ChargeDiagnosis.designWh(b)!
    b.cellCount = 4
    #expect(abs(ChargeDiagnosis.designWh(b)! - three * 4 / 3) < 0.01)
    var p = mac(mA: 1000, wallW: 50, loadW: 20, limit: 16736)           // pack value, 4 cells
    p.cellCount = 4
    #expect(ChargeDiagnosis.cellLimitMV(p) == 4184)
}

// MARK: smoothing, staleness, hysteresis

@Test func medianOfLastThreeTelemetryReadings() {
    var s = PowerSmoother()
    let t0 = Date(timeIntervalSince1970: 1000)
    var p = s.ingest(mac(mA: 1000, wallW: 85, loadW: 70, stamp: 1), at: t0)
    p = s.ingest(mac(mA: 1000, wallW: 60, loadW: 40, stamp: 2), at: t0 + 30)        // a dip
    p = s.ingest(mac(mA: 1000, wallW: 87, loadW: 72, stamp: 3), at: t0 + 60)
    #expect(p.wallW == 85 && p.loadW == 70)
    // ticks between refreshes (same stamp) add nothing
    for i in 1...5 { p = s.ingest(mac(mA: 1000, wallW: 87, loadW: 72, stamp: 3), at: t0 + 60 + Double(i) * 2) }
    #expect(p.wallW == 85)
    p = s.ingest(mac(mA: 1000, wallW: 88, loadW: 73, stamp: 4), at: t0 + 90)         // window: 60, 87, 88
    #expect(p.wallW == 87)
    #expect(PowerSmoother.median([1, 5]) == 3 && PowerSmoother.median([]) == nil)
}

@Test func staleTelemetryIsHiddenNotTrusted() {
    var s = PowerSmoother()
    let t0 = Date(timeIntervalSince1970: 1000)
    _ = s.ingest(mac(mA: 1417, wallW: 85, loadW: 70, stamp: 7), at: t0)
    let fresh = s.ingest(mac(mA: 1417, wallW: 85, loadW: 70, stamp: 7), at: t0 + 100)
    #expect(!fresh.stale && fresh.wallW == 85)
    let old = s.ingest(mac(mA: 1417, wallW: 85, loadW: 70, stamp: 7), at: t0 + 200)
    #expect(old.stale && old.wallW == nil && old.loadW == nil)
    let b = mac(mA: 1417, wallW: 85, loadW: 70, stamp: 7)
    #expect(ChargeDiagnosis.cause(b, power: old) != .chargerAtLimit)
    let c = BatteryPresenter.content(b, power: old)
    #expect(c.flow[0].value == "\u{2013}" && c.flow[1].value == "\u{2013}" && c.flow[0].tip.contains("Not refreshed"))
    // a new refresh clears it
    #expect(!s.ingest(mac(mA: 1417, wallW: 85, loadW: 70, stamp: 8), at: t0 + 210).stale)
}

@Test func causeDoesNotFlipFlop() {
    // limit with hysteresis: 87% of 94 W is not "at limit" by itself, but stays so once flagged
    let b = mac(mA: 1417, wallW: 81.8, loadW: 60)           // 87.0%
    #expect(cause(b, previous: nil) != .chargerAtLimit)
    #expect(cause(b, previous: .chargerAtLimit) == .chargerAtLimit)
    #expect(cause(mac(mA: 1417, wallW: 80, loadW: 60), previous: .chargerAtLimit) != .chargerAtLimit)   // 85%: released
    // tracker: a new cause needs 3 ticks in a row
    var t = ChargeCauseTracker()
    #expect(t.update(raw: .chargerAtLimit, active: true) == .chargerAtLimit)       // first answer at once
    #expect(t.update(raw: .tapering, active: true) == .chargerAtLimit)
    #expect(t.update(raw: .chargerAtLimit, active: true) == .chargerAtLimit)      // a blip resets the count
    #expect(t.update(raw: .tapering, active: true) == .chargerAtLimit)
    #expect(t.update(raw: .tapering, active: true) == .chargerAtLimit)
    #expect(t.update(raw: .tapering, active: true) == .tapering)
    #expect(t.update(raw: .none, active: false) == .none)                          // unplugged: reset
}

@Test func snapshotReadsTheNewFields() throws {
    let props: [String: Any] = [
        "CurrentCapacity": 72, "ExternalConnected": true, "IsCharging": true, "Voltage": 12400, "Amperage": 1417,
        "CellVoltage": [4130, 4125, 4128], "AvgTimeToFull": 104,
        "ChargerData": ["SlowChargingReason": 0, "NotChargingReason": 7, "ChargerInhibitReason": 0, "ChargingVoltage": 4150, "ChargingCurrent": 2315] as [String: Any],
        "PowerTelemetryData": ["SystemPowerIn": 85600, "SystemLoad": 69700, "SystemPowerInAccumulatorCount": 100, "SystemLoadAccumulatorCount": 50] as [String: Any],
    ]
    let b = try #require(BatterySource.snapshot { props[$0] })
    #expect(b.cellVoltageMaxMV == 4130 && b.slowChargingReason == 0 && b.notChargingReason == 7 && b.chargerInhibitReason == 0)
    #expect(b.telemetryStamp == 150 && b.chargingCurrentMA == 2315 && b.minutesToFull == 104)
}
