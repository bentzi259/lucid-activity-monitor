import Testing
import Foundation
import LucidCore
@testable import LucidInsight

/// Snapshot with fans at the given actual speeds (idle 2317, top 7826 like the M5 Max) and optional extras.
private func snap(_ rpm: [Double], target: Double? = nil, thermal: Int = 0, temp: Double? = nil, groups: [GroupRecord] = []) -> Snapshot {
    var s = Syn.snapshot(groups: groups, thermal: thermal)
    s.system.fans = rpm.enumerated().map { Fan(index: $0.offset, actual: $0.element, min: 2317, max: 7826, target: target) }
    s.system.hottestSensorC = temp
    return s
}

private func le(_ v: Float) -> [UInt8] { let b = v.bitPattern; return [UInt8(b & 255), UInt8(b >> 8 & 255), UInt8(b >> 16 & 255), UInt8(b >> 24 & 255)] }

@Suite struct FanDecodeTests {
    @Test func floatLittleEndian() {
        #expect(FanDecode.value(type: "flt ", bytes: le(2390)) == 2390)
        #expect(FanDecode.value(type: "flt ", bytes: le(7826.5)) == 7826.5)
        // the same four bytes read big endian would be a nonsense number: the decoder must not do that
        #expect(FanDecode.value(type: "flt ", bytes: le(2390).reversed()) != 2390)
    }
    @Test func legacyFixedPoint() {
        // fpe2: unsigned 14.2 fixed point, big endian: 2390 rpm = 9560 = 0x2558
        #expect(FanDecode.value(type: "fpe2", bytes: [0x25, 0x58]) == 2390)
        #expect(FanDecode.value(type: "fpe2", bytes: [0x25]) == nil)
    }
    @Test func integersAndRefusals() {
        #expect(FanDecode.value(type: "ui8 ", bytes: [2]) == 2)
        #expect(FanDecode.value(type: "ui16", bytes: [0x01, 0x00]) == 256)
        #expect(FanDecode.value(type: "flt ", bytes: [1, 2]) == nil)          // wrong size
        #expect(FanDecode.value(type: "sp78", bytes: [1, 2]) == nil)          // other type: never guessed
        #expect(FanDecode.value(type: "flt ", bytes: le(.nan)) == nil)
        #expect(FanDecode.value(type: "flt ", bytes: le(.infinity)) == nil)
    }
    @Test func fansFromKeys() {
        let keys: [String: Double] = ["F0Ac": 2390, "F0Mn": 2317, "F0Mx": 7826, "F0Tg": 2388, "F1Ac": 2582, "F1Mn": 2317, "F1Mx": 7826, "F1Tg": 2579]
        let f = FanDecode.fans(count: 2) { keys[$0] }
        #expect(f?.count == 2)
        #expect(f?[0].actual == 2390 && f?[0].target == 2388 && f?[1].actual == 2582)
    }
    @Test func missingKeys() {
        // a missing target is allowed; a missing actual / min / max drops that fan only
        let keys: [String: Double] = ["F0Ac": 2390, "F0Mn": 2317, "F0Mx": 7826, "F1Mn": 2317, "F1Mx": 7826]
        let f = FanDecode.fans(count: 2) { keys[$0] }
        #expect(f?.count == 1 && f?[0].index == 0 && f?[0].target == nil)
        #expect(FanDecode.fans(count: 2) { _ in nil } == nil)
        #expect(FanDecode.fans(count: 0) { _ in 1000 } == nil)                   // no fans: nothing read
        let bad: [String: Double] = ["F0Ac": 2390, "F0Mn": 5000, "F0Mx": 4000]   // max below min
        #expect(FanDecode.fans(count: 1) { bad[$0] } == nil)
    }
    @Test func effortAndRatio() {
        let f = Fan(index: 0, actual: 2390, min: 2317, max: 7826)
        #expect(abs(f.effort - 73.0 / 5509.0) < 1e-9)
        #expect(abs(f.ratioOfMax - 2390.0 / 7826.0) < 1e-9)
        #expect(Fan(index: 0, actual: 9000, min: 2317, max: 7826).effort == 1)
        #expect(Fan(index: 0, actual: 100, min: 2317, max: 7826).effort == 0)
    }
}

