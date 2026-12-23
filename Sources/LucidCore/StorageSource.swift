import Foundation
import IOKit

// Storage: space, what the volumes hold, disk traffic, SSD wear. Everything here is read-only and needs no root.
// Costs measured on an Apple silicon Mac with an internal NVMe SSD:
//   statfs ~1 us; URLResourceValues for the "important usage" capacity ~12 ms (it computes purgeable space), so the
//   model asks for it at most every 30 s; `diskutil apfs list -plist` ~0.2 s; IOKit disk counters and the NVMe
//   SMART page well under 1 ms.

// MARK: - space of a volume

/// Space of the container that holds the Data volume. APFS volumes share their container's free space, so these
/// numbers are the same for "Macintosh HD" and "Data": count them once.
public struct StorageSpace: Equatable, Sendable {
    public var total: UInt64
    /// Really unallocated (statfs; what `df` calls available).
    public var free: UInt64
    /// Free plus purgeable: what an app that asks for "important" room can get (Finder's "Available").
    public var freeWithPurgeable: UInt64
    public init(total: UInt64, free: UInt64, freeWithPurgeable: UInt64) {
        self.total = total; self.free = free; self.freeWithPurgeable = freeWithPurgeable
    }
    /// Space macOS can give back on its own when something needs room (caches, optimised iCloud files, snapshots).
    public var purgeable: UInt64 { freeWithPurgeable > free ? freeWithPurgeable - free : 0 }
    public var used: UInt64 { total > free ? total - free : 0 }
    public var freeFraction: Double { total > 0 ? Double(free) / Double(total) : 0 }
}

public struct StorageVolumeInfo: Equatable, Sendable, Identifiable {
    public var id: String { path }
    public var name: String
    public var path: String
    public var total: UInt64
    public var free: UInt64
    public var isInternal: Bool
    public var isRemovable: Bool
    public var format: String
    public init(name: String, path: String, total: UInt64, free: UInt64, isInternal: Bool, isRemovable: Bool, format: String) {
        self.name = name; self.path = path; self.total = total; self.free = free
        self.isInternal = isInternal; self.isRemovable = isRemovable; self.format = format
    }
}

public enum StorageReader {
    public static let dataPath = "/System/Volumes/Data"

    /// statfs for total and free, plus the 12 ms "important usage" value for purgeable. Nil if the volume cannot be read.
    public static func space(path: String = dataPath, includePurgeable: Bool = true) -> StorageSpace? {
        var s = statfs()
        guard statfs(path, &s) == 0, s.f_blocks > 0 else { return nil }
        let bs = UInt64(s.f_bsize)
        let total = UInt64(s.f_blocks) * bs, free = UInt64(s.f_bavail) * bs
        var important = free
        if includePurgeable,
           let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let i = v.volumeAvailableCapacityForImportantUsage, i > 0 {
            important = max(free, UInt64(i))
        }
        return StorageSpace(total: total, free: free, freeWithPurgeable: important)
    }

    /// The BSD device the Data volume is mounted from ("disk3s5"), to find its APFS container.
    public static func dataDevice(path: String = dataPath) -> String? {
        var s = statfs()
        guard statfs(path, &s) == 0 else { return nil }
        let from = withUnsafePointer(to: &s.f_mntfromname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return from.hasPrefix("/dev/") ? String(from.dropFirst(5)) : nil
    }

    /// Mounted volumes other than the startup volume (external drives, disk images, network shares that are local).
    public static func otherVolumes() -> [StorageVolumeInfo] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeIsInternalKey,
                                      .volumeIsRemovableKey, .volumeLocalizedFormatDescriptionKey, .volumeIsLocalKey]
        guard let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) else { return [] }
        var out: [StorageVolumeInfo] = []
        for u in urls where u.path != "/" {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.volumeIsLocal == true,
                  let total = v.volumeTotalCapacity, total > 0 else { continue }
            out.append(StorageVolumeInfo(name: v.volumeName ?? u.lastPathComponent, path: u.path, total: UInt64(total),
                                         free: UInt64(max(0, v.volumeAvailableCapacity ?? 0)), isInternal: v.volumeIsInternal ?? false,
                                         isRemovable: v.volumeIsRemovable ?? false, format: v.volumeLocalizedFormatDescription ?? ""))
        }
        return out
    }
}

