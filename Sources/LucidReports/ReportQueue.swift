import Foundation

/// Reports waiting to be sent, one JSON file each, under Application Support/Lucid/reports. At most 50 reports and 30 days.
public struct ReportQueue: Sendable {
    public static let maxReports = 50
    public static let maxAge: TimeInterval = 30 * 86_400
    public let dir: URL

    public init(dir: URL = ReportQueue.defaultDir) { self.dir = dir }
    public static var defaultDir: URL {
        (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory()))
            .appendingPathComponent("Lucid/reports", isDirectory: true)
    }

    private func ensure() { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    private var lastFile: URL { dir.appendingPathComponent("last-report.json") }

    public struct Item: Equatable, Sendable { public var url: URL; public var report: ProblemReport }

    /// Oldest first. Files that do not decode are deleted.
    public func items() -> [Item] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix("r-") && $0.hasSuffix(".json") }.sorted()
        return names.compactMap { n in
            let u = dir.appendingPathComponent(n)
            if let d = try? Data(contentsOf: u), let r = try? JSONDecoder().decode(ProblemReport.self, from: d) { return Item(url: u, report: r) }
            try? FileManager.default.removeItem(at: u)
            return nil
        }
    }

    /// Adds a report unless the same problem (kind + signature) was queued in the last 24 hours. Returns whether it was stored.
    @discardableResult
    public func enqueue(_ r: ProblemReport, now: Date = Date()) -> Bool {
        ensure()
        prune(now: now)
        let existing = items()
        if existing.contains(where: { $0.report.signature == r.signature && $0.report.kind == r.kind && abs($0.report.timestamp - r.timestamp) < 86_400 }) { return false }
        let name = String(format: "r-%012d-%@.json", r.timestamp, UUID().uuidString.prefix(8).lowercased())
        guard (try? r.body().write(to: dir.appendingPathComponent(name), options: .atomic)) != nil else { return false }
        try? Data(r.json().utf8).write(to: lastFile, options: .atomic)
        prune(now: now)
        return true
    }

    public func remove(_ item: Item) { try? FileManager.default.removeItem(at: item.url) }

    /// Drops reports older than 30 days, then the oldest ones above 50.
    public func prune(now: Date = Date()) {
        var list = items()
        for i in list where now.timeIntervalSince1970 - TimeInterval(i.report.timestamp) > Self.maxAge { remove(i) }
        list = items()
        if list.count > Self.maxReports { for i in list.prefix(list.count - Self.maxReports) { remove(i) } }
    }

    /// The exact JSON of the newest report this app made (kept even after it was sent), or nil.
    public func lastReportJSON() -> String? { try? String(contentsOf: lastFile, encoding: .utf8) }
    public func clearAll() { for i in items() { remove(i) } }
}
