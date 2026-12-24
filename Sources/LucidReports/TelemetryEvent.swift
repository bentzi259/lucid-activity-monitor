import Foundation
import LucidShared

/// Anonymous usage statistics: the event model. It is exactly the relay's schema (relay/src/events.ts): every value is a number in a fixed
/// range or one of the words below. There is no String field that could hold a process name, a path or anything typed.
/// `TelemetryValidator` repeats the relay's rules on the Mac, and a test compares these word lists with the relay's.
public enum Telemetry {
    public enum Family: String, CaseIterable, Codable, Sendable { case macbookpro, macbookair, macmini, macstudio, imac, macpro, vm, other }
    public enum Helper: String, CaseIterable, Codable, Sendable { case running, notRegistered, needsApproval, notAnswering, unknown }
    public enum Motion: String, CaseIterable, Codable, Sendable { case full, calm, still }
    public enum Picture: String, CaseIterable, Codable, Sendable { case neuralCosmos, processCloud, glassInstruments, holographicVitals }
    public enum Appearance: String, CaseIterable, Codable, Sendable { case system, dark, light }
    public enum Page: String, CaseIterable, Codable, Sendable { case overview, apps, processes, cpu, memory, energy, gpu, disk, network, battery, fans, settings }
    public enum Feature: String, CaseIterable, Codable, Sendable {
        case speedTestRun, speedTestAuto, helperEnabled, processQuit, processForceQuit, settingsOpened, reportProblem, copyDiagnostics, diagnose
    }
    public enum PerfMetric: String, CaseIterable, Codable, Sendable { case launchTime, frameDrop, memoryPeak }

    /// The once-a-day description of this Mac and these settings. Version, build and macOS ride on the batch.
    public struct Daily: Equatable, Codable, Sendable {
        public var family: Family, chip: ProblemReport.Chip
        public var cpuP: Int, cpuE: Int, gpuCores: Int
        public var battery: Bool
        public var helper: Helper, motion: Motion, picture: Picture, appearance: Appearance
        public init(family: Family, chip: ProblemReport.Chip, cpuP: Int, cpuE: Int, gpuCores: Int, battery: Bool, helper: Helper, motion: Motion, picture: Picture, appearance: Appearance) {
            self.family = family; self.chip = chip; self.cpuP = cpuP; self.cpuE = cpuE; self.gpuCores = gpuCores; self.battery = battery
            self.helper = helper; self.motion = motion; self.picture = picture; self.appearance = appearance
        }
    }

    /// "MacBookPro18,3" -> macbookpro. Since 2023 every new Mac reports a plain "MacNN,N", so after a short list of known
    /// desktops, a "Mac" with a battery is a MacBook: no fans means an Air, fans mean a Pro.
    public static func family(ofModel id: String?, hasBattery: Bool = false, fanCount: Int = 0) -> Family {
        guard let id else { return .other }
        let studio: Set<String> = ["Mac13,1", "Mac13,2", "Mac14,13", "Mac14,14", "Mac15,14", "Mac16,9"]
        let mini: Set<String> = ["Mac14,3", "Mac14,12", "Mac16,10", "Mac16,11"]
        if studio.contains(id) { return .macstudio }
        if mini.contains(id) { return .macmini }
        for (p, f) in [("MacBookPro", Family.macbookpro), ("MacBookAir", .macbookair), ("Macmini", .macmini), ("iMac", .imac), ("MacPro", .macpro), ("VirtualMac", .vm)] where id.hasPrefix(p) { return f }
        if id.hasPrefix("Mac"), hasBattery { return fanCount == 0 ? .macbookair : .macbookpro }
        return .other
    }

    /// "26.1.2" -> "26.1".
    public static func majorMinor(_ v: String) -> String {
        let p = v.split(separator: ".").prefix(2).map(String.init)
        return p.count == 2 && p.allSatisfy({ Int($0) != nil }) ? p.joined(separator: ".") : "0.0"
    }
}

public enum TelemetryEvent: Equatable, Sendable {
    case daily(Telemetry.Daily)
    case page(Telemetry.Page)
    case feature(Telemetry.Feature)
    case perf(Telemetry.PerfMetric, bucket: Int)
    case log(LucidLog.Entry, count: Int)

    /// Events that belong to a counted install (they travel with the install id); perf and log events never do.
    public var isIdentified: Bool {
        switch self { case .daily, .page, .feature: true; case .perf, .log: false }
    }
    /// Which switch covers it: usage statistics, or problem reports (error logs).
    public var isUsage: Bool { if case .log = self { false } else { true } }
}

