import Foundation
import LucidCore

// The words and the arithmetic of the Storage page and card. No UI, no I/O: everything here is a pure function of
// numbers that StorageSource read, so it is tested without a disk.

/// Sizes the way Finder and System Settings print them: powers of 1000 ("1.50 TB", "412 GB"). Memory and process
/// rates elsewhere in the app use powers of 1024, like Activity Monitor; disk space does not.
public enum StorageText {
    public static func size(_ b: UInt64) -> String {
        let d = Double(b)
        if d >= 1e12 { return String(format: "%.2f TB", d / 1e12) }
        if d >= 1e11 { return String(format: "%.0f GB", d / 1e9) }
        if d >= 1e9 { return String(format: "%.1f GB", d / 1e9) }
        if d >= 1e6 { return String(format: "%.0f MB", d / 1e6) }
        if d >= 1e3 { return String(format: "%.0f KB", d / 1e3) }
        return "\(b) B"
    }

    /// The big number of the page and card: "1.50 TB" or "412 GB" (the unit is shown apart).
    public static func bigNumber(_ b: UInt64) -> (value: String, unit: String) {
        let s = size(b)
        let parts = s.split(separator: " ")
        return parts.count == 2 ? (String(parts[0]), String(parts[1])) : (s, "")
    }

    /// Sidebar value: "1.50 TB" (no "free": the row is narrow and never truncates).
    public static func sidebar(_ s: StorageSpace?) -> String { s.map { size($0.free) } ?? "\u{2014}" }

    public static func ago(_ seconds: TimeInterval) -> String {
        if seconds < 90 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        return "\(Int(seconds / 3600)) h ago"
    }

    /// "macOS can free about 51.5 GB on its own."
    public static func purgeableLine(_ s: StorageSpace) -> String? {
        guard s.purgeable >= 500_000_000 else { return nil }
        return "macOS can free about \(size(s.purgeable)) on its own if it needs room"
    }

    public static let purgeableExplained = "Purgeable space is data macOS may delete by itself when something needs room: caches, files that also live in iCloud, and old local snapshots. It counts as used here, but Finder and System Settings count it as available, so they show a larger free number."

    /// "Local snapshots: 3 for macOS updates, 1 Time Machine".
    public static func snapshots(_ s: LocalSnapshots) -> String {
        var parts: [String] = []
        if s.system > 0 { parts.append("\(s.system) for macOS updates") }
        if s.timeMachine > 0 { parts.append("\(s.timeMachine) Time Machine") }
        if s.other > 0 { parts.append("\(s.other) other") }
        return "Local snapshots: " + parts.joined(separator: ", ")
    }

    /// "SSD health" lines. Wear is the controller's own "percentage used" of the rated life.
    public static func wear(_ h: SSDHealth) -> String {
        h.percentUsed == 0 ? "0% of its rated life used" : "\(h.percentUsed)% of its rated life used"
    }
}


/// What the three Overview pictures show of the disk: free / total and the whole-disk read and write rate. The same numbers as the
/// Overview Storage card. Pure: the pictures take this through their input structs.
public struct StoragePicture: Equatable, Sendable {
    public var total: UInt64, free: UInt64
    /// Bytes per second; nil = not read.
    public var read: Double?, write: Double?
    /// How busy the SSD is, 0...100 (nil = not read), and the average time per command in ms (nil = no commands in the interval).
    public var busy: Double? = nil, latencyMs: Double? = nil
    /// The categories of the volume (the Storage page's bar), for pictures that draw the disk as sectors; empty = not measured yet.
    public var segments: [StorageSegment] = []
    public init(total: UInt64, free: UInt64, read: Double? = nil, write: Double? = nil, segments: [StorageSegment] = [], busy: Double? = nil, latencyMs: Double? = nil) { self.total = total; self.free = free; self.read = read; self.write = write; self.segments = segments; self.busy = busy; self.latencyMs = latencyMs }
    /// nil when the volume size is not known.
    public init?(space: StorageSpace?, read: Double?, write: Double?, segments: [StorageSegment] = [], busy: Double? = nil, latencyMs: Double? = nil) {
        guard let s = space, s.total > 0 else { return nil }
        self.init(total: s.total, free: s.free, read: read, write: write, segments: segments, busy: busy, latencyMs: latencyMs)
    }
    /// Share of the volume in use, 0...1 (purgeable space counts as used, like the Storage page's big number).
    public var usedFraction: Double { total > 0 ? min(1, max(0, 1 - Double(min(free, total)) / Double(total))) : 0 }
    public var usedPercent: Int { Int((usedFraction * 100).rounded()) }
    public var freeText: String { StorageText.size(free) + " free" }
    public var totalText: String { StorageText.size(total) }
    /// "R 2.2 MB/s  W 410 KB/s", or nil when the rates are not read.
    public var rateText: String? {
        guard read != nil || write != nil else { return nil }
        return "R " + Self.rate(read ?? 0) + "  W " + Self.rate(write ?? 0)
    }
    /// "calm", "busy" or "saturated"; nil when the busy share is not read.
    public var busyWord: String? { busy.map { DiskBusy.word($0) } }
    /// "calm 3%", or "busy 62% \u{00B7} 0.4 ms" with the average command time when there was one.
    public var busyText: String? {
        guard let b = busy, let w = busyWord else { return nil }
        return "\(w) \(Int(b.rounded()))%" + (latencyMs.map { " \u{00B7} " + Self.ms($0) } ?? "")
    }
    /// "\u{2193} 1.2 MB/s  \u{2191} 221 KB/s" (read down, write up); nil when the rates are not read.
    public var arrowText: String? {
        guard read != nil || write != nil else { return nil }
        return "\u{2193} " + Self.rate(read ?? 0) + "  \u{2191} " + Self.rate(write ?? 0)
    }
    public static func ms(_ v: Double) -> String { v < 10 ? String(format: "%.1f ms", v) : String(format: "%.0f ms", v) }
    /// One line for a headline: "Storage 412 GB free of 1.00 TB".
    public var line: String { "Storage \(freeText) of \(totalText)" }
    public static func rate(_ bps: Double) -> String {
        if bps < 1 { return "0 B/s" }
        if bps >= 1e6 { return String(format: bps >= 1e8 ? "%.0f MB/s" : "%.1f MB/s", bps / 1e6) }
        if bps >= 1e3 { return String(format: "%.0f KB/s", bps / 1e3) }
        return String(format: "%.0f B/s", bps)
    }
}

