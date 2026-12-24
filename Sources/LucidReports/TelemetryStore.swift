import Foundation
import LucidShared

/// The disk side of usage statistics, under Application Support/Lucid/telemetry: `queue.json` (events waiting to be sent), `state.json`
/// (today's counters and the sending state) and `last-sent.json` (the exact body of the last request, for "Show what is sent").
/// Caps live here, so no caller can exceed them: one daily ping, 30 log rows, about 100 events a day, 7 days of age.
public final class TelemetryStore: @unchecked Sendable {
    public static let maxPerDay = 100
    public static let maxLogRowsPerDay = 30
    public static let maxAge: TimeInterval = 7 * 86_400
    public static let maxQueued = 500

    public struct Queued: Codable, Equatable, Sendable { public var ts: Int; public var event: TelemetryEvent }
    public struct State: Codable, Equatable, Sendable {
        public var day = ""
        public var dailyDone = false
        public var seenPages: [String] = []
        public var seenFeatures: [String] = []
        public var perfToday = 0   // perf rows today (one per metric, at most 3)
        public var recordedToday = 0
        /// Log counters not yet turned into rows: "subsystem|category|code|level" -> count.
        public var pendingLogs: [String: Int] = [:]
        public var logRowsToday = 0
        // sending
        public var stopped = false            // the relay answered 410: never again
        public var failures = 0
        public var nextAttempt: Double = 0    // unix seconds
        public init() {}
    }

    public static var defaultDir: URL {
        (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory()))
            .appendingPathComponent("Lucid/telemetry", isDirectory: true)
    }

    public let dir: URL
    private let lock = NSLock()
    public init(dir: URL = TelemetryStore.defaultDir) { self.dir = dir }

    private var queueURL: URL { dir.appendingPathComponent("queue.json") }
    private var stateURL: URL { dir.appendingPathComponent("state.json") }
    private var lastURL: URL { dir.appendingPathComponent("last-sent.json") }
    static func utcDay(_ d: Date) -> String { ReportSender.utcDay(d) }

    // MARK: raw access (call with the lock held)
    private func readQueue() -> [Queued] { (try? Data(contentsOf: queueURL)).flatMap { try? JSONDecoder().decode([Queued].self, from: $0) } ?? [] }
    private func writeQueue(_ q: [Queued]) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
        try? e.encode(q).write(to: queueURL, options: .atomic)
    }
    private func readState() -> State { (try? Data(contentsOf: stateURL)).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State() }
    private func writeState(_ s: State) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? JSONEncoder().encode(s).write(to: stateURL, options: .atomic)
    }
    private func rolled(_ s: State, now: Date) -> State {
        let today = Self.utcDay(now)
        guard s.day != today else { return s }
        var n = s; n.day = today; n.dailyDone = false; n.seenPages = []; n.seenFeatures = []; n.perfToday = 0; n.recordedToday = 0; n.logRowsToday = 0
        return n
    }

    // MARK: public
    public func state() -> State { lock.lock(); defer { lock.unlock() }; return readState() }
    public func update(_ f: (inout State) -> Void) { lock.lock(); defer { lock.unlock() }; var s = readState(); f(&s); writeState(s) }
    public func queued() -> [Queued] { lock.lock(); defer { lock.unlock() }; return readQueue() }
    public func lastSentJSON() -> String? { try? String(contentsOf: lastURL, encoding: .utf8) }
    public func saveLastSent(_ json: String) {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? Data(json.utf8).write(to: lastURL, options: .atomic)
    }

    /// Adds an event if every cap allows it. Returns whether it was stored.
    @discardableResult
    public func enqueue(_ event: TelemetryEvent, now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var s = rolled(readState(), now: now)
        defer { writeState(s) }
        guard s.recordedToday < Self.maxPerDay else { return false }
        switch event {
        case .daily: guard !s.dailyDone else { return false }; s.dailyDone = true
        case .page(let p): guard !s.seenPages.contains(p.rawValue) else { return false }; s.seenPages.append(p.rawValue)
        case .feature(let f): guard !s.seenFeatures.contains(f.rawValue) else { return false }; s.seenFeatures.append(f.rawValue)
        case .perf: guard s.perfToday < 3 else { return false }; s.perfToday += 1
        case .log: break   // logs come in through `countLog` and `materializeLogs`
        }
        var q = readQueue()
        q.append(Queued(ts: Int(now.timeIntervalSince1970), event: event))
        if q.count > Self.maxQueued { q.removeFirst(q.count - Self.maxQueued) }
        writeQueue(q)
        s.recordedToday += 1
        return true
    }

    /// Counts one occurrence of a log entry. A new (subsystem, category, code, level) combination is a new row for today; at most 30 rows a day.
    @discardableResult
    public func countLog(_ e: LucidLog.Entry, now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var s = rolled(readState(), now: now)
        defer { writeState(s) }
        let key = [e.subsystem.rawValue, e.category.rawValue, e.code.rawValue, e.level.rawValue].joined(separator: "|")
        if let n = s.pendingLogs[key] { s.pendingLogs[key] = min(TelemetryValidator.maxLogCount, n + 1); return true }
        guard s.logRowsToday < Self.maxLogRowsPerDay, s.recordedToday < Self.maxPerDay else { return false }
        s.logRowsToday += 1; s.recordedToday += 1
        s.pendingLogs[key] = 1
        return true
    }

    /// Turns the pending log counters into queued rows (one row per combination) and clears them.
    public func materializeLogs(now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        var s = readState()
        guard !s.pendingLogs.isEmpty else { return }
        var q = readQueue()
        for (key, n) in s.pendingLogs.sorted(by: { $0.key < $1.key }) {
            let p = key.split(separator: "|").map(String.init)
            guard p.count == 4, let sub = LucidLog.Subsystem(rawValue: p[0]), let cat = LucidLog.Category(rawValue: p[1]),
                  let code = LucidLog.Code(rawValue: p[2]), let lvl = LucidLog.Level(rawValue: p[3]) else { continue }
            q.append(Queued(ts: Int(now.timeIntervalSince1970), event: .log(.init(subsystem: sub, category: cat, code: code, level: lvl), count: n)))
        }
        s.pendingLogs = [:]
        if q.count > Self.maxQueued { q.removeFirst(q.count - Self.maxQueued) }
        writeQueue(q); writeState(s)
    }

    /// Drops events older than 7 days and those whose switch is off.
    public func prune(now: Date = Date(), usage: Bool, reports: Bool) {
        lock.lock(); defer { lock.unlock() }
        let q = readQueue()
        let keep = q.filter { now.timeIntervalSince1970 - TimeInterval($0.ts) <= Self.maxAge && ($0.event.isUsage ? usage : reports) }
        if keep.count != q.count { writeQueue(keep) }
        if !reports { var s = readState(); if !s.pendingLogs.isEmpty { s.pendingLogs = [:]; writeState(s) } }
    }

    public func remove(_ items: [Queued]) {
        lock.lock(); defer { lock.unlock() }
        let q = readQueue()
        var drop = items
        writeQueue(q.filter { x in if let i = drop.firstIndex(of: x) { drop.remove(at: i); return false }; return true })
    }
    public func clearQueue() { lock.lock(); defer { lock.unlock() }; writeQueue([]) }
    /// Everything this module keeps on disk (the queue, today's counters, the last request). The install id is in UserDefaults.
    public func deleteAll() { lock.lock(); defer { lock.unlock() }; try? FileManager.default.removeItem(at: dir) }
}
