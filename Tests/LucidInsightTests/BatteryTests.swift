import Testing
import Foundation
import LucidCore
import LucidInsight

// Design capacity 6249 mAh (this Mac). 1C = 6249 mA.
private func snap(plugged: Bool = true, charging: Bool = false, full: Bool = false, pct: Int = 50, mA: Int = 0, mV: Int = 12000,
                  adapterW: Int? = 94, loadMW: Int? = 20000, inMW: Int? = 20000) -> BatterySnapshot {
    var b = BatterySnapshot(externalConnected: plugged, isCharging: charging, fullyCharged: full, percent: pct, voltageMV: mV, amperageMA: mA,
                    designCycleCount: 1000, designCapacityMAh: 6249,
                    adapter: plugged ? adapterW.map { AdapterInfo(name: "\($0)W USB-C Power Adapter", manufacturer: "Apple Inc.", watts: $0, voltageMV: 20000, currentMA: 4690) } : nil,
                    systemPowerInMW: inMW, systemLoadMW: loadMW)
    b.modelIdentifier = "MacBookPro18,2"      // a 16-inch Pro: ships with 140 W
    return b
}

@Test func stateFull() {
    #expect(BatteryRules.state(snap(full: true, pct: 100)) == .full)
    // 100% with no charge flowing counts as full even if the flag is not set
    #expect(BatteryRules.state(snap(pct: 100)) == .full)
    // unplugged is never "full"
    #expect(BatteryRules.state(snap(plugged: false, full: true, pct: 100)) == .onBattery)
}

@Test func stateChargingSpeedBoundaries() {
    // 0.7C = 4374.3 mA, 0.25C = 1562 mA
    #expect(BatteryRules.state(snap(charging: true, mA: 4500)) == .chargingFast)
    #expect(BatteryRules.state(snap(charging: true, mA: 4375)) == .chargingFast)
    #expect(BatteryRules.state(snap(charging: true, mA: 4374)) == .chargingNormal)
    #expect(BatteryRules.state(snap(charging: true, mA: 1600)) == .chargingNormal)
    #expect(BatteryRules.state(snap(charging: true, mA: 1500)) == .chargingSlow)
    #expect(BatteryRules.state(snap(charging: true, mA: 0)) == .chargingSlow)
}

@Test func stateSpeedBoundaryIsInclusive() {
    var b = snap(charging: true, mA: 700); b.designCapacityMAh = 1000
    #expect(BatteryRules.state(b) == .chargingFast)      // exactly 0.7C
    b.amperageMA = 250
    #expect(BatteryRules.state(b) == .chargingNormal)    // exactly 0.25C
    b.amperageMA = 249
    #expect(BatteryRules.state(b) == .chargingSlow)
}

@Test func stateOnHoldIsPluggedNotChargingBelowFull() {
    #expect(BatteryRules.state(snap(charging: false, pct: 80)) == .onHold)
    #expect(BatteryRules.state(snap(charging: false, pct: 99, mA: 40)) == .onHold)
}

@Test func stateDrainingWhilePlugged() {
    #expect(BatteryRules.state(snap(charging: false, pct: 58, mA: -1500)) == .pluggedDraining)
    #expect(BatteryRules.state(snap(charging: true, pct: 58, mA: -1500)) == .pluggedDraining)
    // small negative jitter is not draining
    #expect(BatteryRules.state(snap(charging: false, pct: 80, mA: -60)) == .onHold)
}

@Test func stateOnBattery() {
    #expect(BatteryRules.state(snap(plugged: false, pct: 58, mA: -2000)) == .onBattery)
}

@Test func chargeRateIsCurrentOverCapacity() {
    let r = BatteryRules.chargeRateC(snap(mA: 6249))!
    #expect(abs(r - 1.0) < 1e-9)
    var noCap = snap(mA: 1000); noCap.designCapacityMAh = nil
    #expect(BatteryRules.chargeRateC(noCap) == nil)
}