public enum StorageLevel: Int, Sendable { case good, caution, low }

public enum StorageStatus {
    /// Plenty of room (>= 10% and >= 30 GB), getting low (< 10% or < 30 GB), almost full (< 5% or < 10 GB).
    public static func level(_ s: StorageSpace) -> StorageLevel {
        if s.freeFraction < 0.05 || s.free < 10_000_000_000 { return .low }
        if s.freeFraction < 0.10 || s.free < 30_000_000_000 { return .caution }
        return .good
    }
    public static func words(_ l: StorageLevel) -> String {
        switch l {
        case .good: return "Plenty of room"
        case .caution: return "Getting low"
        case .low: return "Almost full"
        }
    }
}

// MARK: - what takes the space

/// One measured folder. `measure == nil` while it is still being measured.
public struct StorageItem: Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var path: String
    public var measure: FolderMeasure?
    public init(id: String, title: String, path: String, measure: FolderMeasure? = nil) {
        self.id = id; self.title = title; self.path = path; self.measure = measure
    }
    public var bytes: UInt64? { if case .size(let b, _)? = measure { return b }; return nil }
    public var partial: Bool { if case .size(_, let p)? = measure { return p }; return false }
}

public enum SegmentKind: String, Sendable, CaseIterable {
    case system, apps, docker, caches, clutter, files, purgeable, free
    /// The short name for a label drawn on the picture.
    public var shortTitle: String {
        switch self {
        case .system: return "macOS"
        case .apps: return "Apps"
        case .docker: return "Docker"
        case .caches: return "Caches"
        case .clutter: return "Downloads"
        case .files: return "Your files"
        case .purgeable: return "Purgeable"
        case .free: return "Free"
        }
    }
    public var title: String {
        switch self {
        case .system: return "macOS and swap"
        case .apps: return "Apps"
        case .docker: return "Docker VM disk"
        case .caches: return "Caches and developer files"
        case .clutter: return "Downloads, Trash and backups"
        case .files: return "Your files and everything else"
        case .purgeable: return "Purgeable"
        case .free: return "Free"
        }
    }
}

public struct StorageSegment: Equatable, Identifiable, Sendable {
    public var id: String { kind.rawValue }
    public var kind: SegmentKind
    public var bytes: UInt64
    public init(kind: SegmentKind, bytes: UInt64) { self.kind = kind; self.bytes = bytes }
}

public enum StorageSegments {
    /// Which part of the bar a measured folder belongs to (nil: it is not drawn separately).
    public static func kind(ofItem id: String) -> SegmentKind? { group[id] }
    static let group: [String: SegmentKind] = [
        "apps": .apps, "docker": .docker,
        "caches": .caches, "npm": .caches, "derived": .caches, "simulators": .caches, "archives": .caches, "devicesupport": .caches,
        "downloads": .clutter, "trash": .clutter, "iosbackups": .clutter,
    ]

