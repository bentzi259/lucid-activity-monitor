import Testing
import Foundation
import LucidDesign

/// Sorting on Fmt.shown* must agree with what the cells print: the same text gives the same number, and a larger
/// value never gets a smaller number.
private struct Pair: Sendable { var text: @Sendable (Double) -> String; var shown: @Sendable (Double) -> Double; var lo: Double; var hi: Double; var name: String }

private let pairs: [Pair] = [
    Pair(text: Fmt.cores, shown: Fmt.shownCores, lo: 1e-4, hi: 40, name: "cores"),
    Pair(text: Fmt.watts, shown: Fmt.shownWatts, lo: 1e-4, hi: 120, name: "watts"),
    Pair(text: Fmt.percent, shown: Fmt.shownPercent, lo: 1e-3, hi: 100, name: "percent"),
    Pair(text: { Fmt.bytes(UInt64($0)) }, shown: { Fmt.shownBytes(UInt64($0)) }, lo: 1, hi: 60e9, name: "bytes"),
    Pair(text: Fmt.rate, shown: Fmt.shownRate, lo: 0.1, hi: 2e9, name: "rate"),
]

@Test func shownValuesMatchTheText() {
    var rng = Mix(seed: 7)
    for p in pairs {
        var sameText = 0
        for _ in 0..<20_000 {
            let v = p.lo * pow(p.hi / p.lo, rng.unit())
            let w = v * (1 + (rng.unit() - 0.5) * 0.02)   // a near neighbour, often with the same text
            if p.text(v) == p.text(w) {
                sameText += 1
                #expect(p.shown(v) == p.shown(w), "\(p.name): \(v) and \(w) both print \(p.text(v))")
            }
            let (a, b) = v < w ? (v, w) : (w, v)
            #expect(p.shown(a) <= p.shown(b), "\(p.name): \(a) < \(b) but shown \(p.shown(a)) > \(p.shown(b))")
        }
        #expect(sameText > 2_000, "\(p.name): the test must hit many same-text pairs")
    }
}

@Test func shownCoresExamples() {
    #expect(Fmt.shownCores(0.004) == 0)                         // "idle"
    #expect(Fmt.shownCores(0.0149) == Fmt.shownCores(0.0051))   // both "0.01 cores"
    #expect(Fmt.shownCores(0.016) > Fmt.shownCores(0.014))      // "0.02" vs "0.01"
    #expect(Fmt.shownCores(2.04) == Fmt.shownCores(1.96))       // both "2.0 cores"
}

private struct Mix {
    var s: UInt64
    init(seed: UInt64) { s = seed }
    mutating func unit() -> Double {
        s &+= 0x9E37_79B9_7F4A_7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }
}

/// Rates are decimal everywhere (1 MB/s = 1,000,000 B/s), the way macOS shows transfer rates.
@Test func ratesAreDecimal() {
    #expect(Fmt.rate(0) == "0 B/s")
    #expect(Fmt.rate(999) == "999 B/s")
    #expect(Fmt.rate(1_000) == "1 KB/s")
    #expect(Fmt.rate(999_000) == "999 KB/s")
    #expect(Fmt.rate(1_000_000) == "1.0 MB/s")
    #expect(Fmt.rate(1_048_576) == "1.0 MB/s")
    #expect(Fmt.rate(99_000_000) == "99.0 MB/s")
    #expect(Fmt.rate(100_000_000) == "100 MB/s")
}