// MARK: - APFS container layout

/// What the APFS container holds, from `diskutil apfs list -plist`: each volume's own consumption.
public struct APFSLayout: Equatable, Sendable {
    public struct Volume: Equatable, Sendable {
        public var name: String
        public var roles: [String]
        public var inUse: UInt64
        public init(name: String, roles: [String], inUse: UInt64) { self.name = name; self.roles = roles; self.inUse = inUse }
    }
    public var container: String
    public var capacity: UInt64
    public var free: UInt64
    public var volumes: [Volume]
    public init(container: String, capacity: UInt64, free: UInt64, volumes: [Volume]) {
        self.container = container; self.capacity = capacity; self.free = free; self.volumes = volumes
    }

    public var dataInUse: UInt64 { volumes.filter { $0.roles.contains("Data") }.reduce(0) { $0 + $1.inUse } }
    /// Swap files and the hibernation image live on the VM volume.
    public var vmInUse: UInt64 { volumes.filter { $0.roles.contains("VM") }.reduce(0) { $0 + $1.inUse } }
    /// System, Preboot, Recovery, Update and the other small volumes macOS keeps.
    public var systemInUse: UInt64 { volumes.filter { !$0.roles.contains("Data") && !$0.roles.contains("VM") }.reduce(0) { $0 + $1.inUse } }
    public var inUse: UInt64 { volumes.reduce(0) { $0 + $1.inUse } }

    /// The container that holds the Data volume (`dataDevice` = "disk3s5"; without it the first container that has a Data volume).
    public static func parse(plist: Data, dataDevice: String? = nil) -> APFSLayout? {
        guard let root = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
              let containers = root["Containers"] as? [[String: Any]] else { return nil }
        func num(_ v: Any?) -> UInt64 { (v as? NSNumber)?.uint64Value ?? 0 }
        var firstWithData: APFSLayout?
        for c in containers {
            let vols = (c["Volumes"] as? [[String: Any]] ?? []).map {
                Volume(name: $0["Name"] as? String ?? "", roles: $0["Roles"] as? [String] ?? [], inUse: num($0["CapacityInUse"]))
            }
            guard vols.contains(where: { $0.roles.contains("Data") }) else { continue }
            let layout = APFSLayout(container: c["ContainerReference"] as? String ?? "", capacity: num(c["CapacityCeiling"]),
                                    free: num(c["CapacityFree"]), volumes: vols)
            let ids = (c["Volumes"] as? [[String: Any]] ?? []).compactMap { $0["DeviceIdentifier"] as? String }
            if let d = dataDevice, ids.contains(d) { return layout }
            if firstWithData == nil { firstWithData = layout }
        }
        return dataDevice == nil ? firstWithData : nil
    }

    public static func read(dataDevice: String?) -> APFSLayout? {
        guard let r = ProcessRun.run("/usr/sbin/diskutil", ["apfs", "list", "-plist"], timeout: 10), !r.timedOut else { return nil }
        return parse(plist: Data(r.out.utf8), dataDevice: dataDevice) ?? parse(plist: Data(r.out.utf8))
    }
}

// MARK: - local snapshots

public struct LocalSnapshots: Equatable, Sendable {
    public var timeMachine = 0
    public var system = 0
    public var other = 0
    public init(timeMachine: Int = 0, system: Int = 0, other: Int = 0) { self.timeMachine = timeMachine; self.system = system; self.other = other }
    public var total: Int { timeMachine + system + other }