@Test func weakChargerNeedsHeadroom() {
    // 30 W charger, Mac uses 24 W: 6 W headroom < 10 W
    #expect(BatteryRules.isWeakCharger(snap(adapterW: 30, loadMW: 24000)) == true)
    // 96 W charger, Mac uses 46 W
    #expect(BatteryRules.isWeakCharger(snap(adapterW: 94, loadMW: 46000)) == false)
    // exactly the margin is not weak
    #expect(BatteryRules.isWeakCharger(snap(adapterW: 30, loadMW: 20000)) == false)
    // unknown numbers: no verdict
    #expect(BatteryRules.isWeakCharger(snap(adapterW: nil)) == nil)
    #expect(BatteryRules.isWeakCharger(snap(loadMW: nil)) == nil)
}

@Test func weakChargerReasonShownOnlyWhenSlowOrDraining() {
    let slow = BatteryPresenter.content(snap(charging: true, pct: 63, mA: 500, adapterW: 30, loadMW: 24000))
    #expect(slow.state == .chargingSlow)
    #expect(slow.reasons.count == 1)
    #expect(slow.reasons[0].text == "This charger gives only 30 W and the Mac uses 24 W, so little is left for the battery.")
    let drain = BatteryPresenter.content(snap(charging: false, pct: 58, mA: -1500, adapterW: 30, loadMW: 36000))
    #expect(drain.reasons.first?.text.hasSuffix("so the battery is still draining.") == true)
    // fast charging on a 96 W charger: no reason invented
    #expect(BatteryPresenter.content(snap(charging: true, mA: 5000)).reasons.isEmpty)
    // slow but the charger is strong: we do not know why, so no box
    #expect(BatteryPresenter.content(snap(charging: true, mA: 500, adapterW: 94, loadMW: 20000)).reasons.isEmpty)
}

@Test func onHoldDoesNotClaimOptimizedCharging() {
    let c = BatteryPresenter.content(snap(charging: false, pct: 80))
    #expect(c.sub == "Plugged in, not charging at 80%")
    #expect(c.reasons.isEmpty)
    let all = ([c.title, c.sub] + c.reasons.map(\.text)).joined(separator: " ").lowercased()
    #expect(!all.contains("optimized") && !all.contains("limit"))
}

@Test func heatReasonOnlyWhenFlaggedAndCharging() {
    let hot = BatteryPresenter.content(snap(charging: true, mA: 3000), heatSlowedNow: true)
    #expect(hot.reasons.contains { $0.text == "Charging was slowed by heat" })
    #expect(!BatteryPresenter.content(snap(charging: true, mA: 3000), heatSlowedNow: false).reasons.contains { $0.symbol == "flame.fill" })
    #expect(BatteryPresenter.content(snap(plugged: false), heatSlowedNow: true).reasons.isEmpty)
    // no temperature is invented
    #expect(!hot.reasons.map(\.text).joined().contains("\u{00B0}"))
}

@Test func timeOmittedWhenUnknownShownWhenKnown() {
    var s = snap(charging: true, mA: 3000)
    #expect(BatteryPresenter.content(s).sub == "Charging")
    s.minutesToFull = 55
    #expect(BatteryPresenter.content(s).sub == "Full in about 55 min")
    s.minutesToFull = 160
    #expect(BatteryPresenter.content(s).sub == "Full in about 2 h 40 min")
    var b = snap(plugged: false, pct: 58, mA: -2000)
    #expect(BatteryPresenter.content(b).sub == "Running on the battery")
    b.minutesToEmpty = 190
    #expect(BatteryPresenter.content(b).sub == "About 3 h 10 min left at this pace")
}

@Test func durations() {
    #expect(BatteryText.duration(minutes: 59) == "59 min")
    #expect(BatteryText.duration(minutes: 60) == "1 h")
    #expect(BatteryText.duration(minutes: 125) == "2 h 5 min")
    #expect(BatteryText.shortDuration(minutes: 190) == "3 h 10 m")
}

