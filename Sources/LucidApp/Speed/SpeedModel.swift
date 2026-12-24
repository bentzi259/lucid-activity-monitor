import Foundation

// The speed test: what one result holds, how it is read from `networkQuality -c`, how it is said in words,
// when an automatic run is allowed, and the small file that keeps the last results. Pure and unit-tested.

/// One finished test. Speeds are megabits per second (as Apple's tool counts them: bits / 1e6).
struct SpeedResult: Codable, Equatable, Identifiable {
    var date: Date
    var downMbps: Double?
    var upMbps: Double?
    /// Responsiveness in round trips per minute (Apple's RPM). Higher is better.
    var rpm: Double?
    var baseRttMs: Double?
    /// "wifi", "wired" or nil; the interface the test ran on (en0) and the test's own word for its type.
    var interfaceKind: String?
    var interfaceName: String?
    /// Bytes moved in both directions, when the tool said.
    var bytes: Int64?
    var automatic: Bool
    var id: Date { date }
}

enum SpeedError: Error, Equatable { case notRun, timedOut, unreadable, noNumbers }

/// The JSON that `networkQuality -c` prints. Every field is optional: a field that is missing is just not shown.
struct NetworkQualityOutput: Decodable {
    var dl_throughput: Double?
    var ul_throughput: Double?
    var responsiveness: Double?
    var base_rtt: Double?
    var interface_name: String?
    var dl_bytes_transferred: Double?
    var ul_bytes_transferred: Double?
    var other: Other?
    struct Other: Decodable {
        var interfaceType: [String: Double]?
        enum CodingKeys: String, CodingKey { case interfaceType = "interface-type" }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            interfaceType = try? c.decode([String: Double].self, forKey: .interfaceType)
        }
    }

    static func result(from data: Data, date: Date, automatic: Bool) throws -> SpeedResult {
        guard let o = try? JSONDecoder().decode(NetworkQualityOutput.self, from: data) else { throw SpeedError.unreadable }
        let down = o.dl_throughput.map { $0 / 1e6 }, up = o.ul_throughput.map { $0 / 1e6 }
        guard down != nil || up != nil else { throw SpeedError.noNumbers }
        let moved = [o.dl_bytes_transferred, o.ul_bytes_transferred].compactMap { $0 }
        let kind = o.other?.interfaceType?.max { $0.value < $1.value }?.key
        return SpeedResult(date: date, downMbps: down, upMbps: up, rpm: o.responsiveness, baseRttMs: o.base_rtt,
                           interfaceKind: kind == "wifi" ? "wifi" : (kind == nil ? nil : "wired"),
                           interfaceName: o.interface_name, bytes: moved.isEmpty ? nil : Int64(moved.reduce(0, +)), automatic: automatic)
    }
}

// MARK: - words

enum SpeedFormat {
    /// "392" and "Mbps": one decimal under 10, none under 1000, Gbps from 1000.
    static func speed(_ mbps: Double?) -> (value: String, unit: String) {
        guard let m = mbps, m >= 0 else { return ("\u{2014}", "Mbps") }
        if m >= 1000 { return (String(format: "%.2f", m / 1000), "Gbps") }
        if m < 10 { return (String(format: "%.1f", m), "Mbps") }
        return (String(format: "%.0f", m), "Mbps")
    }
    static func speedText(_ mbps: Double?) -> String { let s = speed(mbps); return s.value == "\u{2014}" ? s.value : "\(s.value) \(s.unit)" }

    enum Band: Equatable { case low, medium, high }
    /// Apple's own bands for responsiveness: under 200 RPM is Low, 200 to 1000 is Medium, over 1000 is High.
    static func band(rpm: Double) -> Band { rpm < 200 ? .low : (rpm < 1000 ? .medium : .high) }
    static func bandWord(_ b: Band) -> String { b == .low ? "Low" : (b == .medium ? "Medium" : "High") }
    /// What a band means for a call. Kept modest: it is a measure of delay under load, not a promise.
    static func callLine(_ b: Band) -> String { b == .low ? "Calls may stutter" : (b == .medium ? "Fine for most video calls" : "Good for video calls") }
    static func responsiveness(_ rpm: Double?) -> String? {
        guard let r = rpm, r > 0 else { return nil }
        let b = band(rpm: r)
        return "\(bandWord(b)) \u{00B7} \(callLine(b))"
    }
    static func rpmText(_ rpm: Double?) -> String? { rpm.flatMap { $0 > 0 ? String(format: "%.0f RPM", $0) : nil } }

    static func ago(_ date: Date, now: Date) -> String {
        let s = now.timeIntervalSince(date)
        if s < 60 { return "just now" }
        if s < 3600 { return "\(Int(s / 60)) min ago" }
        if s < 86_400 { return "\(Int(s / 3600)) h ago" }
        return "\(Int(s / 86_400)) d ago"
    }
    /// "Wi-Fi (en0)", "Ethernet (en5)", or just "en0".
    static func interfaceText(kind: String?, name: String?) -> String? {
        let word = kind == "wifi" ? "Wi-Fi" : (kind == "wired" ? "Ethernet" : nil)
        switch (word, name) {
        case let (w?, n?): return "\(w) (\(n))"
        case let (w?, nil): return w
        case let (nil, n?): return n
        default: return nil
        }
    }
    static func data(_ bytes: Int64?) -> String? {
        guard let b = bytes, b > 0 else { return nil }
        let mb = Double(b) / 1e6
        return mb >= 1000 ? String(format: "%.1f GB", mb / 1000) : String(format: "%.0f MB", mb)
    }
}