    /// `tmutil listlocalsnapshots /`: one name per line after a header. Names only; their sizes need root.
    public static func parse(_ text: String) -> LocalSnapshots {
        var r = LocalSnapshots()
        for line in text.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("com.apple.TimeMachine.") { r.timeMachine += 1 }
            else if t.hasPrefix("com.apple.os.update-") { r.system += 1 }
            else if t.hasPrefix("com.apple.") || t.hasPrefix("com.") { r.other += 1 }
        }
        return r
    }

    public static func read() -> LocalSnapshots? {
        guard let r = ProcessRun.run("/usr/bin/tmutil", ["listlocalsnapshots", "/"], timeout: 10), !r.timedOut else { return nil }
        return parse(r.out)
    }
}

// MARK: - disk traffic (whole disk)

public struct DiskIOCounters: Equatable, Sendable {
    public var read: UInt64
    public var written: UInt64
    /// Driver "Total Time (Read/Write)" in ns (summed over every command, so overlapping commands count each), and "Operations (Read/Write)".
    public var readNs: UInt64, writeNs: UInt64, readOps: UInt64, writeOps: UInt64
    public init(read: UInt64, written: UInt64, readNs: UInt64 = 0, writeNs: UInt64 = 0, readOps: UInt64 = 0, writeOps: UInt64 = 0) {
        self.read = read; self.written = written; self.readNs = readNs; self.writeNs = writeNs; self.readOps = readOps; self.writeOps = writeOps
    }
}

/// How busy the SSD was between two readings: share of the interval it spent working on commands (0...100, capped), and the average time per command.
/// On the Apple SSD driver the "Latency Time" keys stay 0 (not used); "Total Time" and "Operations" move with load.
public struct DiskBusy: Equatable, Sendable {
    public var percent: Double
    public var latencyMs: Double?
    public init(percent: Double, latencyMs: Double?) { self.percent = percent; self.latencyMs = latencyMs }
    /// "calm" under 40 %, "busy" to 80 %, "saturated" above.
    public var word: String { Self.word(percent) }
    public static func word(_ p: Double) -> String { p < 40 ? "calm" : (p <= 80 ? "busy" : "saturated") }
    /// The pressure colour: green when calm, amber when busy, red when saturated (short blends at 40 % and 80 %). RGB 0...1.
    public static func rgb(_ p: Double) -> (r: Double, g: Double, b: Double) {
        let g = (0.27, 0.88, 0.63), a = (1.0, 0.72, 0.25), r = (1.0, 0.36, 0.32)
        func mix(_ x: (Double, Double, Double), _ y: (Double, Double, Double), _ t: Double) -> (r: Double, g: Double, b: Double) { (x.0 + (y.0 - x.0) * t, x.1 + (y.1 - x.1) * t, x.2 + (y.2 - x.2) * t) }
        if p < 35 { return mix(g, g, 0) }
        if p < 45 { return mix(g, a, (p - 35) / 10) }
        if p < 75 { return mix(a, a, 0) }
        if p < 85 { return mix(a, r, (p - 75) / 10) }
        return mix(r, r, 0)
    }
    /// "calm 3% \u{00B7} 0.4 ms" for one line of text.
    public var text: String { "\(word) \(Int(percent.rounded()))%" + (latencyMs.map { " \u{00B7} " + String(format: $0 < 10 ? "%.1f ms" : "%.0f ms", $0) } ?? "") }
    /// nil when a counter went back or no time passed. Command time adds up across overlapping commands, so the sum is capped at 100 %.
    public static func between(_ a: DiskIOCounters, _ b: DiskIOCounters, seconds: Double) -> DiskBusy? {
        guard seconds > 0, b.readNs >= a.readNs, b.writeNs >= a.writeNs, b.readOps >= a.readOps, b.writeOps >= a.writeOps else { return nil }
        let ns = Double((b.readNs - a.readNs) &+ (b.writeNs - a.writeNs)), ops = Double((b.readOps - a.readOps) &+ (b.writeOps - a.writeOps))
        return DiskBusy(percent: min(100, max(0, ns / (seconds * 1e9) * 100)), latencyMs: ops >= 1 ? ns / ops / 1e6 : nil)
    }
}

