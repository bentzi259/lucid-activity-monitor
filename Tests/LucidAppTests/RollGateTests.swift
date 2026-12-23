import Testing
import Foundation
@testable import Lucid

@MainActor @Suite struct RollGateTests {
    @Test func rollsAtMostEveryGapAndAnswersTheSameTextAlike() {
        let g = RollGate(), t0 = Date(timeIntervalSince1970: 1000)
        #expect(g.roll("1", now: t0))
        #expect(g.roll("1", now: t0.addingTimeInterval(0.1)))           // same text, same answer (body re-evaluation)
        #expect(!g.roll("2", now: t0.addingTimeInterval(1)))            // 1 s later: snaps
        #expect(!g.roll("2", now: t0.addingTimeInterval(5)))            // still the same text: same answer
        #expect(!g.roll("3", now: t0.addingTimeInterval(2.9)))
        #expect(g.roll("4", now: t0.addingTimeInterval(3.0)))           // gap reached: rolls
        #expect(!g.roll("5", now: t0.addingTimeInterval(4)))
    }
}