extension TelemetryEvent: Codable {
    private enum K: String, CodingKey {
        case t, family, chip, cpuP, cpuE, gpuCores, battery, helper, motion, picture, appearance, page, feature, metric, bucket, subsystem, category, code, level, count
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        switch try c.decode(String.self, forKey: .t) {
        case "daily":
            self = .daily(.init(family: try c.decode(.family), chip: try c.decode(.chip), cpuP: try c.decode(.cpuP), cpuE: try c.decode(.cpuE), gpuCores: try c.decode(.gpuCores),
                                battery: try c.decode(.battery), helper: try c.decode(.helper), motion: try c.decode(.motion), picture: try c.decode(.picture), appearance: try c.decode(.appearance)))
        case "page": self = .page(try c.decode(.page))
        case "feature": self = .feature(try c.decode(.feature))
        case "perf": self = .perf(try c.decode(.metric), bucket: try c.decode(.bucket))
        case "log": self = .log(.init(subsystem: try c.decode(.subsystem), category: try c.decode(.category), code: try c.decode(.code), level: try c.decode(.level)), count: try c.decode(.count))
        default: throw DecodingError.dataCorruptedError(forKey: .t, in: c, debugDescription: "unknown event type")
        }
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: K.self)
        switch self {
        case .daily(let d):
            try c.encode("daily", forKey: .t); try c.encode(d.family, forKey: .family); try c.encode(d.chip, forKey: .chip); try c.encode(d.cpuP, forKey: .cpuP)
            try c.encode(d.cpuE, forKey: .cpuE); try c.encode(d.gpuCores, forKey: .gpuCores); try c.encode(d.battery, forKey: .battery); try c.encode(d.helper, forKey: .helper)
            try c.encode(d.motion, forKey: .motion); try c.encode(d.picture, forKey: .picture); try c.encode(d.appearance, forKey: .appearance)
        case .page(let p): try c.encode("page", forKey: .t); try c.encode(p, forKey: .page)
        case .feature(let f): try c.encode("feature", forKey: .t); try c.encode(f, forKey: .feature)
        case .perf(let m, let b): try c.encode("perf", forKey: .t); try c.encode(m, forKey: .metric); try c.encode(b, forKey: .bucket)
        case .log(let l, let n):
            try c.encode("log", forKey: .t); try c.encode(l.subsystem, forKey: .subsystem); try c.encode(l.category, forKey: .category)
            try c.encode(l.code, forKey: .code); try c.encode(l.level, forKey: .level); try c.encode(n, forKey: .count)
        }
    }
}
private extension KeyedDecodingContainer { func decode<T: Decodable>(_ k: Key) throws -> T { try decode(T.self, forKey: k) } }

/// One request body for POST /v1/events.
public struct TelemetryBatch: Codable, Equatable, Sendable {
    public var v = 1
    public var installId: String?     // only on batches of identified events
    public var appVersion: String
    public var build: Int
    public var macOS: String          // major.minor
    public var events: [TelemetryEvent]

    public init(installId: String?, appVersion: String, build: Int, macOS: String, events: [TelemetryEvent]) {
        self.installId = installId; self.appVersion = appVersion; self.build = build; self.macOS = macOS; self.events = events
    }
    public func json(pretty: Bool = false) -> String {
        let e = JSONEncoder()
        e.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: (try? e.encode(self)) ?? Data("{}".utf8), as: UTF8.self)
    }
    public func body() -> Data { Data(json().utf8) }
}

/// The relay's validation rules, repeated on the Mac (relay/src/events.ts is the source of truth).
public enum TelemetryValidator {
    public static let maxBodyBytes = 12 * 1024
    public static let maxEvents = 60
    public static let maxBucket = 9
    public static let maxLogCount = 1000
    private static func matches(_ s: String, _ p: String) -> Bool { s.count <= 40 && s.range(of: p, options: .regularExpression) != nil }

    /// nil when valid, else the name of the first bad part.
    public static func problem(_ b: TelemetryBatch) -> String? {
        if b.v != 1 { return "v" }
        if !matches(b.appVersion, "^[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}(-(alpha|beta|rc)\\.[0-9]{1,3})?$") { return "appVersion" }
        if !(0...1_000_000).contains(b.build) { return "build" }
        if !matches(b.macOS, "^[0-9]{1,2}\\.[0-9]{1,2}$") { return "macOS" }
        if b.events.isEmpty || b.events.count > maxEvents { return "events" }
        let identified = b.events.filter(\.isIdentified).count
        if identified != 0 && identified != b.events.count { return "mixed identified and anonymous events" }
        if identified > 0 {
            guard let id = b.installId, matches(id, "^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$") else { return "installId" }
        } else if b.installId != nil { return "installId must be absent" }
        for e in b.events {
            switch e {
            case .daily(let d): if !(0...64).contains(d.cpuP) || !(0...64).contains(d.cpuE) || !(0...256).contains(d.gpuCores) { return "daily" }
            case .perf(_, let k): if !(0...maxBucket).contains(k) { return "perf" }
            case .log(_, let n): if !(1...maxLogCount).contains(n) { return "log" }
            case .page, .feature: break
            }
        }
        if b.body().count > maxBodyBytes { return "size" }
        return nil
    }
}

/// Raw measurements to the fixed buckets that are sent (index = how many edges the value reached).
public enum TelemetryBuckets {
    public static let launchMs: [Double] = [300, 600, 1000, 1500, 2500, 4000, 7000, 12000, 20000]
    public static let frameDropPercent: [Double] = [0.5, 1, 2, 4, 7, 12, 20, 35, 60]
    public static let memoryMB: [Double] = [100, 150, 200, 300, 400, 600, 900, 1400, 2500]
    public static func bucket(_ v: Double, edges: [Double]) -> Int { min(TelemetryValidator.maxBucket, edges.filter { v >= $0 }.count) }
}