@Test func sidebarValues() {
    #expect(BatteryText.sidebar(snap(full: true, pct: 100)) == "100% \u{00B7} full")
    // 12 V x 5.5 A = 66 W
    #expect(BatteryText.sidebar(snap(charging: true, pct: 42, mA: 5500)) == "42% \u{00B7} +66 W")
    // 12 V x 5.47 A = 65.64 W rounds to 66, not 65
    #expect(BatteryText.sidebar(snap(charging: true, pct: 42, mA: 5470)) == "42% \u{00B7} +66 W")
    #expect(BatteryText.sidebar(snap(charging: false, pct: 80)) == "80% \u{00B7} paused")
    var b = snap(plugged: false, pct: 58, mA: -2000)
    #expect(BatteryText.sidebar(b) == "58%")
    b.minutesToEmpty = 190
    #expect(BatteryText.sidebar(b) == "58% \u{00B7} 3 h 10 m")
}

@Test func symbols() {
    #expect(BatteryText.symbol(snap(plugged: false, pct: 100)) == "battery.100percent")
    #expect(BatteryText.symbol(snap(plugged: false, pct: 70)) == "battery.75percent")
    #expect(BatteryText.symbol(snap(plugged: false, pct: 40)) == "battery.50percent")
    #expect(BatteryText.symbol(snap(plugged: false, pct: 20)) == "battery.25percent")
    #expect(BatteryText.symbol(snap(plugged: false, pct: 5)) == "battery.0percent")
    #expect(BatteryText.symbol(snap(plugged: true, pct: 5)) == "battery.100percent.bolt")
}

@Test func meterAndFlow() {
    let c = BatteryPresenter.content(snap(charging: true, mA: 3124, mV: 12000, loadMW: 26000, inMW: 92000))
    // 3124 mA / 6249 mAh = 0.5C
    #expect(abs(c.meter! - 0.4999) < 0.001)
    #expect(c.flow.map(\.value) == ["92.0 W", "26.0 W", "37.5 W"])
    #expect(BatteryPresenter.content(snap(full: true, pct: 100)).meter == nil)
}

@Test func flowShowsDashWhenUnreadable() {
    let c = BatteryPresenter.content(snap(full: true, pct: 100, loadMW: nil, inMW: nil))
    #expect(c.flow[0].value == "\u{2013}" && c.flow[1].value == "\u{2013}")
}

@Test func chargerLineAndFootnotes() {
    var s = snap(full: true, pct: 100)
    s.healthPercent = 94; s.cycleCount = 173; s.temperatureC = 30.54
    let c = BatteryPresenter.content(s)
    #expect(c.charger?.name == "Apple 94 W USB-C")
    #expect(c.charger?.electrical == "20 V \u{00D7} 4.7 A")
    #expect(c.health == "Health 94%" && c.cycles == "173 of 1000 cycles" && c.temperature == "30.5 \u{00B0}C")
    // health is never guessed
    s.healthPercent = nil
    #expect(BatteryPresenter.content(s).health == nil)
    // no adapter, no charger line
    #expect(BatteryPresenter.content(snap(plugged: false)).charger == nil)
}

@Test func healthParse() {
    let text = "  Battery Information:\n      Health Information:\n          Cycle Count: 173\n          Condition: Normal\n          Maximum Capacity: 94%\n"
    #expect(BatteryHealthReader.parse(text) == 94)
    #expect(BatteryHealthReader.parse("Maximum Capacity: n/a") == nil)
    #expect(BatteryHealthReader.parse("nothing") == nil)
}

// MARK: events

@Test func eventsConnectUnplugHeat() {
    var d = BatteryEventDetector()
    let t0 = Date(timeIntervalSince1970: 1000)
    #expect(d.ingest(snap(plugged: false, pct: 64), at: t0).isEmpty)   // baseline only
    let plug = d.ingest(snap(plugged: true, charging: true, pct: 64, mA: 3000), at: t0)
    #expect(plug.map(\.title) == ["Charger connected: 94W USB-C Power Adapter (94 W)"])
    let ev1 = d.ingest(snap(plugged: true, charging: true, pct: 65, mA: 3000), at: t0)
    #expect(ev1.isEmpty)
    let un = d.ingest(snap(plugged: false, pct: 66), at: t0)
    #expect(un.map(\.title) == ["Unplugged at 66%"])
}