@Suite struct CoolingStateTests {
    @Test func idleLine() {
        var t = FanTracker()
        let s = t.update(snap([2390, 2582]))
        #expect(s.hasFans && s.level == .idle)
        #expect(s.rpm == 2582)                       // the busiest fan
        #expect(s.line == "Fans idle \u{00B7} 2,582 rpm (33% of max)")
        #expect(s.busiestText == nil && s.heatText == nil)
    }
    @Test func levelsFromEffort() {
        // effort = (rpm - 2317) / 5509
        func level(_ rpm: Double) -> CoolingLevel { var t = FanTracker(); for _ in 0..<3 { _ = t.update(snap([rpm])) }; return t.update(snap([rpm])).level }
        #expect(level(2317 + 0.099 * 5509) == .idle)        // up to 10% is idle
        #expect(level(2317 + 0.11 * 5509) == .working)
        #expect(level(2317 + 0.599 * 5509) == .working)
        #expect(level(2317 + 0.61 * 5509) == .hard)
        #expect(level(7826 * 0.95) == .maximum)
        #expect(level(7826 * 0.94) == .hard)
    }
    @Test func medianOfThreeIgnoresOneOddSample() {
        var t = FanTracker()
        for _ in 0..<3 { _ = t.update(snap([2390])) }
        let spike = t.update(snap([7800]))
        #expect(spike.level == .idle)                   // one high sample is not enough
        #expect(t.update(snap([7800])).level >= .hard)  // two in a row are (median of 3)
    }
    @Test func hysteresisHoldsLevelNearALimit() {
        var t = FanTracker()
        let hard = 2317 + 0.62 * 5509, just = 2317 + 0.58 * 5509, low = 2317 + 0.50 * 5509
        for _ in 0..<4 { _ = t.update(snap([hard])) }
        #expect(t.update(snap([just])).level == .hard)  // 58% is inside the margin below 60%: stays hard
        for _ in 0..<4 { _ = t.update(snap([low])) }
        #expect(t.update(snap([low])).level == .working)
        // and does not climb back to hard on 58%
        for _ in 0..<4 { _ = t.update(snap([just])) }
        #expect(t.update(snap([just])).level == .working)
    }
    @Test func rampingUp() {
        var t = FanTracker()
        #expect(t.update(snap([3000], target: 3100)).rampingUp == false)
        #expect(t.update(snap([3000], target: 3200)).rampingUp == true)
        #expect(t.update(snap([3000], target: 3200)).headline.contains("speeding up"))
        #expect(t.update(snap([3000], target: nil)).rampingUp == false)
    }
    @Test func hardWordingNamesBusyAppsWithoutClaimingCause() {
        var t = FanTracker()
        let groups = [Syn.group("a", "Xcode", cpu: 3.6), Syn.group("b", "node", cpu: 1.8), Syn.group("c", "Chrome", cpu: 0.9), Syn.group("d", "Notes", cpu: 0.4),
                      Syn.group("sys", "System", kind: .system, cpu: 9)]
        var s = snap([6100, 5900], temp: 91, groups: groups)
        s.system.cpuCoresTotal = 18
        var st = t.update(s)
        for _ in 0..<2 { st = t.update(s) }
        #expect(st.level == .hard)
        #expect(st.headline == "Fans working hard to cool the Mac")
        #expect(st.busiest.map(\.name) == ["Xcode", "node", "Chrome"])      // apps only, top 3
        #expect(st.busiest.map(\.percent) == [20, 10, 5])
        let d = st.detail
        #expect(d.contains("6,100 rpm") && d.contains("busiest now: Xcode 20%, node 10%, Chrome 5% of the CPU") && d.contains("chip 91 \u{00B0}C"))
        #expect(!d.contains("because") && !d.contains("caused"))
        #expect(!d.contains("slowing"))                                    // thermal state is nominal
    }
    @Test func slowingOnlyFromSerious() {
        var t = FanTracker()
        #expect(t.update(snap([7800], thermal: 1, temp: 90)).heatText == "chip 90 \u{00B0}C")
        #expect(t.update(snap([7800], thermal: 2, temp: 90)).heatText == "chip 90 \u{00B0}C \u{00B7} macOS is slowing the chip to cool it")
        #expect(t.update(snap([7800], thermal: 3)).heatText == "macOS is slowing the chip to cool it")
    }
    @Test func maximumWording() {
        var t = FanTracker()
        var st = CoolingState()
        for _ in 0..<3 { st = t.update(snap([7826, 7800])) }
        #expect(st.level == .maximum && st.line == "Fans at maximum speed \u{00B7} 7,826 rpm (100% of max)")
    }
    @Test func noFans() {
        var t = FanTracker()
        let st = t.update(Syn.idle())
        #expect(!st.hasFans && st.effort == 0 && st.level == .idle)
        #expect(st.line == "No fans \u{2014} this Mac cools silently" && st.busiest.isEmpty)
    }
    @Test func rpmTextGrouping() {
        #expect(CoolingText.rpm(2390) == "2,390" && CoolingText.rpm(950) == "950" && CoolingText.rpm(7826.4) == "7,826" && CoolingText.rpm(10_005) == "10,005")
    }
    @Test func levelFunctionIsPure() {
        #expect(FanTracker.level(effort: 0.05, ratio: 0.3, current: .idle) == .idle)
        #expect(FanTracker.level(effort: 0.12, ratio: 0.3, current: .idle) == .working)
        #expect(FanTracker.level(effort: 0.08, ratio: 0.3, current: .working) == .working)   // hysteresis
        #expect(FanTracker.level(effort: 0.05, ratio: 0.3, current: .working) == .idle)
        #expect(FanTracker.level(effort: 0.9, ratio: 0.92, current: .maximum) == .maximum)    // holds above 91%
        #expect(FanTracker.level(effort: 0.9, ratio: 0.90, current: .maximum) == .hard)
    }
}
