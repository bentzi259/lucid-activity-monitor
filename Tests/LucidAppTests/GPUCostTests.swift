import Foundation
import Testing
@testable import LucidCore

struct GPUCostTests {
    /// Measures what the new GPU readers cost per read (run with LUCID_GPU_COST=1; prints, asserts only a loose ceiling).
    @Test func readerCost() {
        guard ProcessInfo.processInfo.environment["LUCID_GPU_COST"] != nil else { return }
        func cpu() -> Double { var t = timespec(); clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &t); return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9 }
        let n = 300
        _ = GPUReader.read()
        var c0 = cpu(); for _ in 0..<n { _ = GPUReader.read() }
        let accMs = (cpu() - c0) / Double(n) * 1000
        guard let r = GPUClockReader() else { print("COST clock reader unavailable"); return }
        _ = r.read(); _ = r.read()
        c0 = cpu(); for _ in 0..<n { _ = r.read() }
        let clkMs = (cpu() - c0) / Double(n) * 1000
        print("COST accelerator read \(accMs) ms, clock read \(clkMs) ms; at 2 s cadence: \((accMs + clkMs) / 2000 * 100) % of one core")
        #expect(clkMs < 20)
    }
}
