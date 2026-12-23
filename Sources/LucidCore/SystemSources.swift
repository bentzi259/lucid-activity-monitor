import Foundation
import Darwin
import IOKit

// Whole-Mac and per-process sources that need no root. Each reader keeps its own state; the Sampler
// calls them on its own thread at the cadence it chooses (see `SamplerSources`).

// MARK: CPU (host_processor_info)

struct HostCPUReader {
    private var prev: [UInt32] = []
    let total: Int = Int(Libproc.sysctlInt("hw.ncpu") ?? 0)   // LUCID_MACHINE answers here too (Libproc.sysctlInt)

    /// Cores busy over the interval since the previous call (sum over all CPUs of busy / total ticks).
    mutating func read() -> Double? { readAll()?.used }

    /// Same as `read`, plus the busy fraction (0...1) of every logical CPU, in host_processor_info order.
    mutating func readAll() -> (used: Double, loads: [Double])? {
        var ncpu: natural_t = 0
        var info: processor_info_array_t?
        var cnt: mach_msg_type_number_t = 0
        guard host_processor_info(SystemMemoryReader.hostPort, PROCESSOR_CPU_LOAD_INFO, &ncpu, &info, &cnt) == KERN_SUCCESS, let info else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)), vm_size_t(cnt) * vm_size_t(MemoryLayout<integer_t>.size)) }
        var cur = [UInt32](repeating: 0, count: Int(ncpu) * 4)
        for i in 0..<cur.count { cur[i] = UInt32(bitPattern: info[i]) }
        defer { prev = cur }
        guard prev.count == cur.count else { return nil }
        var used = 0.0
        var loads = [Double](repeating: 0, count: Int(ncpu))
        for c in 0..<Int(ncpu) {
            let b = c * 4
            let user = Double(cur[b] &- prev[b]), sys = Double(cur[b + 1] &- prev[b + 1])
            let idle = Double(cur[b + 2] &- prev[b + 2]), nice = Double(cur[b + 3] &- prev[b + 3])
            let all = user + sys + idle + nice
            if all > 0 { let f = (user + sys + nice) / all; used += f; loads[c] = f }
        }
        if let p = MachineProfile.active {   // LUCID_MACHINE: the core count of that Mac
            loads = p.reshape(loads: loads)
            used = loads.reduce(0, +)
        }
        return (used, loads)
    }
}

// MARK: GPU (IOAccelerator children)

/// One registry walk gives the cumulative GPU time per pid and the device utilization.
struct GPUReader {
    struct Reading {
        /// pid -> accumulatedGPUTime summed over its user clients, ns.
        var cumNsByPid: [Int32: UInt64]
        var deviceUtilization: Double?
        /// Memory, resets, renderer / tiler load of the busiest accelerator (see GPUDecode).
        var detail = GPUDetail()
    }

    /// Core count: read once (it never changes while the Mac runs).
    static let coreCount: Int? = cores(profile: MachineProfile.active)

    /// `gpu-core-count`, or the LUCID_MACHINE profile's value.
    static func cores(profile: MachineProfile?) -> Int? {
        if let p = profile { return p.gpuCores }
        return realCoreCount
    }