/// Bytes the internal SSD has read and written since boot (IOBlockStorageDriver "Statistics"). Counts every
/// process and the system itself, so it is larger than the sum of the per-process numbers.
public enum DiskIOReader {
    public static func read() -> DiskIOCounters? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var r: UInt64 = 0, w: UInt64 = 0, rn: UInt64 = 0, wn: UInt64 = 0, ro: UInt64 = 0, wo: UInt64 = 0, found = false
        while case let svc = IOIteratorNext(it), svc != 0 {
            defer { IOObjectRelease(svc) }
            guard isInternal(svc),
                  let stats = IORegistryEntryCreateCFProperty(svc, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any]
            else { continue }
            r &+= (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            w &+= (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
            rn &+= (stats["Total Time (Read)"] as? NSNumber)?.uint64Value ?? 0
            wn &+= (stats["Total Time (Write)"] as? NSNumber)?.uint64Value ?? 0
            ro &+= (stats["Operations (Read)"] as? NSNumber)?.uint64Value ?? 0
            wo &+= (stats["Operations (Write)"] as? NSNumber)?.uint64Value ?? 0
            found = true
        }
        return found ? DiskIOCounters(read: r, written: w, readNs: rn, writeNs: wn, readOps: ro, writeOps: wo) : nil
    }

    /// The driver's parent block device says where the disk sits ("Internal" for the built-in SSD; disk images and USB drives differ).
    static func isInternal(_ driver: io_registry_entry_t) -> Bool {
        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(driver, kIOServicePlane, &parent) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(parent) }
        guard let p = IORegistryEntryCreateCFProperty(parent, "Protocol Characteristics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any]
        else { return false }
        return (p["Physical Interconnect Location"] as? String) == "Internal"
    }

    /// Bytes per second between two readings `seconds` apart; nil if a counter went back (a reboot) or no time passed.
    public static func rates(from a: DiskIOCounters, to b: DiskIOCounters, seconds: Double) -> (read: Double, write: Double)? {
        guard seconds > 0, b.read >= a.read, b.written >= a.written else { return nil }
        return (Double(b.read - a.read) / seconds, Double(b.written - a.written) / seconds)
    }
}

// MARK: - SSD wear (NVMe SMART)

/// The NVMe SMART log of the internal SSD, read through Apple's NVMeSMARTLib plug-in (no root; the same page smartctl reads).
/// Field offsets are the NVMe spec's SMART / Health log. Checked on an Apple SSD: "data units written" moved by exactly the
/// size of a 2 GB test file (1 unit = 512,000 bytes).
public struct SSDHealth: Equatable, Sendable {
    public var model: String
    public var criticalWarning: UInt8
    public var percentUsed: Int
    public var availableSpare: Int
    public var spareThreshold: Int
    public var temperatureC: Int
    public var bytesWritten: UInt64
    public var bytesRead: UInt64
    public var powerOnHours: UInt64
    public var unsafeShutdowns: UInt64
    public var mediaErrors: UInt64

