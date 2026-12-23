import Foundation
import IOKit

// What can be read about the GPU without root, and how it is decoded. The decoders are pure (no IOKit), so tests feed them fixtures.
// Sources, each checked on an Apple M-series Mac (macOS 26):
//   IOAccelerator PerformanceStatistics   "In use system memory", "Alloc system memory", "recoveryCount", "Renderer/Tiler Utilization %"
//   AGXAccelerator "gpu-core-count"        number of GPU cores
//   IOReport group "GPU Stats", subgroup "GPU Performance States", channel GPUPH: time spent in OFF, P1 ... P15
//   pmgr "voltage-states9"                 DVFS table: (frequency in Hz, millivolts) per state; row 0 is OFF (0 Hz), rows 1... are P1...
//     verified: under a full compute load GPUPH sat 100% in P13 and the table's last row is 1620 MHz (the top speed).
// Not readable: memory per process (the accelerator's user clients carry only AppUsage / accumulatedGPUTime).

public struct GPUDetail: Sendable, Equatable {
    /// GPU core count (AGXAccelerator "gpu-core-count").
    public var cores: Int? = nil
    public var rendererPercent: Double? = nil
    public var tilerPercent: Double? = nil
    /// Memory the GPU drivers have in use / have allocated (unified memory: the same RAM the apps use).
    public var memInUse: UInt64? = nil
    public var memAllocated: UInt64? = nil
    /// Number of GPU resets (recoveries) since boot.
    public var recoveryCount: Int? = nil
    /// Average clock over the part of the last interval in which the GPU was on, MHz. nil when it was off the whole time or the table could not be matched.
    public var freqMHz: Double? = nil
    /// Top clock of this GPU (last row of the DVFS table), MHz.
    public var maxFreqMHz: Double? = nil
    public init() {}
}

public enum GPUDecode {
    /// IOAccelerator PerformanceStatistics -> numbers. A missing key stays nil.
    public static func detail(from ps: [String: Any]) -> GPUDetail {
        func num(_ k: String) -> Double? { (ps[k] as? NSNumber)?.doubleValue }
        var d = GPUDetail()
        d.rendererPercent = num("Renderer Utilization %")
        d.tilerPercent = num("Tiler Utilization %")
        if let v = num("In use system memory"), v >= 0 { d.memInUse = UInt64(v) }
        if let v = num("Alloc system memory"), v >= 0 { d.memAllocated = UInt64(v) }
        if let v = num("recoveryCount"), v >= 0 { d.recoveryCount = Int(v) }
        return d
    }

    /// pmgr "voltage-states9": (frequency Hz, millivolts) pairs, little endian. Returns the P-state clocks in MHz (the 0 Hz OFF row dropped),
    /// or nil when the bytes do not look like a GPU table (row 0 not 0 Hz, clocks not rising, or outside 100 ... 5000 MHz).
    public static func dvfsTable(_ bytes: [UInt8]) -> [Double]? {
        guard bytes.count >= 16, bytes.count % 8 == 0 else { return nil }
        var rows: [Double] = []
        for i in stride(from: 0, to: bytes.count, by: 8) {
            let hz = UInt32(bytes[i]) | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2]) << 16 | UInt32(bytes[i + 3]) << 24
            rows.append(Double(hz) / 1e6)
        }
        guard rows[0] == 0 else { return nil }
        let clocks = Array(rows.dropFirst())
        guard clocks.allSatisfy({ $0 >= 100 && $0 <= 5000 }), zip(clocks, clocks.dropFirst()).allSatisfy({ $0 < $1 }) else { return nil }
        return clocks
    }

    /// Clock from the GPUPH residencies of one interval. `states` are (name, residency) with names "OFF", "P1" ... "P15" (any unit);
    /// `table[k - 1]` is the clock of Pk. Returns the weighted average clock while the GPU was on, and the share of the interval it was on.
    /// A state beyond the table that was actually used makes the average nil (never guessed); an interval with no residency gives nil.
    public static func clock(states: [(name: String, residency: Int64)], table: [Double]) -> (avgMHz: Double?, onFraction: Double?) {
        var total = 0.0, on = 0.0, weighted = 0.0, unknown = 0.0
        for s in states {
            let r = Double(max(0, s.residency))
            total += r
            guard s.name.hasPrefix("P"), let k = Int(s.name.dropFirst()) else { continue }
            on += r
            if k >= 1, k <= table.count { weighted += r * table[k - 1] } else { unknown += r }
        }
        guard total > 0 else { return (nil, nil) }
        let frac = on / total
        guard on > 0, unknown == 0 else { return (nil, frac) }
        return (weighted / on, frac)
    }
}