    /// The container, split without counting anything twice: macOS (System, Preboot, Recovery... plus the VM volume that holds
    /// swap), what was measured inside the Data volume, the rest of Data, purgeable, free. The parts always add up to the container's
    /// total. `layout` is optional; without it macOS is not told apart from the rest of the used space.
    public static func make(space: StorageSpace, layout: APFSLayout?, items: [StorageItem]) -> [StorageSegment] {
        let total = space.total, free = min(space.free, total)
        let system = min(layout.map { $0.systemInUse &+ $0.vmInUse } ?? 0, total - free)
        let data = total - free - system   // what the Data volume holds, as the container accounts it

        var measured: [SegmentKind: UInt64] = [:]
        for it in items { if let b = it.bytes, let k = group[it.id] { measured[k, default: 0] += b } }
        var sum = measured.values.reduce(0, +)
        // Measured folders can never exceed the Data volume (clones and sparse files are counted by blocks, but be safe).
        if sum > data, sum > 0 {
            let f = Double(data) / Double(sum)
            for k in measured.keys { measured[k] = UInt64(Double(measured[k]!) * f) }
            sum = measured.values.reduce(0, +)
        }
        let afterMeasured = data - min(sum, data)
        // Some caches are also purgeable: if the two together do not fit, the purgeable bar gives way and its number stays in the text.
        let purge = min(space.purgeable, afterMeasured)
        let rest = afterMeasured - purge

        var out: [StorageSegment] = []
        func add(_ k: SegmentKind, _ b: UInt64) { out.append(StorageSegment(kind: k, bytes: b)) }
        add(.system, system)
        for k in [SegmentKind.apps, .docker, .caches, .clutter] { add(k, measured[k] ?? 0) }
        add(.files, rest)
        add(.purgeable, purge)
        add(.free, free)
        return out
    }
}

// MARK: - plain advice

public enum StorageAdvice {
    /// One calm sentence for a folder, only when it is big enough to matter. Advice only: this app never deletes anything.
    public static func line(id: String, bytes: UInt64) -> String? {
        let gb = Double(bytes) / 1e9
        switch id {
        case "docker":
            guard gb >= 1 else { return nil }
            return "Images, containers and volumes all live in this one disk file. It can look far bigger in Finder (it is a sparse file); this is what it really takes. `docker system prune` removes unused containers and networks, `docker image prune -a` unused images; Docker then usually gives the space back."
        case "derived":
            return gb >= 0.5 ? "Xcode's build files. Safe to delete: Xcode rebuilds them the next time you build." : nil
        case "simulators":
            return gb >= 1 ? "Simulator devices and runtimes. `xcrun simctl delete unavailable` removes the ones no Xcode uses any more." : nil
        case "archives":
            return gb >= 1 ? "Old app archives. Keep the ones you may still need to submit or symbolicate." : nil
        case "devicesupport":
            return gb >= 1 ? "Debug files for iPhones you connected. Xcode downloads them again when needed." : nil
        case "trash":
            return gb >= 0.5 ? "Already deleted, still taking room. Empty the Trash in Finder to get it back." : nil
        case "downloads":
            return gb >= 2 ? "Look through Downloads for old installers and archives." : nil
        case "iosbackups":
            return gb >= 1 ? "Backups of iPhones and iPads. In Finder, pick the device and use Manage Backups to remove old ones." : nil
        case "caches":
            return gb >= 2 ? "Apps rebuild their caches, so clearing them is safe, but those apps may be slower the first time. macOS also clears some on its own when room runs short." : nil
        case "npm":
            return gb >= 1 ? "Downloaded packages. `npm cache clean --force` clears it; npm fetches what it needs again." : nil
        case "mail":
            return gb >= 2 ? "Mail keeps its messages and attachments here. Mail > Settings can remove downloaded attachments." : nil
        default:
            return nil
        }
    }

    /// Why a folder has no number.
    public static func why(_ m: FolderMeasure?) -> String {
        switch m {
        case nil: return "measuring\u{2026}"
        case .denied?: return "macOS keeps this folder private; it needs Full Disk Access"
        case .missing?: return "not on this Mac"
        case .timedOut?: return "too big to measure quickly"
        case .size?: return ""
        }
    }

    /// Items that could not be read because macOS keeps them private (named so the page can say what it cannot see).
    public static func unreadable(_ items: [StorageItem]) -> [StorageItem] { items.filter { $0.measure == .denied } }
    /// Folders measured with some sub-folders refused: the number is at least that.
    public static func atLeast(_ item: StorageItem) -> Bool { item.partial }
}

// MARK: - top readers and writers

public struct DiskUser: Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var bundlePath: String?
    public var bytesPerSec: Double
    public init(id: String, name: String, bundlePath: String? = nil, bytesPerSec: Double) { self.id = id; self.name = name; self.bundlePath = bundlePath; self.bytesPerSec = bytesPerSec }
}

public enum DiskUsers {
    /// The apps moving the most data right now (reads plus writes: the per-process counter does not split them), above 100 KB/s.
    public static func top(_ groups: [GroupRecord], limit: Int, floor: Double = 100_000) -> [DiskUser] {
        groups.compactMap { g -> DiskUser? in
            guard let v = g.diskBytesPerSec, v >= floor else { return nil }
            return DiskUser(id: g.id, name: g.name, bundlePath: g.bundlePath, bytesPerSec: v)
        }
        .sorted { $0.bytesPerSec != $1.bytesPerSec ? $0.bytesPerSec > $1.bytesPerSec : $0.name < $1.name }
        .prefix(limit).map { $0 }
    }
}
