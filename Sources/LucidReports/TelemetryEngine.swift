import Foundation
import LucidCore
import LucidShared

/// Records usage events and error counts, and sends them in batches. Everything that can leave the Mac goes through `flush`, which refuses
/// before an answer, when a switch is off, for the placeholder relay, in dev/diagnostics builds, and after the relay said 410.
public final class TelemetryEngine: @unchecked Sendable {
    public static let backoffBase: Double = 60
    public static let backoffMax: Double = 6 * 3600
    public static let batchSize = 50
    public static let maxRequestsPerFlush = 6

    public let store: TelemetryStore
    public let settings: TelemetrySettings
    public let reports: ReportsSettings
    private let transport: ReportTransport
    private let context: @Sendable () -> MachineContext
    private let sendingBuild: Bool
    /// False in diagnostics / test runs: nothing is recorded at all.
    public let recording: Bool
    private let clock: @Sendable () -> Date
    private let flushLock = NSLock()
    private var flushing = false
    private func beginFlush() -> Bool { flushLock.lock(); defer { flushLock.unlock() }; if flushing { return false }; flushing = true; return true }
    private func endFlush() { flushLock.lock(); flushing = false; flushLock.unlock() }

    public init(store: TelemetryStore = TelemetryStore(), settings: TelemetrySettings = .current, reports: ReportsSettings? = nil,
                transport: ReportTransport = URLSessionTransport(userAgent: "Lucid"), sendingBuild: Bool = ReportsSettings.isSendingBuild(),
                recording: Bool = !Diagnostics.enabled || ReportsSettings.localRelayOverride() != nil, context: @escaping @Sendable () -> MachineContext = { MachineContext.current() },
                clock: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store; self.settings = settings; self.reports = reports ?? ReportsSettings(defaults: settings.defaults); self.transport = transport
        self.sendingBuild = sendingBuild; self.recording = recording; self.context = context; self.clock = clock
    }

    // MARK: recording (cheap, any thread)
    private var usageOn: Bool { settings.usageEnabled }
    private var reportsOn: Bool { settings.problemReportsEnabled }

    /// Starts counting `LucidLog` entries (levels warning and above, as the log carries only those).
    public func attachLog() {
        guard recording else { return }
        LucidLog.setSink { [weak self] e in self?.recordLog(e) }
    }
    public func recordLog(_ e: LucidLog.Entry) {
        guard recording, reportsOn else { return }
        store.countLog(e, now: clock())
    }
    public func record(_ event: TelemetryEvent) {
        guard recording else { return }
        guard event.isUsage ? usageOn : reportsOn else { return }
        store.enqueue(event, now: clock())
    }
    public func page(_ p: Telemetry.Page) { record(.page(p)) }
    public func feature(_ f: Telemetry.Feature) { record(.feature(f)) }
    /// Once a day: describes this Mac and the settings. Safe to call at every launch.
    public func recordDaily(helper: Telemetry.Helper, motion: Telemetry.Motion, picture: Telemetry.Picture, appearance: Telemetry.Appearance) {
        record(.daily(dailyDescription(helper: helper, motion: motion, picture: picture, appearance: appearance)))
    }
    public func dailyDescription(helper: Telemetry.Helper, motion: Telemetry.Motion, picture: Telemetry.Picture, appearance: Telemetry.Appearance) -> Telemetry.Daily {
        let c = context()
        return .init(family: Telemetry.family(ofModel: c.model, hasBattery: c.hasBattery, fanCount: c.fanCount), chip: c.chip, cpuP: c.cpuP, cpuE: c.cpuE, gpuCores: c.gpuCores, battery: c.hasBattery,
                     helper: helper, motion: motion, picture: picture, appearance: appearance)
    }
    /// At most once a day, and only on a random share of days (`sampleRate`), so the volume stays small.
    public func recordPerf(launchMs: Double?, frameDropPercent: Double?, memoryMB: Double?, sampleRate: Double = 0.5, random: () -> Double = { Double.random(in: 0..<1) }) {
        guard recording, usageOn, store.state().perfToday == 0, random() < sampleRate else { return }
        let items: [(Telemetry.PerfMetric, Double?, [Double])] = [(.launchTime, launchMs, TelemetryBuckets.launchMs), (.frameDrop, frameDropPercent, TelemetryBuckets.frameDropPercent), (.memoryPeak, memoryMB, TelemetryBuckets.memoryMB)]
        for (m, v, edges) in items { if let v { store.enqueue(.perf(m, bucket: TelemetryBuckets.bucket(v, edges: edges)), now: clock()) } }
    }

    // MARK: sending
    public func endpoint() -> URL? { reports.endpoint.map { $0.deletingLastPathComponent().appendingPathComponent("events") } }

    /// Why nothing may be sent right now, nil when sending is allowed.
    public func blocker() -> String? {
        guard sendingBuild else { return "development build" }
        guard usageOn || reportsOn else { return settings.needsAnswer ? "no choice made yet" : "statistics are turned off" }
        guard !reports.isPlaceholderRelay, endpoint() != nil else { return "relay not set up" }
        if store.state().stopped { return "relay switched off" }
        return nil
    }