    /// Decodes the 512-byte NVMe SMART log.
    public static func parse(log b: [UInt8], model: String) -> SSDHealth? {
        guard b.count >= 176 else { return nil }
        func le(_ at: Int, _ n: Int = 8) -> UInt64 { var v: UInt64 = 0; for i in 0..<n { v |= UInt64(b[at + i]) << (8 * UInt64(i)) }; return v }
        let kelvin = Int(le(1, 2))
        return SSDHealth(model: model, criticalWarning: b[0], percentUsed: Int(b[5]), availableSpare: Int(b[3]), spareThreshold: Int(b[4]),
                         temperatureC: kelvin > 0 ? kelvin - 273 : 0, bytesWritten: le(48) &* 512_000, bytesRead: le(32) &* 512_000,
                         powerOnHours: le(128), unsafeShutdowns: le(144), mediaErrors: le(160))
    }
}

public enum SSDHealthReader {
    /// Nil on a Mac whose SSD has no SMART plug-in (or when the call fails): the page then says so instead of guessing.
    public static func read() -> SSDHealth? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOEmbeddedNVMeBlockDevice"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        let svc = IOIteratorNext(it)
        guard svc != 0 else { return nil }
        defer { IOObjectRelease(svc) }
        var model = "Internal SSD"
        if let d = IORegistryEntryCreateCFProperty(svc, "Device Characteristics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
           let n = d["Product Name"] as? String { model = n }

        var plug: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        let type = CFUUIDGetConstantUUIDWithBytes(nil, 0xAA, 0x0F, 0xA6, 0xF9, 0xC2, 0xD6, 0x45, 0x7F, 0xB1, 0x0B, 0x59, 0xA1, 0x32, 0x53, 0x29, 0x2F)
        guard IOCreatePlugInInterfaceForService(svc, type, CFUUIDGetConstantUUIDWithBytes(nil, 0xC2, 0x44, 0xE8, 0x58, 0x10, 0x9C, 0x11, 0xD4, 0x91, 0xD4, 0x00, 0x50, 0xE4, 0xC6, 0x42, 0x6F), &plug, &score) == KERN_SUCCESS, let plug, let pi = plug.pointee else { return nil }
        defer { _ = IODestroyPlugInInterface(plug) }

        let iid = CFUUIDGetConstantUUIDWithBytes(nil, 0xCC, 0xD1, 0xDB, 0x19, 0xFD, 0x9A, 0x4D, 0xAF, 0xBF, 0x95, 0x12, 0x45, 0x4B, 0x23, 0x0A, 0xB6)
        var iface: UnsafeMutableRawPointer?
        let hr = pi.pointee.QueryInterface(plug, CFUUIDGetUUIDBytes(iid), &iface)
        guard hr == 0, let iface else { return nil }
        // The interface is a C struct of function pointers: IUNKNOWN_C_GUTS (4 pointers), version and revision (2 x UInt16, padded to 8),
        // then SMARTReadData(self, buffer) at byte offset 40 (layout used by smartmontools' os_darwin).
        let table = iface.load(as: UnsafeRawPointer.self)
        typealias ReadFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Int32
        defer { typealias Rel = @convention(c) (UnsafeMutableRawPointer) -> UInt32; _ = unsafeBitCast(table.load(fromByteOffset: 24, as: UnsafeRawPointer.self), to: Rel.self)(iface) }
        let readFn = unsafeBitCast(table.load(fromByteOffset: 40, as: UnsafeRawPointer.self), to: ReadFn.self)
        var buf = [UInt8](repeating: 0, count: 512)
        let rc = buf.withUnsafeMutableBytes { readFn(iface, $0.baseAddress!) }
        guard rc == 0 else { return nil }
        return SSDHealth.parse(log: buf, model: model)
    }
}

// MARK: - folder sizes on demand

/// A well-known folder worth measuring. Only sizes are read, never names inside.
public struct FolderTarget: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var path: String
    public init(id: String, title: String, path: String) { self.id = id; self.title = title; self.path = path }
}

public enum FolderMeasure: Equatable, Sendable {
    /// Disk space used (allocated blocks, so a sparse file counts what it really holds). `partial`: macOS refused some sub-folders.
    case size(UInt64, partial: Bool)
    /// macOS refuses the folder itself (needs Full Disk Access).
    case denied
    case missing
    case timedOut
}