// MARK: - when a test may run by itself

enum SpeedInterface: Equatable { case wifi, wired, other }
struct SpeedPathState: Equatable {
    var satisfied: Bool, expensive: Bool, constrained: Bool, interface: SpeedInterface
}
struct SpeedPowerState: Equatable { var onAC: Bool, lowPower: Bool }

enum SpeedTestPolicy {
    static let minGap: TimeInterval = 24 * 3600
    static let quietNeeded: TimeInterval = 120
    static let quietBytesPerSecond: Double = 1_000_000

    enum Block: Equatable {
        case off, diagnostics, running, tooSoon, offline, expensive, constrained, notWifiOrWired, battery, lowPower, busy, quietUnknown
    }

    /// The first rule that stops an automatic run, or nil when it may go. `quietFor` is how long the network has stayed under
    /// 1 MB/s; nil means it is not known, which blocks.
    static func blocker(now: Date, lastRun: Date?, path: SpeedPathState, power: SpeedPowerState, quietFor: TimeInterval?,
                        enabled: Bool = true, diagnostics: Bool = false, running: Bool = false) -> Block? {
        if !enabled { return .off }
        if diagnostics { return .diagnostics }
        if running { return .running }
        if let last = lastRun, last <= now, now.timeIntervalSince(last) < minGap { return .tooSoon }   // a clock set back counts as due
        if !path.satisfied { return .offline }
        if path.expensive { return .expensive }
        if path.constrained { return .constrained }
        if path.interface == .other { return .notWifiOrWired }
        if !power.onAC { return .battery }
        if power.lowPower { return .lowPower }
        guard let q = quietFor else { return .quietUnknown }
        if q < quietNeeded { return .busy }
        return nil
    }

    /// How old the newest result may be before opening the Network page starts a new test.
    static let pageOpenGap: TimeInterval = 3600

    /// Opening the Network page: run when the newest test is over an hour old (or there is none), the line is fine to use
    /// (online, not a hotspot, not Low Data Mode) and nothing is running. No power or quiet rule: the user is looking at the page.
    static func shouldRunOnPageOpen(now: Date, lastRun: Date?, path: SpeedPathState, running: Bool,
                                    enabled: Bool = true, diagnostics: Bool = false) -> Bool {
        if !enabled || diagnostics || running { return false }
        if let last = lastRun, last <= now, now.timeIntervalSince(last) < pageOpenGap { return false }
        return path.satisfied && !path.expensive && !path.constrained
    }

    static func shouldRunAutomatically(now: Date, lastRun: Date?, path: SpeedPathState, power: SpeedPowerState, quietFor: TimeInterval?,
                                       enabled: Bool = true, diagnostics: Bool = false, running: Bool = false) -> Bool {
        blocker(now: now, lastRun: lastRun, path: path, power: power, quietFor: quietFor, enabled: enabled, diagnostics: diagnostics, running: running) == nil
    }
}

/// Turns byte-rate readings into "how long has it been quiet".
struct SpeedQuietTracker: Equatable {
    private(set) var quietSince: Date?
    mutating func feed(bytesPerSecond: Double, at now: Date) {
        if bytesPerSecond >= SpeedTestPolicy.quietBytesPerSecond { quietSince = nil } else if quietSince == nil { quietSince = now }
    }
    func quietFor(now: Date) -> TimeInterval? { quietSince.map { max(0, now.timeIntervalSince($0)) } }
}

// MARK: - settings and the kept results

struct SpeedSettings: @unchecked Sendable {
    static let autoKey = "SpeedTestAuto"
    static let lastAutoKey = "SpeedTestLastAutoAttempt"
    let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    /// On unless the user turned it off.
    var autoEnabled: Bool {
        get { defaults.object(forKey: Self.autoKey) == nil ? true : defaults.bool(forKey: Self.autoKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.autoKey) }
    }
    /// When an automatic run last started, win or fail, so a failing test is not retried every 15 minutes.
    var lastAutoAttempt: Date? {
        get { (defaults.object(forKey: Self.lastAutoKey) as? Double).map { Date(timeIntervalSince1970: $0) } }
        nonmutating set { defaults.set(newValue?.timeIntervalSince1970, forKey: Self.lastAutoKey) }
    }
}

/// The last results, newest first, in one small JSON file.
struct SpeedResultStore {
    static let keep = 10
    let url: URL
    static var standardURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Lucid", isDirectory: true).appendingPathComponent("speed-results.json")
    }
    init(url: URL = SpeedResultStore.standardURL) { self.url = url }

    static func trimmed(_ r: [SpeedResult]) -> [SpeedResult] { Array(r.sorted { $0.date > $1.date }.prefix(keep)) }
    func load() -> [SpeedResult] {
        guard let d = try? Data(contentsOf: url) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        return Self.trimmed((try? dec.decode([SpeedResult].self, from: d)) ?? [])
    }
    @discardableResult
    func add(_ r: SpeedResult) -> [SpeedResult] {
        let all = Self.trimmed(load() + [r])
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? enc.encode(all) { try? d.write(to: url, options: .atomic) }
        return all
    }
}