    /// The requests that would be sent for what is queued now (identified events with the install id first, then anonymous ones).
    public func pendingBatches(now: Date = Date()) -> [TelemetryBatch] {
        let usage = usageOn, rep = reportsOn
        let q = store.queued().filter { now.timeIntervalSince1970 - TimeInterval($0.ts) <= TelemetryStore.maxAge && ($0.event.isUsage ? usage : rep) }
        return Self.batches(from: q.map(\.event), id: settings.installID(), machine: context())
    }
    static func batches(from events: [TelemetryEvent], id: String, machine c: MachineContext) -> [TelemetryBatch] {
        var out: [TelemetryBatch] = []
        let ver = c.appVersion, mac = Telemetry.majorMinor(c.macOS)
        for identified in [true, false] {
            let list = events.filter { $0.isIdentified == identified }
            for start in stride(from: 0, to: list.count, by: batchSize) {
                out.append(TelemetryBatch(installId: identified ? id : nil, appVersion: ver, build: c.build, macOS: mac, events: Array(list[start..<min(list.count, start + batchSize)])))
            }
        }
        return out
    }

    public enum Outcome: Equatable, Sendable { case notAllowed(String), nothingToSend, waiting, sent(Int), retryLater, stopped }

    @discardableResult
    public func flush() async -> Outcome {
        guard recording || sendingBuild else { return .notAllowed("development build") }
        guard beginFlush() else { return .waiting }
        defer { endFlush() }
        let now = clock()
        store.prune(now: now, usage: usageOn, reports: reportsOn)
        if reportsOn { store.materializeLogs(now: now) }
        if let b = blocker() { return store.state().stopped && sendingBuild ? .stopped : .notAllowed(b) }
        var st = store.state()
        if now.timeIntervalSince1970 < st.nextAttempt { return .waiting }
        let usage = usageOn, rep = reportsOn
        var sentCount = 0
        for _ in 0..<Self.maxRequestsPerFlush {
            let q = store.queued().filter { $0.event.isUsage ? usage : rep }
            guard !q.isEmpty, let url = endpoint() else { break }
            // The next request: the identified events first.
            let identified = q.contains { $0.event.isIdentified }
            let chunk = Array(q.filter { $0.event.isIdentified == identified }.prefix(Self.batchSize))
            let batch = Self.batches(from: chunk.map(\.event), id: settings.installID(), machine: context())[0]
            if TelemetryValidator.problem(batch) != nil { store.remove(chunk); continue }   // could never be accepted
            switch await transport.post(batch.body(), to: url) {
            case .status(let c) where (200..<300).contains(c):
                store.remove(chunk); store.saveLastSent(batch.json(pretty: true)); sentCount += chunk.count
                store.update { $0.failures = 0; $0.nextAttempt = 0 }
            case .status(410):
                store.update { $0.stopped = true }; store.clearQueue(); return .stopped
            case .status(let c) where [400, 413, 422].contains(c):
                store.remove(chunk)
            default:   // 429, 5xx, other codes, no network
                st = store.state()
                let n = st.failures + 1
                store.update { $0.failures = n; $0.nextAttempt = now.timeIntervalSince1970 + min(Self.backoffMax, Self.backoffBase * pow(2, Double(n - 1))) }
                LucidLog.warning(.telemetrySendFailed, in: .telemetry, "failure \(n)")
                return .retryLater
            }
        }
        return sentCount > 0 ? .sent(sentCount) : .nothingToSend
    }

    // MARK: "Show what is sent"
    /// The exact JSON: what waits to be sent (every request body) and the last request that was sent. Strings from fixed words only.
    public func previewJSON() -> String {
        let pending = pendingBatches().compactMap { b in (try? JSONSerialization.jsonObject(with: Data(b.json().utf8))) }
        let last = store.lastSentJSON().flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) }
        let obj: [String: Any] = ["pending": pending, "lastSent": last ?? NSNull(), "installId": settings.installID()]
        let d = (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        return String(decoding: d, as: UTF8.self)
    }

    /// For the first-launch box: a real request body built from this Mac, with the install id shown as it would be sent.
    public func exampleJSON(helper: Telemetry.Helper = .running, motion: Telemetry.Motion = .full, picture: Telemetry.Picture = .neuralCosmos, appearance: Telemetry.Appearance = .system) -> String {
        let c = context()
        let ev: [TelemetryEvent] = [.daily(dailyDescription(helper: helper, motion: motion, picture: picture, appearance: appearance)), .page(.overview), .feature(.settingsOpened)]
        return TelemetryBatch(installId: settings.installID(), appVersion: c.appVersion, build: c.build, macOS: Telemetry.majorMinor(c.macOS), events: ev).json(pretty: true)
    }
}

/// `TelemetryPreview.currentPayloadJSON()` for Settings > Privacy > "Show what is sent": the exact JSON that is queued or was last sent.
public enum TelemetryPreview {
    public static func currentPayloadJSON() -> String {
        TelemetryEngine(store: TelemetryStore(), settings: .current, recording: false).previewJSON()
    }
}