    private static let realCoreCount: Int? = {
        let acc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
        guard acc != 0 else { return nil }
        defer { IOObjectRelease(acc) }
        return (IORegistryEntryCreateCFProperty(acc, "gpu-core-count" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue
    }()

    static func read() -> Reading? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var byPid: [Int32: UInt64] = [:]
        var util: Double?
        var detail = GPUDetail()
        var any = false
        while case let acc = IOIteratorNext(it), acc != 0 {
            any = true
            defer { IOObjectRelease(acc) }
            if let ps = IORegistryEntryCreateCFProperty(acc, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
               let u = (ps["Device Utilization %"] as? NSNumber)?.doubleValue {
                if u >= (util ?? 0) { detail = GPUDecode.detail(from: ps) }
                util = max(util ?? 0, u)
            }
            var ci: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(acc, kIOServicePlane, &ci) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(ci) }
            while case let c = IOIteratorNext(ci), c != 0 {
                defer { IOObjectRelease(c) }
                guard let cr = IORegistryEntryCreateCFProperty(c, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String,
                      let usage = IORegistryEntryCreateCFProperty(c, "AppUsage" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [[String: Any]]
                else { continue }
                // "pid 406, WindowServer"
                guard cr.hasPrefix("pid "), let pid = Int32(cr.dropFirst(4).prefix { $0.isNumber }) else { continue }
                var t: UInt64 = 0
                for u in usage { t &+= (u["accumulatedGPUTime"] as? NSNumber)?.uint64Value ?? 0 }
                byPid[pid, default: 0] &+= t
            }
        }
        detail.cores = coreCount
        return any ? Reading(cumNsByPid: byPid, deviceUtilization: util, detail: detail) : nil
    }
}

// MARK: SMC (PSTR = system power)

// Mutable state: used only from the Sampler's serial executor (one caller), so no lock.
final class SMCReader: @unchecked Sendable {
    struct KeyData {  // layout from public SMC readers (80 bytes, like SMCKeyData_t; a test pins it)
        var key: UInt32 = 0
        var vers: (UInt8, UInt8, UInt8, UInt8, UInt16) = (0, 0, 0, 0, 0)
        var pLimit: (UInt16, UInt16, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0)
        var keyInfo: (UInt32, UInt32, UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0, 0, 0)
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
    }
    private var conn: io_connect_t = 0
    private var infoCache: [UInt32: (UInt32, UInt32)] = [:]

    init?(profile: MachineProfile? = MachineProfile.active) {
        if let p = profile, !p.hasSMC { return nil }   // LUCID_MACHINE: a Mac (or VM) with no SMC
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard svc != 0 else { return nil }
        defer { IOObjectRelease(svc) }
        guard IOServiceOpen(svc, mach_task_self_, 0, &conn) == KERN_SUCCESS else { return nil }
    }
    deinit { if conn != 0 { IOServiceClose(conn) } }

    private func call(_ i: inout KeyData) -> KeyData? {
        var o = KeyData()
        var sz = MemoryLayout<KeyData>.stride
        let r = IOConnectCallStructMethod(conn, 2, &i, MemoryLayout<KeyData>.stride, &o, &sz)
        return r == KERN_SUCCESS ? o : nil
    }

    private static func fourCC(_ s: String) -> UInt32 { s.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

    /// Any key as raw bytes (SMC order), with its four-character type: nil when the key is missing.
    func readRaw(_ name: String) -> (type: String, bytes: [UInt8])? {
        let key = Self.fourCC(name)
        var size: UInt32, type: UInt32
        if let c = infoCache[key] { (size, type) = c } else {
            var i = KeyData(); i.key = key; i.data8 = 9
            guard let o = call(&i), o.result == 0 else { return nil }
            size = o.keyInfo.0; type = o.keyInfo.1
            infoCache[key] = (size, type)
        }
        guard size > 0, size <= 32 else { return nil }
        var i = KeyData(); i.key = key; i.keyInfo.0 = size; i.data8 = 5
        guard let o = call(&i), o.result == 0 else { return nil }
        let bytes = withUnsafeBytes(of: o.bytes) { Array($0.prefix(Int(size))) }
        let t = String(decoding: (0..<4).map { UInt8(truncatingIfNeeded: type >> UInt32(24 - 8 * $0)) }, as: UTF8.self)
        return (t, bytes)
    }

    /// A float ("flt ") key, nil when missing or another type.
    func readFloat(_ name: String) -> Double? {
        let key = Self.fourCC(name)
        var size: UInt32, type: UInt32
        if let c = infoCache[key] { (size, type) = c } else {
            var i = KeyData(); i.key = key; i.data8 = 9
            guard let o = call(&i), o.result == 0 else { return nil }
            size = o.keyInfo.0; type = o.keyInfo.1
            infoCache[key] = (size, type)
        }
        guard type == Self.fourCC("flt "), size == 4 else { return nil }
        var i = KeyData(); i.key = key; i.keyInfo.0 = size; i.data8 = 5
        guard let o = call(&i), o.result == 0 else { return nil }
        // Little endian: the first four data bytes are the low half of the first word.
        let v = Float(bitPattern: UInt32(truncatingIfNeeded: o.bytes.0))
        return v.isFinite ? Double(v) : nil
    }
}

// MARK: Fans (AppleSMC, read only)

/// Decoding of SMC values and assembling of fans from them, with no IOKit in it (so it can be tested with byte fixtures).
public enum FanDecode {
    /// A number from SMC bytes. "flt " = little-endian Float32 (Apple silicon); "fpe2" = unsigned 14.2 fixed point,
    /// big endian (older Macs); "sp78"-style types are not fans. Unknown types and wrong sizes give nil (never a guess).
    public static func value(type: String, bytes: [UInt8]) -> Double? {
        switch type {
        case "flt ":
            guard bytes.count == 4 else { return nil }
            let v = Float(bitPattern: UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24)
            return v.isFinite ? Double(v) : nil
        case "fpe2":
            guard bytes.count == 2 else { return nil }
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4
        case "ui8 ":
            return bytes.count == 1 ? Double(bytes[0]) : nil
        case "ui16":
            return bytes.count == 2 ? Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) : nil
        default:
            return nil
        }
    }

    /// Fans from a key lookup (`F0Ac` ...). A fan needs actual, minimum and maximum speed (maximum above minimum); its target is optional.
    /// Returns nil when `count` is 0 or no fan could be read.
    public static func fans(count: Int, lookup: (String) -> Double?) -> [Fan]? {
        guard count > 0 else { return nil }
        var out: [Fan] = []
        for n in 0..<min(count, 10) {
            guard let ac = lookup("F\(n)Ac"), let mn = lookup("F\(n)Mn"), let mx = lookup("F\(n)Mx"),
                  ac >= 0, ac < 30_000, mn >= 0, mx > mn, mx < 30_000 else { continue }
            let tg = lookup("F\(n)Tg").flatMap { $0 >= 0 && $0 < 30_000 ? $0 : nil }
            out.append(Fan(index: n, actual: ac, min: mn, max: mx, target: tg))
        }
        return out.isEmpty ? nil : out
    }
}

/// All fans of this Mac in one read (about 0.3 ms per fan). Read only: it never writes a key.
// Mutable state: used only from the Sampler's serial executor (one caller), so no lock.
final class FanReader: @unchecked Sendable {
    private let smc: SMCReader
    let count: Int

    init?(profile: MachineProfile? = MachineProfile.active) {
        guard let s = SMCReader(profile: profile) else { return nil }
        smc = s
        // Number of fans, read once (a type-checked ui8; a Mac without fans has 0 or no such key).
        guard let r = s.readRaw("FNum"), let n = FanDecode.value(type: r.type, bytes: r.bytes), n >= 1, n <= 10 else { return nil }
        // LUCID_MACHINE: that Mac's fan count (never more than the real fans, whose readings are used)
        let c = profile.map { min(Int(n), $0.fanCount) } ?? Int(n)
        guard c >= 1 else { return nil }
        count = c
    }

    func read() -> [Fan]? {
        FanDecode.fans(count: count) { name in
            guard let r = self.smc.readRaw(name) else { return nil }
            return FanDecode.value(type: r.type, bytes: r.bytes)
        }
    }
}

/// Whether this Mac has fans at all (an Air does not): read once, used to hide the Fans menu item and page entry.
public enum FanProbe {
    public static let machineHasFans: Bool = FanReader() != nil
}

// MARK: IOHID temperatures (cached client)

// Mutable state: used only from the Sampler's serial executor (one caller), so no lock.
final class HIDTempReader: @unchecked Sendable {
    private typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias SetMatching = @convention(c) (AnyObject, CFDictionary) -> Void
    private typealias CopyServices = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias CopyProp = @convention(c) (AnyObject, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEvent = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias GetFloat = @convention(c) (AnyObject, Int32) -> Double

    private let client: AnyObject
    private let copyEvent: CopyEvent, getFloat: GetFloat
    /// Services whose product name says "tdie" (SoC die temperature).
    private var dieServices: [AnyObject] = []

    init?(profile: MachineProfile? = MachineProfile.active) {
        if let p = profile, !p.hasDieTemperature { return nil }   // LUCID_MACHINE
        guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let a = dlsym(h, "IOHIDEventSystemClientCreate"), let b = dlsym(h, "IOHIDEventSystemClientSetMatching"),
              let c = dlsym(h, "IOHIDEventSystemClientCopyServices"), let d = dlsym(h, "IOHIDServiceClientCopyProperty"),
              let e = dlsym(h, "IOHIDServiceClientCopyEvent"), let f = dlsym(h, "IOHIDEventGetFloatValue")
        else { return nil }
        guard let cl = unsafeBitCast(a, to: Create.self)(kCFAllocatorDefault)?.takeRetainedValue() else { return nil }
        client = cl
        unsafeBitCast(b, to: SetMatching.self)(cl, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        let copyProp = unsafeBitCast(d, to: CopyProp.self)
        copyEvent = unsafeBitCast(e, to: CopyEvent.self)
        getFloat = unsafeBitCast(f, to: GetFloat.self)
        let services = (unsafeBitCast(c, to: CopyServices.self)(cl)?.takeRetainedValue() as? [AnyObject]) ?? []
        for s in services {
            if let n = copyProp(s, "Product" as CFString)?.takeRetainedValue() as? String, n.contains("tdie") { dieServices.append(s) }
        }
        if dieServices.isEmpty { return nil }
    }

    private let queue = DispatchQueue(label: "io.github.bentzi259.lucid.hid", qos: .utility)
    private let lock = NSLock()
    private var latestValue: Double?
    private var running = false

    /// Reads on a background queue (a read can take tens of ms of wall time); the result shows up in `latest`.
    func poll() {
        lock.lock()
        if running { lock.unlock(); return }
        running = true
        lock.unlock()
        queue.async { [self] in
            let v = hottest()
            lock.lock(); latestValue = v; running = false; lock.unlock()
        }
    }

    var latest: Double? { lock.lock(); defer { lock.unlock() }; return latestValue }

    /// Hottest die sensor in degrees C (values outside 0...150 are bogus and ignored).
    private func hottest() -> Double? {
        var best: Double?
        for s in dieServices {
            guard let e = copyEvent(s, 15, 0, 0)?.takeRetainedValue() else { continue }
            let v = getFloat(e, 15 << 16)
            if v > 0, v < 150 { best = max(best ?? v, v) }
        }
        return best
    }
}

// MARK: IOReport Energy Model (CPU, GPU, ANE watts)

// Mutable state: used only from the Sampler's serial executor (one caller), so no lock.
final class PowerReader: @unchecked Sendable {
    private typealias CopyInGroup = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFMutableDictionary>?
    private typealias CreateSub = @convention(c) (UnsafeRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, UnsafeRawPointer?) -> UnsafeMutableRawPointer?
    private typealias CreateSamples = @convention(c) (UnsafeMutableRawPointer?, CFMutableDictionary?, UnsafeRawPointer?) -> Unmanaged<CFDictionary>?
    private typealias Delta = @convention(c) (CFDictionary, CFDictionary, UnsafeRawPointer?) -> Unmanaged<CFDictionary>?
    private typealias Iter = @convention(c) (CFDictionary, @convention(block) (CFDictionary) -> Int32) -> Void
    private typealias GetStr = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias GetInt = @convention(c) (CFDictionary, UnsafeMutablePointer<Int32>?) -> Int64

    private let createSamples: CreateSamples, delta: Delta, iterate: Iter, chName: GetStr, unitLabel: GetStr, intValue: GetInt
    private let sub: UnsafeMutableRawPointer
    private let subbed: Unmanaged<CFMutableDictionary>
    private var prev: CFDictionary?
    private var prevAt: UInt64 = 0

    struct Watts { var cpu: Double?; var gpu: Double?; var ane: Double? }

    init?(profile: MachineProfile? = MachineProfile.active) {
        if let p = profile, !p.hasEnergyModel { return nil }   // LUCID_MACHINE
        guard let h = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW),
              let a = dlsym(h, "IOReportCopyChannelsInGroup"), let b = dlsym(h, "IOReportCreateSubscription"),
              let c = dlsym(h, "IOReportCreateSamples"), let d = dlsym(h, "IOReportCreateSamplesDelta"),
              let e = dlsym(h, "IOReportIterate"), let f = dlsym(h, "IOReportChannelGetChannelName"),
              let g = dlsym(h, "IOReportChannelGetUnitLabel"), let i = dlsym(h, "IOReportSimpleGetIntegerValue")
        else { return nil }
        createSamples = unsafeBitCast(c, to: CreateSamples.self)
        delta = unsafeBitCast(d, to: Delta.self)
        iterate = unsafeBitCast(e, to: Iter.self)
        chName = unsafeBitCast(f, to: GetStr.self)
        unitLabel = unsafeBitCast(g, to: GetStr.self)
        intValue = unsafeBitCast(i, to: GetInt.self)
        guard let chans = unsafeBitCast(a, to: CopyInGroup.self)("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue() else { return nil }
        var sb: Unmanaged<CFMutableDictionary>?
        guard let s = unsafeBitCast(b, to: CreateSub.self)(nil, chans, &sb, 0, nil), let sb else { return nil }
        sub = s
        subbed = sb
        prev = createSamples(sub, subbed.takeUnretainedValue(), nil)?.takeRetainedValue()
        prevAt = Libproc.nowNs()
    }

    deinit {
        Unmanaged<AnyObject>.fromOpaque(sub).release()
        subbed.release()
    }

    /// Watts since the previous call (nil values when a channel is missing).
    /// Forgets the previous sample, so the next read is a fresh baseline (no average over a long pause).
    func reset() { prev = nil; prevAt = 0 }

    func read() -> Watts? {
        let nowAt = Libproc.nowNs()
        guard let cur = createSamples(sub, subbed.takeUnretainedValue(), nil)?.takeRetainedValue() else { return nil }
        defer { prev = cur; prevAt = nowAt }
        guard let p = prev, nowAt > prevAt, let d = delta(p, cur, nil)?.takeRetainedValue() else { return nil }
        let dt = Double(nowAt - prevAt) / 1e9
        var w = Watts()
        iterate(d) { ch in
            guard let name = self.chName(ch)?.takeUnretainedValue() as String? else { return 0 }
            guard name == "CPU Energy" || name == "GPU Energy" || name == "ANE" else { return 0 }
            let unit = (self.unitLabel(ch)?.takeUnretainedValue() as String?) ?? ""
            let scale: Double
            switch unit {
            case "mJ": scale = 1e-3
            case "uJ": scale = 1e-6
            case "nJ": scale = 1e-9
            default: return 0
            }
            let watts = Double(self.intValue(ch, nil)) * scale / dt
            switch name {
            case "CPU Energy": w.cpu = watts
            case "GPU Energy": w.gpu = watts
            default: w.ane = watts
            }
            return 0
        }
        return w
    }
}