public enum StorageCatalog {
    /// Known big places, in the order they are measured (cheap ones first). Paths that do not exist are skipped by the measurer.
    public static func targets(home: String = NSHomeDirectory()) -> [FolderTarget] {
        let h = home
        return [
            FolderTarget(id: "docker", title: "Docker's VM disk", path: h + "/Library/Containers/com.docker.docker/Data/vms"),
            FolderTarget(id: "trash", title: "Trash", path: h + "/.Trash"),
            FolderTarget(id: "downloads", title: "Downloads", path: h + "/Downloads"),
            FolderTarget(id: "derived", title: "Xcode build files (DerivedData)", path: h + "/Library/Developer/Xcode/DerivedData"),
            FolderTarget(id: "simulators", title: "Xcode simulators", path: h + "/Library/Developer/CoreSimulator"),
            FolderTarget(id: "archives", title: "Xcode archives", path: h + "/Library/Developer/Xcode/Archives"),
            FolderTarget(id: "devicesupport", title: "Xcode device support", path: h + "/Library/Developer/Xcode/iOS DeviceSupport"),
            FolderTarget(id: "iosbackups", title: "iPhone and iPad backups", path: h + "/Library/Application Support/MobileSync/Backup"),
            FolderTarget(id: "caches", title: "App caches", path: h + "/Library/Caches"),
            FolderTarget(id: "npm", title: "npm cache", path: h + "/.npm"),
            FolderTarget(id: "mail", title: "Mail", path: h + "/Library/Mail"),
            FolderTarget(id: "apps", title: "Applications", path: "/Applications"),
        ]
    }
}

public enum FolderMeasurer {
    /// `du -skx` output: "<KiB>\t<path>" on stdout, one complaint per refused folder on stderr.
    public static func parse(stdout: String, stderr: String, path: String) -> FolderMeasure {
        let refused = stderr.contains("Operation not permitted") || stderr.contains("Permission denied")
        let first = stdout.split(separator: "\n").last.flatMap { $0.split(separator: "\t").first }.flatMap { UInt64($0.trimmingCharacters(in: .whitespaces)) }
        if stderr.contains("No such file") && first == nil { return .missing }
        if let kib = first, kib > 0 || !refused { return .size(kib * 1024, partial: refused) }
        return refused ? .denied : .missing
    }

    /// Runs `du` at background priority; gives up after `timeout` seconds.
    public static func measure(_ t: FolderTarget, timeout: TimeInterval) -> FolderMeasure {
        guard FileManager.default.fileExists(atPath: t.path) || t.id == "trash" || t.id == "mail" else { return .missing }
        guard let r = ProcessRun.run("/usr/bin/du", ["-skx", t.path], timeout: timeout, background: true) else { return .missing }
        if r.timedOut { return .timedOut }
        return parse(stdout: r.out, stderr: r.err, path: t.path)
    }
}

// MARK: - process helper

public enum ProcessRun {
    public struct Result: Sendable { public var out: String; public var err: String; public var timedOut: Bool; public var status: Int32 = 0 }

    private final class Buffer: @unchecked Sendable {
        private let lock = NSLock(); private var data = Data()
        func append(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
        var string: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
    }

    /// Runs a tool and collects both streams (read as they arrive, so a chatty stderr cannot block it). Kills it after `timeout`.
    public static func run(_ path: String, _ args: [String], timeout: TimeInterval, background: Bool = false) -> Result? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        if background { p.qualityOfService = .background }
        let o = Pipe(), e = Pipe()
        p.standardOutput = o; p.standardError = e
        p.standardInput = FileHandle.nullDevice
        let ob = Buffer(), eb = Buffer()
        o.fileHandleForReading.readabilityHandler = { ob.append($0.availableData) }
        e.fileHandleForReading.readabilityHandler = { eb.append($0.availableData) }
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch { return nil }
        // Our copies of the write ends must be closed, or reading to the end never sees EOF.
        try? o.fileHandleForWriting.close(); try? e.fileHandleForWriting.close()
        var timedOut = false
        if done.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            p.terminate()
            _ = done.wait(timeout: .now() + 2)
        }
        o.fileHandleForReading.readabilityHandler = nil; e.fileHandleForReading.readabilityHandler = nil
        if let d = try? o.fileHandleForReading.readToEnd() { ob.append(d) }
        if let d = try? e.fileHandleForReading.readToEnd() { eb.append(d) }
        return Result(out: ob.string, err: eb.string, timedOut: timedOut, status: timedOut ? -1 : p.terminationStatus)
    }
}
