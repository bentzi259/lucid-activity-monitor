import Foundation
import Testing
@testable import LucidInsight

@Suite struct FanMotionTests {
    @Test func apparentSpeedRisesWithRpmAndStaysReadable() {
        #expect(FanMotion.apparentRevPerSec(rpm: 0) == 0)
        var last = 0.0
        for rpm in stride(from: 100.0, through: 9000.0, by: 100) {
            let v = FanMotion.apparentRevPerSec(rpm: rpm)
            #expect(v > last - 1e-12 && v <= 2.4); last = v
        }
        // at 60 frames a second the biggest step is far below half a blade pitch of a 7-blade rotor: no wagon-wheel aliasing
        #expect(FanMotion.apparentRevPerSec(rpm: 7826) * 2 * .pi / 60 < (2 * .pi / 7) / 2)
        #expect(FanMotion.apparentRevPerSec(rpm: 7826) > 1.5 * FanMotion.apparentRevPerSec(rpm: 2317))   // the speeds stay distinguishable
    }
    @Test func blurCarriesTheRealSpeed() {
        var last = -1.0
        for r in stride(from: 0.0, through: 1.0, by: 0.05) { let b = FanMotion.blurPitches(ratioOfMax: r); #expect(b > last); last = b }
        #expect(FanMotion.blurPitches(ratioOfMax: 0.3) < 0.5)      // idle: blades still separate
        #expect(FanMotion.blurPitches(ratioOfMax: 1.0) > 0.9)      // top: a soft disc
    }
    @Test func angleNeverJumpsWhenTheRpmChanges() {
        var a = 0.0, rpm = 2317.0
        for f in 0..<600 {
            if f == 300 { rpm = 7826 }                              // a sudden change of speed
            let n = FanMotion.advance(angle: a, rpm: rpm, dt: 1.0 / 60)
            var d = n - a; if d < -.pi { d += 2 * .pi }
            #expect(d >= 0 && d < 0.25); a = n                      // never more than 14 degrees a frame
        }
    }
    @Test func airflowSpeedGrowsWithEffort() {
        #expect(FanMotion.airSpeed(effort: 0) < FanMotion.airSpeed(effort: 0.5) && FanMotion.airSpeed(effort: 0.5) < FanMotion.airSpeed(effort: 1))
    }
}
