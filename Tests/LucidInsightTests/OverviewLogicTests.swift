import Testing
import Foundation
@testable import LucidInsight

private func items(_ v: [(String, Double)]) -> [(id: String, value: Double)] {
    v.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }.map { (id: $0.0, value: $0.1) }
}

@Suite struct RankHysteresisTests {
    @Test func nearTiesDoNotFlip() {
        var h = RankHysteresis()
        #expect(h.update(items([("a", 1.00), ("b", 0.99)]), floor: 0.02) == ["a", "b"])
        // two apps within a hair of each other swap the lead every sample: the display never moves
        for i in 0..<40 {
            let (x, y) = i % 2 == 0 ? (1.00, 1.05) : (1.05, 1.00)
            #expect(h.update(items([("a", x), ("b", y)]), floor: 0.02) == ["a", "b"], "sample \(i)")
        }
    }

    @Test func clearLeaderTakesOverAtOnce() {
        var h = RankHysteresis()
        _ = h.update(items([("a", 1.0), ("b", 0.9), ("c", 0.5)]), floor: 0.02)
        #expect(h.update(items([("a", 1.0), ("b", 1.3), ("c", 0.5)]), floor: 0.02) == ["b", "a", "c"])
    }

    @Test func relativeMarginAloneIsNotEnoughBelowTheFloor() {
        var h = RankHysteresis()
        _ = h.update(items([("a", 0.010), ("b", 0.009)]), floor: 0.02)
        // b is 50% above a but only 0.005 cores: stays behind
        #expect(h.update(items([("a", 0.010), ("b", 0.015)]), floor: 0.02) == ["a", "b"])
    }

    @Test func staysAheadTwoSamplesThenMoves() {
        var h = RankHysteresis()
        _ = h.update(items([("a", 1.0), ("b", 0.95)]), floor: 0.02)
        #expect(h.update(items([("a", 1.0), ("b", 1.05)]), floor: 0.02) == ["a", "b"])   // first sample ahead
        #expect(h.update(items([("a", 1.0), ("b", 1.06)]), floor: 0.02) == ["b", "a"])   // second: moves
    }

    @Test func aBriefLeadResetsTheStreak() {
        var h = RankHysteresis()
        _ = h.update(items([("a", 1.0), ("b", 0.95)]), floor: 0.02)
        _ = h.update(items([("a", 1.0), ("b", 1.05)]), floor: 0.02)
        _ = h.update(items([("a", 1.1), ("b", 1.05)]), floor: 0.02)                      // a back in front
        #expect(h.update(items([("a", 1.0), ("b", 1.05)]), floor: 0.02) == ["a", "b"])   // b's lead counts as 1 again
    }

    @Test func membershipChangesApplyAtOnce() {
        var h = RankHysteresis()
        _ = h.update(items([("a", 1.0), ("b", 0.9), ("c", 0.5)]), floor: 0.02)
        // a new app enters at its true position, even 2% above b
        #expect(h.update(items([("a", 1.0), ("n", 0.92), ("b", 0.9), ("c", 0.5)]), floor: 0.02) == ["a", "n", "b", "c"])
        // an app that leaves is gone at once
        #expect(h.update(items([("a", 1.0), ("b", 0.9), ("c", 0.5)]), floor: 0.02) == ["a", "b", "c"])
    }

    @Test func aMoverClimbsSeveralPlaces() {
        var h = RankHysteresis()
        _ = h.update(items([("a", 1.0), ("b", 0.8), ("c", 0.6), ("d", 0.1)]), floor: 0.02)
        #expect(h.update(items([("a", 1.0), ("b", 0.8), ("c", 0.6), ("d", 2.0)]), floor: 0.02) == ["d", "a", "b", "c"])
    }