@Test func eventChargerSwapWhilePlugged() {
    var d = BatteryEventDetector()
    _ = d.ingest(snap(adapterW: 94))
    let ev2 = d.ingest(snap(adapterW: 94))
    #expect(ev2.isEmpty)
    let ev3 = d.ingest(snap(adapterW: 30))
    #expect(ev3.map(\.title) == ["Charger connected: 30W USB-C Power Adapter (30 W)"])
    // same name, other rated watts is also another charger
    var sameName = snap(adapterW: 30); sameName.adapter?.watts = 61
    let evSame = d.ingest(sameName)
    #expect(evSame.map(\.title) == ["Charger connected: 30W USB-C Power Adapter (61 W)"])
}

@Test func heatEventNeedsCounterRiseAndIsDebounced() {
    var d = BatteryEventDetector()
    func s(_ n: Int?) -> BatterySnapshot { var b = snap(charging: true, mA: 3000); b.thermallyLimitedCounter = n; return b }
    let t0 = Date(timeIntervalSince1970: 5000)
    _ = d.ingest(s(7), at: t0)                                   // already > 0 at launch: no claim
    #expect(!d.heatSlowedNow(at: t0))
    let ev4 = d.ingest(s(7), at: t0.addingTimeInterval(2))
    #expect(ev4.isEmpty)
    let ev5 = d.ingest(s(8), at: t0.addingTimeInterval(4))
    #expect(ev5.map(\.title) == ["Charging slowed by heat"])
    #expect(d.heatSlowedNow(at: t0.addingTimeInterval(5)))
    #expect(d.ingest(s(9), at: t0.addingTimeInterval(6)).isEmpty)   // same episode, no second event
    #expect(!d.heatSlowedNow(at: t0.addingTimeInterval(6 + BatteryRules.heatMemorySeconds + 1)))
    // a fall (counter reset) is not heat
    let ev6 = d.ingest(s(0), at: t0.addingTimeInterval(1000))
    #expect(ev6.isEmpty)
}

// MARK: history, chargers, energy

@Test func historyDownsamplesToOnePerMinuteAndKeeps24h() {
    var h = BatteryHistory()
    let a1 = h.add(t: 0, percent: 50, plugged: false)
    let a2 = h.add(t: 30, percent: 51, plugged: false)
    let a3 = h.add(t: 60, percent: 52, plugged: false)
    #expect(a1 && !a2 && a3)
    #expect(h.points.count == 2)
    for m in 2..<(24 * 60 + 10) { h.add(t: Double(m) * 60, percent: 50, plugged: true) }
    #expect(h.points.first!.t >= Double(24 * 60 + 9) * 60 - BatteryHistory.window)
    #expect(h.points.count <= 24 * 60 + 1)
}

@Test func chargerLogMergesAndOrders() {
    var l = ChargerLog()
    let a = AdapterInfo(name: "96W", manufacturer: "Apple", watts: 94), b = AdapterInfo(name: "30W", watts: 30)
    l.seen(a, at: 10); l.seen(b, at: 20); l.seen(a, at: 30)
    #expect(l.entries.map(\.name) == ["96W", "30W"])
    #expect(l.entries[0].first == 10 && l.entries[0].last == 30)
    // same name, other watts = another charger
    l.seen(AdapterInfo(name: "96W", manufacturer: "Apple", watts: 61), at: 40)
    #expect(l.entries.count == 3)
    for i in 0..<30 { l.seen(AdapterInfo(name: "x\(i)", watts: i), at: Double(100 + i)) }
    #expect(l.entries.count == ChargerLog.limit)
}

@Test func energyLedgerRanksByWattHours() {
    var e = BatteryEnergyLedger()
    e.add(app: "Code", watts: 10, seconds: 360)     // 1 Wh
    e.add(app: "Safari", watts: 5, seconds: 360)    // 0.5 Wh
    e.add(app: "Code", watts: 10, seconds: 360)     // 2 Wh total
    e.add(app: "Idle", watts: 0, seconds: 100)      // ignored
    let t = e.top(5)
    #expect(t.map(\.name) == ["Code", "Safari"])
    #expect(abs(t[0].wattHours - 2) < 1e-9)
    e.reset()
    #expect(e.top(3).isEmpty)
}

