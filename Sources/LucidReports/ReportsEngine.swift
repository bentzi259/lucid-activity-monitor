import Foundation
import LucidCore
import LucidShared

/// Ties it together: records a problem into the queue, scans the app's own crash files, sends what is allowed.
/// Everything that can leave the Mac goes through `ReportSender`, which refuses before consent, when off, for the placeholder relay and in dev builds.
public actor ReportsEngine {
    public let settings: ReportsSettings
    public let queue: ReportQueue
    private let sender: ReportSender
    private let context: @Sendable () -> MachineContext
    private var cached: MachineContext?
    private let crashDir: URL
    private let clock: @Sendable () -> Date
    private var findings: [CrashFinding] = []

    public init(settings: ReportsSettings = ReportsSettings(), queue: ReportQueue = ReportQueue(), transport: ReportTransport = URLSessionTransport(),
                sendingBuild: Bool = ReportsSettings.isSendingBuild(), crashDir: URL = CrashScanner.defaultDir,
                context: @escaping @Sendable () -> MachineContext = { MachineContext.current() }, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.settings = settings; self.queue = queue; self.crashDir = crashDir; self.context = context; self.clock = clock
        self.sender = ReportSender(settings: settings, queue: queue, transport: transport, sendingBuild: sendingBuild)
    }

    private func ctx() -> MachineContext { if let c = cached { return c }; let c = context(); cached = c; return c }

    /// Own events: a report without frames. Stored locally whatever the choice is (reports stay readable), sent only when allowed.
    public func record(_ kind: ProblemReport.Kind, sensors: [ProblemReport.Sensor] = []) {
        let seed = sensors.map(\.rawValue).sorted().joined(separator: ",")
        let r = ctx().report(kind: kind, signature: ReportSignature.make(kind: kind, frames: [], seed: seed), extraMissing: sensors,
                             installId: settings.installID(), timestamp: Int(clock().timeIntervalSince1970))
        queue.enqueue(r, now: clock())
    }

    /// On launch: turns Lucid's own new crash files into reports. First scan looks back 2 days only.
    @discardableResult
    public func scanCrashes() -> Int {
        let now = clock()
        let since = settings.lastScan ?? now.addingTimeInterval(-2 * 86_400)
        var made = 0
        for f in CrashScanner.newFiles(in: crashDir, since: since) {
            guard let d = try? Data(contentsOf: f.url, options: .mappedIfSafe), let p = CrashReportParser.parse(d) else { continue }
            var c = ctx()
            if let v = p.appVersion, ProblemReport.versionOK(v) { c.appVersion = v }
            if let b = p.build { c.build = b }
            let r = c.report(kind: .crash, signature: ReportSignature.make(kind: .crash, frames: p.frames, seed: p.exceptionSeed), frames: p.frames,
                             installId: settings.installID(), timestamp: p.timestamp ?? Int(f.modified.timeIntervalSince1970))
            findings.append(CrashFinding(signature: r.signature, frames: p.frames, appVersion: c.appVersion, build: c.build, timestamp: r.timestamp,
                                         exception: CrashFinding.cleanException(p.exceptionSeed)))
            if queue.enqueue(r, now: now) { made += 1 }
        }
        settings.lastScan = now
        return made
    }

    /// The crashes `scanCrashes` found since the last call (for the "Report on GitHub" question).
    public func takeCrashFindings() -> [CrashFinding] { defer { findings = [] }; return findings }

    @discardableResult
    public func flush() async -> [ReportSender.Outcome] {
        var out: [ReportSender.Outcome] = []
        for _ in 0..<(ReportSender.maxPerDay + 3) {
            let o = await sender.sendNext(now: clock())
            out.append(o)
            if o != .sent && o != .dropped { break }
        }
        return out
    }

    /// For the consent sheet: a real report built from this Mac, marked as an example by its content (a crash with one made-up frame).
    public func exampleReport() -> ProblemReport {
        ctx().report(kind: .crash, signature: ReportSignature.make(kind: .crash, frames: [], seed: "example"),
                     frames: [.init(imageUUID: "6F2C0A1B-7D3E-4C55-9B1A-2E8F4D6A3C70", offset: 184_320)],
                     installId: settings.installID(), timestamp: Int(clock().timeIntervalSince1970))
    }

    /// The exact JSON of the last report this app made, or nil.
    public func lastReportJSON() -> String? { queue.lastReportJSON() }
    public func machineContext() -> MachineContext { ctx() }
}

extension ProblemReport {
    static func versionOK(_ v: String) -> Bool { v.range(of: "^[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}(-(alpha|beta|rc)\\.[0-9]{1,3})?$", options: .regularExpression) != nil }
}
