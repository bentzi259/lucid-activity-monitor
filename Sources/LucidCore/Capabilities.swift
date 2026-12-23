import Foundation
import Darwin
import IOKit

/// sysctl as text, with the LUCID_MACHINE profile answering the keys it owns. Numbers come back as decimal text, strings as text.
public enum MachineInfo {
    /// Keys known to hold text. `asText` overrides the guess for any other key (a string key not listed here would
    /// otherwise be decoded as a little-endian number).
    static let textKeys: Set<String> = ["hw.model", "hw.machine", "hw.targettype", "kern.osversion", "kern.osrelease", "kern.ostype",
                                         "kern.version", "kern.hostname", "kern.bootargs"]
    public static func sysctl(_ name: String, profile: MachineProfile? = MachineProfile.active, asText: Bool? = nil) -> String? {
        if let p = profile, p.owns(name) { return p.sysctl(name) }
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        if asText ?? (name.hasSuffix("brand_string") || name.hasSuffix(".name") || textKeys.contains(name)) { return String(decoding: buf.prefix(while: { $0 != 0 }), as: UTF8.self) }
        var v: UInt64 = 0
        for (i, b) in buf.prefix(8).enumerated() { v |= UInt64(b) << (8 * UInt64(i)) }
        return String(v)
    }
}

/// What this Mac offers the app, as plain data (`--dump-capabilities` prints it as JSON). Read only: no SMC key is ever written.
/// Every field goes through the same sources the app uses, so a LUCID_MACHINE profile shows up here exactly as the app sees it.
public struct Capabilities: Codable, Equatable, Sendable {
    public var profile: String?
    public var modelIdentifier: String?
    public var chip: String?
    public var macOS: String
    public var logicalCPUs: Int
    public var perfLevels: [MachineProfile.Level]
    public var gpuCores: Int?
    public var batteryPresent: Bool
    /// SMC `FNum` (0 when there is no SMC, no such key or no fan).
    public var fanCount: Int
    public var smcAvailable: Bool
    /// Channel names of IOReport group "Energy Model" (empty when the group is missing).
    public var ioReportEnergyChannels: [String]
    /// Which of the channels the app reads are present.
    public var powerChannelsUsed: [String]
    /// Product names of the IOHID temperature services (usage page 0xff00, usage 5).
    public var hidTemperatureSensors: [String]
    /// The ones the app reads (names containing "tdie").
    public var dieTemperatureSensors: [String]

    /// Pages the app would hide on this Mac (what the sidebar does at run time: Battery without a battery, Fans without fans).
    public var hiddenPages: [String] {
        var h: [String] = []
        if !batteryPresent { h.append("battery") }
        if fanCount < 1 { h.append("fans") }
        return h
    }

    public static let appReadsChannels = ["CPU Energy", "GPU Energy", "ANE"]

    public static func current(profile: MachineProfile? = MachineProfile.active) -> Capabilities {
        func levels() -> [MachineProfile.Level] {
            let n = MachineInfo.sysctl("hw.nperflevels", profile: profile).flatMap { Int($0) } ?? 0
            return (0..<max(0, min(n, 4))).compactMap { i in
                guard let c = MachineInfo.sysctl("hw.perflevel\(i).physicalcpu", profile: profile).flatMap({ Int($0) }), c > 0 else { return nil }
                return MachineProfile.Level(name: MachineInfo.sysctl("hw.perflevel\(i).name", profile: profile) ?? "Level \(i)", cores: c,
                                            cpusPerL2: MachineInfo.sysctl("hw.perflevel\(i).cpusperl2", profile: profile).flatMap { Int($0) } ?? c,
                                            l2Bytes: MachineInfo.sysctl("hw.perflevel\(i).l2cachesize", profile: profile).flatMap { Int($0) } ?? 0)
            }
        }
        let channels = profile.map { $0.hasEnergyModel } ?? true ? PowerReader.channelNames() : []
        let hid = profile.map { $0.hasDieTemperature } ?? true ? HIDTempReader.sensorNames() : []
        let ver = ProcessInfo.processInfo.operatingSystemVersion
        return Capabilities(
            profile: profile?.name,
            modelIdentifier: MachineInfo.sysctl("hw.model", profile: profile),
            chip: MachineInfo.sysctl("machdep.cpu.brand_string", profile: profile),
            macOS: "\(ver.majorVersion).\(ver.minorVersion).\(ver.patchVersion)",
            logicalCPUs: MachineInfo.sysctl("hw.logicalcpu", profile: profile).flatMap { Int($0) } ?? ProcessInfo.processInfo.processorCount,
            perfLevels: levels(),
            gpuCores: GPUReader.cores(profile: profile),
            batteryPresent: BatterySource(profile: profile) != nil,
            fanCount: FanReader(profile: profile)?.count ?? 0,
            smcAvailable: SMCReader(profile: profile) != nil,
            ioReportEnergyChannels: channels,
            powerChannelsUsed: appReadsChannels.filter(channels.contains),
            hidTemperatureSensors: hid,
            dieTemperatureSensors: hid.filter { $0.contains("tdie") })
    }

    public func json() -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(decoding: (try? e.encode(self)) ?? Data("{}".utf8), as: UTF8.self)
    }
}

extension HIDTempReader {
    /// Product names of every IOHID temperature service (read only, no event read).
    static func sensorNames() -> [String] {
        typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
        typealias SetMatching = @convention(c) (AnyObject, CFDictionary) -> Void
        typealias CopyServices = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
        typealias CopyProp = @convention(c) (AnyObject, CFString) -> Unmanaged<CFTypeRef>?
        guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let a = dlsym(h, "IOHIDEventSystemClientCreate"), let b = dlsym(h, "IOHIDEventSystemClientSetMatching"),
              let c = dlsym(h, "IOHIDEventSystemClientCopyServices"), let d = dlsym(h, "IOHIDServiceClientCopyProperty"),
              let cl = unsafeBitCast(a, to: Create.self)(kCFAllocatorDefault)?.takeRetainedValue() else { return [] }
        unsafeBitCast(b, to: SetMatching.self)(cl, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        let services = (unsafeBitCast(c, to: CopyServices.self)(cl)?.takeRetainedValue() as? [AnyObject]) ?? []
        let prop = unsafeBitCast(d, to: CopyProp.self)
        return Array(Set(services.compactMap { prop($0, "Product" as CFString)?.takeRetainedValue() as? String })).sorted()   // several services share a name
    }
}

extension PowerReader {
    /// Channel names of IOReport group "Energy Model" (the channel list of the group, no sampling).
    static func channelNames() -> [String] {
        typealias CopyInGroup = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFMutableDictionary>?
        typealias Iter = @convention(c) (CFDictionary, @convention(block) (CFDictionary) -> Int32) -> Void
        typealias GetStr = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
        guard let h = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW),
              let a = dlsym(h, "IOReportCopyChannelsInGroup"), let e = dlsym(h, "IOReportIterate"), let f = dlsym(h, "IOReportChannelGetChannelName"),
              let chans = unsafeBitCast(a, to: CopyInGroup.self)("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue() else { return [] }
        let iterate = unsafeBitCast(e, to: Iter.self), chName = unsafeBitCast(f, to: GetStr.self)
        var names: [String] = []
        iterate(chans) { ch in
            if let n = chName(ch)?.takeUnretainedValue() as String? { names.append(n) }
            return 0
        }
        return Array(Set(names)).sorted()
    }
}