// MARK: council 2 fixes (C2, T1, C3, O2)

@Test func fullBatteryThatDrainsIsNotFull() {
    // 100% on a charger weaker than the load: the battery gives 1.5 A, so it is draining, not full
    #expect(BatteryRules.state(snap(full: true, pct: 100, mA: -1500)) == .pluggedDraining)
    #expect(BatteryRules.state(snap(pct: 100, mA: -1500)) == .pluggedDraining)
    // jitter inside the drain threshold stays full
    #expect(BatteryRules.state(snap(full: true, pct: 100, mA: -50)) == .full)
    let c = BatteryPresenter.content(snap(full: true, pct: 100, mA: -1500))
    #expect(!c.title.contains("Full"))
}

@Test func flowShowsBatteryWattsWithTheRightSign() {
    // on battery, -2000 mA at 12 V = 24 W out of the battery
    let off = BatteryPresenter.content(snap(plugged: false, mA: -2000, mV: 12000))
    #expect(off.flow[0].label == "from the battery")
    #expect(off.flow[0].value == "24.0 W")
    // plugged in but draining, -1500 mA at 12 V = 18 W
    let drain = BatteryPresenter.content(snap(pct: 58, mA: -1500, mV: 12000))
    #expect(drain.state == .pluggedDraining)
    #expect(drain.flow[2].label == "from the battery")
    #expect(drain.flow[2].value == "18.0 W")
    // charging +3000 mA at 12 V = 36 W into the battery
    let chg = BatteryPresenter.content(snap(charging: true, pct: 40, mA: 3000, mV: 12000))
    #expect(chg.flow[2].label == "into the battery")
    #expect(chg.flow[2].value == "36.0 W")
}

@Test func historyRecoversAfterTheClockGoesBack() {
    var h = BatteryHistory()
    h.add(t: 100_000, percent: 50, plugged: false)
    h.add(t: 100_060, percent: 50, plugged: false)
    // the wall clock jumps back an hour: the two points are now in the future
    let back = h.add(t: 96_400, percent: 49, plugged: false)
    #expect(back)
    #expect(h.points.map(\.t) == [96_400])
    let next = h.add(t: 96_460, percent: 49, plugged: false)
    #expect(next)
    #expect(h.points.count == 2)
}

@Test func historyLoadDropsFuturePointsAndOldOnes() {
    let h = BatteryHistory(points: [.init(t: 0, percent: 1, plugged: false), .init(t: 90_000, percent: 2, plugged: false),
                                    .init(t: 99_000, percent: 3, plugged: true), .init(t: 100_500, percent: 4, plugged: true)])
    // now = 100_000: the first is older than 24 h (86_400 s), the last is 500 s ahead
    #expect(h.trimmed(now: 100_000).points.map(\.percent) == [2, 3])
}

@Test func chargerLogDoesNotChangeOnEveryTick() {
    var l = ChargerLog()
    let a = AdapterInfo(name: "96W", manufacturer: "Apple", watts: 94)
    let m1 = l.seen(a, at: 1000)
    #expect(m1)                       // new charger
    let m2 = l.seen(a, at: 1002)
    #expect(!m2)                      // 2 s later: nothing to write, nothing to redraw
    let m3 = l.seen(a, at: 1058)
    #expect(!m3)
    let m4 = l.seen(a, at: 1060)
    #expect(m4)                       // a minute later: "last seen" moves
    #expect(l.entries[0].last == 1060)
    let m5 = l.seen(AdapterInfo(name: "30W", watts: 30), at: 1061)
    #expect(m5)
    let m6 = l.seen(a, at: 1062)
    #expect(m6)                       // back to the first one: reorders at once
    #expect(l.entries.map(\.name) == ["96W", "30W"])
}

@Test func fansOffReadAsOffNotZeroRpm() {
    var c = CoolingState(); c.hasFans = true; c.rpm = 0
    #expect(c.stopped)
    #expect(c.shortLine == "fans off")
    #expect(c.line == "Fans off \u{2014} the Mac is cool enough without them")
    c.rpm = 2390
    #expect(!c.stopped)
}