    @Test func jitterMovesFarLessThanASortWould() {
        var h = RankHysteresis()
        var state: UInt64 = 12345
        func jitter() -> Double { state = state &* 6364136223846793005 &+ 1442695040888963407; return Double(state >> 11) / Double(1 << 53) * 0.06 - 0.03 }
        let base: [(String, Double)] = [("a", 1.00), ("b", 0.97), ("c", 0.95), ("d", 0.93)]
        var shown = h.update(items(base), floor: 0.02), sorted = shown
        var moves = 0, sortMoves = 0
        for _ in 0..<300 {
            let now = items(base.map { ($0.0, $0.1 * (1 + jitter())) })
            let o = h.update(now, floor: 0.02)
            if o != shown { moves += 1 }
            shown = o
            let s = now.map(\.id)
            if s != sorted { sortMoves += 1 }
            sorted = s
        }
        #expect(sortMoves > 100)
        #expect(moves * 4 < sortMoves, "hysteresis \(moves) vs plain sort \(sortMoves)")
    }
}

@Suite struct EventCoalescerTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }

    @Test func shortLivedRunsFoldIntoOneRowPerName() {
        var c = EventCoalescer()
        c.start(name: "sleep", count: 7, target: "p1", now: at(0))
        c.exit(name: "sleep", count: 7, target: nil, lifetime: 2, now: at(2))
        #expect(c.rows.count == 1)
        #expect(c.rows[0].kind == .churn)
        #expect(c.texts[c.rows[0].id]?.detail == "\u{00B7} 7 short-lived runs")
        // more churn of the same name: same row, only the text changes
        let before = c.rows
        c.start(name: "sleep", count: 3, target: "p2", now: at(4))
        c.exit(name: "sleep", count: 3, target: nil, lifetime: 2, now: at(6))
        #expect(c.rows == before)
        #expect(c.texts[before[0].id]?.count == 10)
        #expect(c.texts[before[0].id]?.at == at(6))
    }

    @Test func aNewNameAddsOneRowAtTheTop() {
        var c = EventCoalescer()
        c.exit(name: "sleep", count: 1, target: nil, lifetime: 2, now: at(0))
        c.exit(name: "grep", count: 2, target: nil, lifetime: 4, now: at(2))
        #expect(c.rows.map(\.name) == ["grep", "sleep"])
    }

    @Test func realExitsAndStartsStayRows() {
        var c = EventCoalescer()
        c.exit(name: "Safari", count: 1, target: "g", lifetime: 3600, now: at(0))
        c.exit(name: "Notes", count: 1, target: "g", lifetime: nil, now: at(2))
        c.start(name: "Mail", count: 1, target: "m", now: at(4))
        #expect(c.rows.map(\.kind) == [.start, .exit, .exit])
        #expect(c.rows.map(\.name) == ["Mail", "Notes", "Safari"])
    }

    @Test func repeatedStartsOfOneNameShareARow() {
        var c = EventCoalescer()
        c.start(name: "node", count: 1, target: "a", now: at(0))
        c.start(name: "node", count: 2, target: "b", now: at(2))
        #expect(c.rows.count == 1)
        #expect(c.texts[c.rows[0].id]?.detail == "started \u{00D7}3")
        #expect(c.targets[c.rows[0].id] == "b")
    }

    @Test func spikesFoldPerNameAndKeepTheLargest() {
        var c = EventCoalescer()
        c.spike(name: "Xcode", delta: 0.5, target: "x", now: at(0))
        c.spike(name: "Xcode", delta: 0.9, target: "x", now: at(2))
        c.spike(name: "Xcode", delta: 0.4, target: "x", now: at(4))
        #expect(c.rows.count == 1)
        #expect(c.texts[c.rows[0].id]?.detail == "+0.9 cores \u{00D7}3")
    }

    @Test func rowsExpireAfterSixtySecondsWithoutNews() {
        var c = EventCoalescer()
        c.exit(name: "sleep", count: 1, target: nil, lifetime: 2, now: at(0))
        c.exit(name: "Notes", count: 1, target: nil, lifetime: nil, now: at(30))
        c.expire(now: at(61))
        #expect(c.rows.map(\.name) == ["Notes"])
        #expect(c.texts.count == 1)
        c.exit(name: "Notes", count: 1, target: nil, lifetime: nil, now: at(80))   // news keeps a row alive
        c.expire(now: at(100))
        #expect(c.rows.count == 1)
    }
}