/// Reads the GPU clock from IOReport (one channel, no root). Cost per read: see docs/GPU.md.
// Mutable state: used only from the Sampler's serial executor (one caller), so no lock.
final class GPUClockReader: @unchecked Sendable {
    private typealias CopyInGroup = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFMutableDictionary>?
    private typealias CreateSub = @convention(c) (UnsafeRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, UnsafeRawPointer?) -> UnsafeMutableRawPointer?
    private typealias CreateSamples = @convention(c) (UnsafeMutableRawPointer?, CFMutableDictionary?, UnsafeRawPointer?) -> Unmanaged<CFDictionary>?
    private typealias Delta = @convention(c) (CFDictionary, CFDictionary, UnsafeRawPointer?) -> Unmanaged<CFDictionary>?
    private typealias Iter = @convention(c) (CFDictionary, @convention(block) (CFDictionary) -> Int32) -> Void
    private typealias GetStr = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias StCount = @convention(c) (CFDictionary) -> Int32
    private typealias StName = @convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?
    private typealias StRes = @convention(c) (CFDictionary, Int32) -> Int64

    private let createSamples: CreateSamples, delta: Delta, iterate: Iter, chName: GetStr, count: StCount, name: StName, residency: StRes
    private let sub: UnsafeMutableRawPointer
    private let subbed: Unmanaged<CFMutableDictionary>
    private var prev: CFDictionary?
    let table: [Double]

    init?(profile: MachineProfile? = MachineProfile.active) {
        if let p = profile, !p.hasEnergyModel { return nil }   // LUCID_MACHINE
        guard let table = Self.readTable() else { return nil }
        self.table = table
        guard let h = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW),
              let a = dlsym(h, "IOReportCopyChannelsInGroup"), let b = dlsym(h, "IOReportCreateSubscription"),
              let c = dlsym(h, "IOReportCreateSamples"), let d = dlsym(h, "IOReportCreateSamplesDelta"),
              let e = dlsym(h, "IOReportIterate"), let f = dlsym(h, "IOReportChannelGetChannelName"),
              let g = dlsym(h, "IOReportStateGetCount"), let i = dlsym(h, "IOReportStateGetNameForIndex"), let j = dlsym(h, "IOReportStateGetResidency")
        else { return nil }
        createSamples = unsafeBitCast(c, to: CreateSamples.self)
        delta = unsafeBitCast(d, to: Delta.self)
        iterate = unsafeBitCast(e, to: Iter.self)
        chName = unsafeBitCast(f, to: GetStr.self)
        count = unsafeBitCast(g, to: StCount.self)
        name = unsafeBitCast(i, to: StName.self)
        residency = unsafeBitCast(j, to: StRes.self)
        guard let chans = unsafeBitCast(a, to: CopyInGroup.self)("GPU Stats" as CFString, "GPU Performance States" as CFString, 0, 0, 0)?.takeRetainedValue() else { return nil }
        var sb: Unmanaged<CFMutableDictionary>?
        guard let s = unsafeBitCast(b, to: CreateSub.self)(nil, chans, &sb, 0, nil), let sb else { return nil }
        sub = s
        subbed = sb
        prev = createSamples(sub, subbed.takeUnretainedValue(), nil)?.takeRetainedValue()
    }

    static func readTable() -> [Double]? {
        let pmgr = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/arm-io/pmgr")
        guard pmgr != 0 else { return nil }
        defer { IOObjectRelease(pmgr) }
        guard let d = IORegistryEntryCreateCFProperty(pmgr, "voltage-states9" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data else { return nil }
        return GPUDecode.dvfsTable([UInt8](d))
    }

    deinit {
        Unmanaged<AnyObject>.fromOpaque(sub).release()
        subbed.release()
    }

    func forget() { prev = nil }

    /// Average clock and on-share since the previous call; nil on the first call (baseline) or when the channel is missing.
    func read() -> (avgMHz: Double?, onFraction: Double?)? {
        guard let cur = createSamples(sub, subbed.takeUnretainedValue(), nil)?.takeRetainedValue() else { return nil }
        defer { prev = cur }
        guard let p = prev, let d = delta(p, cur, nil)?.takeRetainedValue() else { return nil }
        var out: (avgMHz: Double?, onFraction: Double?)?
        iterate(d) { ch in
            guard (self.chName(ch)?.takeUnretainedValue() as String?) == "GPUPH" else { return 0 }
            let n = self.count(ch)
            guard n > 1, n < 64 else { return 0 }
            // The clock table is read from a fixed registry key checked only by its shape. When its row count (OFF + P-states)
            // differs from the number of GPUPH states, it is another chip's table: show no clock rather than a wrong one.
            guard n == self.table.count + 1 else { return 0 }
            var states: [(name: String, residency: Int64)] = []
            for k in 0..<n { states.append(((self.name(ch, k)?.takeUnretainedValue() as String?) ?? "?", self.residency(ch, k))) }
            out = GPUDecode.clock(states: states, table: self.table)
            return 0
        }
        return out
    }
}
