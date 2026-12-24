import Testing
import Foundation
import LucidCore
import LucidShared
@testable import LucidReports

// MARK: helpers

private let t0 = Date(timeIntervalSince1970: 1_797_900_000)
private func daily() -> Telemetry.Daily { .init(family: .macbookpro, chip: .m3, cpuP: 8, cpuE: 4, gpuCores: 10, battery: true, helper: .running, motion: .full, picture: .neuralCosmos, appearance: .system) }
private func entry(_ c: LucidLog.Code = .shaderCompileFailed, _ l: LucidLog.Level = .error) -> LucidLog.Entry { .init(subsystem: .cosmos, category: c.category, code: c, level: l) }

private final class Clock: @unchecked Sendable { var now = t0; func get() -> Date { now } }

private func engine(usage: ReportConsent = .on, reports: ReportConsent = .on, relay: String? = "https://relay.test.invalid", sending: Bool = true, recording: Bool = true,
                    transport: FakeTransport = FakeTransport(), clock: Clock = Clock(), dir: URL = tempDir(), defaults: UserDefaults = suite()) -> (TelemetryEngine, TelemetryStore, TelemetrySettings, Clock) {
    let s = TelemetrySettings(defaults: defaults)
    s.usageConsent = usage
    ReportsSettings(defaults: defaults).consent = reports
    if let relay { defaults.set(relay, forKey: ReportsSettings.relayURLKey) }
    let store = TelemetryStore(dir: dir)
    let e = TelemetryEngine(store: store, settings: s, transport: transport, sendingBuild: sending, recording: recording, context: { ctx }, clock: { clock.get() })
    return (e, store, s, clock)
}

// MARK: schema, both sides

@Suite struct TelemetrySchemaTests {
    /// The word lists in Swift and in relay/src/events.ts must be the same set.
    @Test func enumsMatchTheRelay() throws {
        let src = try String(contentsOf: repoRoot.appendingPathComponent("relay/src/events.ts"), encoding: .utf8)
        func list(_ name: String) -> Set<String> {
            let r = src.range(of: "export const \(name) = \\[([^\\]]*)\\] as const;", options: .regularExpression)!
            return Set(src[r].split(separator: "\"").enumerated().filter { $0.offset % 2 == 1 }.map { String($0.element) })
        }
        func raw<T: CaseIterable & RawRepresentable>(_: T.Type) -> Set<String> where T.RawValue == String { Set(T.allCases.map(\.rawValue)) }
        #expect(list("FAMILIES") == raw(Telemetry.Family.self))
        #expect(list("CHIPS") == raw(ProblemReport.Chip.self))
        #expect(list("HELPER_STATES") == raw(Telemetry.Helper.self))
        #expect(list("MOTIONS") == raw(Telemetry.Motion.self))
        #expect(list("PICTURES") == raw(Telemetry.Picture.self))
        #expect(list("APPEARANCES") == raw(Telemetry.Appearance.self))
        #expect(list("PAGES") == raw(Telemetry.Page.self))
        #expect(list("FEATURES") == raw(Telemetry.Feature.self))
        #expect(list("PERF_METRICS") == raw(Telemetry.PerfMetric.self))
        #expect(list("SUBSYSTEMS") == raw(LucidLog.Subsystem.self))
        #expect(list("CATEGORIES") == raw(LucidLog.Category.self))
        #expect(list("CODES") == raw(LucidLog.Code.self))
        #expect(list("LEVELS") == raw(LucidLog.Level.self))
        #expect(src.contains("MAX_EVENTS = \(TelemetryValidator.maxEvents)") && src.contains("MAX_PERF_BUCKET = \(TelemetryValidator.maxBucket)") && src.contains("MAX_LOG_COUNT = \(TelemetryValidator.maxLogCount)"))
        #expect(src.contains("MAX_EVENT_BODY_BYTES = 12 * 1024") && TelemetryValidator.maxBodyBytes == 12 * 1024)
    }

    private func batch(_ events: [TelemetryEvent], id: String? = "b1d6e3f2-5c8a-4f0e-9a37-c4d2e8b1a6f5") -> TelemetryBatch {
        TelemetryBatch(installId: id, appVersion: "0.9.0", build: 12, macOS: "26.1", events: events)
    }

    @Test func validBatchesPass() {
        #expect(TelemetryValidator.problem(batch([.daily(daily()), .page(.cpu), .feature(.processQuit)])) == nil)
        #expect(TelemetryValidator.problem(batch([.perf(.launchTime, bucket: 3), .log(entry(), count: 2)], id: nil)) == nil)
    }
    @Test func invalidBatchesFail() {
        #expect(TelemetryValidator.problem(batch([.page(.cpu), .perf(.launchTime, bucket: 1)])) == "mixed identified and anonymous events")
        #expect(TelemetryValidator.problem(batch([.page(.cpu)], id: nil)) == "installId")
        #expect(TelemetryValidator.problem(batch([.perf(.launchTime, bucket: 1)])) == "installId must be absent")
        #expect(TelemetryValidator.problem(batch([.perf(.launchTime, bucket: 10)], id: nil)) == "perf")
        #expect(TelemetryValidator.problem(batch([.log(entry(), count: 0)], id: nil)) == "log")
        #expect(TelemetryValidator.problem(batch([])) == "events")
        var b = batch([.page(.cpu)]); b.macOS = "26.1.2"; #expect(TelemetryValidator.problem(b) == "macOS")
        b = batch([.page(.cpu)]); b.appVersion = "x; drop"; #expect(TelemetryValidator.problem(b) == "appVersion")
    }

    /// Every string anywhere in a payload is one of the fixed words, an event type, the install id, a version or the macOS number. Nothing else can get in.
    @Test func payloadHoldsNoStringOutsideTheAllowedWords() throws {
        func words<T: CaseIterable & RawRepresentable>(_: T.Type) -> Set<String> where T.RawValue == String { Set(T.allCases.map(\.rawValue)) }
        var allowed: Set<String> = ["daily", "page", "feature", "perf", "log"]
        allowed.formUnion(words(Telemetry.Family.self)); allowed.formUnion(words(ProblemReport.Chip.self)); allowed.formUnion(words(Telemetry.Helper.self))
        allowed.formUnion(words(Telemetry.Motion.self)); allowed.formUnion(words(Telemetry.Picture.self)); allowed.formUnion(words(Telemetry.Appearance.self))
        allowed.formUnion(words(Telemetry.Page.self)); allowed.formUnion(words(Telemetry.Feature.self)); allowed.formUnion(words(Telemetry.PerfMetric.self))
        allowed.formUnion(words(LucidLog.Subsystem.self)); allowed.formUnion(words(LucidLog.Category.self)); allowed.formUnion(words(LucidLog.Code.self)); allowed.formUnion(words(LucidLog.Level.self))
        let id = "b1d6e3f2-5c8a-4f0e-9a37-c4d2e8b1a6f5"
        var events: [TelemetryEvent] = [.daily(daily())] + Telemetry.Page.allCases.map { .page($0) } + Telemetry.Feature.allCases.map { .feature($0) }
        let anon: [TelemetryEvent] = Telemetry.PerfMetric.allCases.map { .perf($0, bucket: 9) } + LucidLog.Code.allCases.map { .log(entry($0), count: 5) }
        events += anon
        let batches = TelemetryEngine.batches(from: events, id: id, machine: ctx)
        var strings: [String] = []
        func walk(_ x: Any) {
            if let s = x as? String { strings.append(s) }
            else if let d = x as? [String: Any] { for (k, v) in d { strings.append(k); walk(v) } }
            else if let a = x as? [Any] { a.forEach(walk) }
        }
        for b in batches { walk(try JSONSerialization.jsonObject(with: b.body())) }
        let keys: Set<String> = ["v", "installId", "appVersion", "build", "macOS", "events", "t", "family", "chip", "cpuP", "cpuE", "gpuCores", "battery", "helper", "motion", "picture", "appearance", "page", "feature", "metric", "bucket", "subsystem", "category", "code", "level", "count"]
        for s in strings where !keys.contains(s) && !allowed.contains(s) {
            #expect(s == id || s == "0.9.0" || s == "26.1", "unexpected string in payload: \(s)")
        }
        #expect(batches.allSatisfy { TelemetryValidator.problem($0) == nil })
        #expect(batches.filter { $0.installId != nil }.allSatisfy { $0.events.allSatisfy(\.isIdentified) })
        #expect(batches.filter { $0.installId == nil }.allSatisfy { $0.events.allSatisfy { !$0.isIdentified } })
    }

    @Test func eventsRoundTripThroughJSON() throws {
        let evs: [TelemetryEvent] = [.daily(daily()), .page(.gpu), .feature(.speedTestRun), .perf(.memoryPeak, bucket: 4), .log(entry(.helperXPCError, .warning), count: 7)]
        let d = try JSONEncoder().encode(evs)
        #expect(try JSONDecoder().decode([TelemetryEvent].self, from: d) == evs)
    }
    @Test func modelFamilies() {
        #expect(Telemetry.family(ofModel: "MacBookPro18,3") == .macbookpro && Telemetry.family(ofModel: "Mac14,13") == .macstudio && Telemetry.family(ofModel: "Mac14,3") == .macmini)
        #expect(Telemetry.family(ofModel: "Mac17,7", hasBattery: true, fanCount: 2) == .macbookpro)
        #expect(Telemetry.family(ofModel: "Mac15,12", hasBattery: true, fanCount: 0) == .macbookair)
        #expect(Telemetry.family(ofModel: "Mac16,99", hasBattery: false, fanCount: 1) == .other)
        #expect(Telemetry.family(ofModel: "VirtualMac2,1") == .vm && Telemetry.family(ofModel: nil) == .other && Telemetry.majorMinor("26.1.2") == "26.1")
    }
    @Test func buckets() {
        #expect(TelemetryBuckets.bucket(0, edges: TelemetryBuckets.launchMs) == 0 && TelemetryBuckets.bucket(1200, edges: TelemetryBuckets.launchMs) == 3)
        #expect(TelemetryBuckets.bucket(1e9, edges: TelemetryBuckets.launchMs) == 9)
    }
}

// MARK: caps and queue

@Suite struct TelemetryCapsTests {
    @Test func oneDailyPingAndDedupedPagesAndFeatures() {
        let (e, store, _, _) = engine()
        for _ in 0..<5 { e.recordDaily(helper: .running, motion: .full, picture: .neuralCosmos, appearance: .system); e.page(.cpu); e.feature(.processQuit) }
        #expect(store.queued().count == 3)
        e.page(.gpu); #expect(store.queued().count == 4)
    }
    @Test func nextDayAllowsAgain() {
        let (e, store, _, c) = engine()
        e.page(.cpu); e.page(.cpu)
        c.now = t0.addingTimeInterval(86_400 + 60); e.page(.cpu)
        #expect(store.queued().count == 2)
    }
    @Test func logRowsCappedAt30AndCountsAccumulate() {
        let (e, store, _, _) = engine()
        for _ in 0..<5 { e.recordLog(entry(.shaderCompileFailed)) }   // one row, count 5
        // 30 distinct rows possible: 8 codes x 3 levels x 8 subsystems; push far more than 30
        var made = 0
        outer: for sub in LucidLog.Subsystem.allCases { for code in LucidLog.Code.allCases { for lvl in LucidLog.Level.allCases {
            e.recordLog(.init(subsystem: sub, category: code.category, code: code, level: lvl)); made += 1; if made > 100 { break outer }
        } } }
        store.materializeLogs(now: t0)
        let logs = store.queued().compactMap { q -> Int? in if case .log(_, let n) = q.event { return n }; return nil }
        #expect(logs.count == TelemetryStore.maxLogRowsPerDay)
        #expect(store.queued().count <= TelemetryStore.maxPerDay)
        #expect(logs.max()! >= 5)
    }
    @Test func hundredEventsADayAtMost() {
        let store = TelemetryStore(dir: tempDir())
        var stored = 0
        for i in 0..<300 {
            // distinct log rows are limited to 30; use perf/page/feature and log together
            if store.enqueue(.perf(.launchTime, bucket: i % 10), now: t0) { stored += 1 }
        }
        #expect(stored == 3)   // at most one per metric a day
        let s = TelemetryStore(dir: tempDir())
        var n = 0
        for p in Telemetry.Page.allCases { if s.enqueue(.page(p), now: t0) { n += 1 } }
        for f in Telemetry.Feature.allCases { if s.enqueue(.feature(f), now: t0) { n += 1 } }
        #expect(n == Telemetry.Page.allCases.count + Telemetry.Feature.allCases.count && n <= TelemetryStore.maxPerDay)
    }
    @Test func dropsEventsOlderThanSevenDays() {
        let (e, store, _, c) = engine()
        e.page(.cpu)
        c.now = t0.addingTimeInterval(8 * 86_400)
        store.prune(now: c.now, usage: true, reports: true)
        #expect(store.queued().isEmpty)
    }
    @Test func turningASwitchOffDropsItsQueuedEvents() {
        let (e, store, s, _) = engine()
        e.page(.cpu); e.recordLog(entry()); store.materializeLogs(now: t0)
        #expect(store.queued().count == 2)
        s.usageEnabled = false
        store.prune(now: t0, usage: s.usageEnabled, reports: s.problemReportsEnabled)
        #expect(store.queued().count == 1)
    }
    @Test func nothingIsRecordedWhileASwitchIsOffOrUndecided() {
        let (e, store, _, _) = engine(usage: .undecided, reports: .off)
        e.page(.cpu); e.feature(.processQuit); e.recordLog(entry()); store.materializeLogs(now: t0)
        #expect(store.queued().isEmpty && store.state().pendingLogs.isEmpty)
    }
    @Test func nothingIsRecordedInDiagnostics() {
        let (e, store, _, _) = engine(recording: false)
        e.page(.cpu); e.recordDaily(helper: .running, motion: .full, picture: .neuralCosmos, appearance: .system); e.recordLog(entry())
        e.recordPerf(launchMs: 500, frameDropPercent: nil, memoryMB: 100, sampleRate: 1)
        #expect(store.queued().isEmpty)
    }
    @Test func perfIsSampledAndOncePerDay() {
        let (e, store, _, _) = engine()
        e.recordPerf(launchMs: 900, frameDropPercent: 3, memoryMB: 250, sampleRate: 0.5, random: { 0.9 })
        #expect(store.queued().isEmpty)
        e.recordPerf(launchMs: 900, frameDropPercent: 3, memoryMB: 250, sampleRate: 0.5, random: { 0.1 })
        e.recordPerf(launchMs: 900, frameDropPercent: 3, memoryMB: 250, sampleRate: 0.5, random: { 0.1 })
        #expect(store.queued().count == 3)
    }
}

// MARK: sending: gates, batching, backoff, 410

@Suite struct TelemetrySendTests {
    @Test func placeholderRelaySendsNothing() async {
        let t = FakeTransport()
        let (e, _, _, _) = engine(relay: nil, transport: t)   // default relay = placeholder
        e.page(.cpu)
        #expect(await e.flush() == .notAllowed("relay not set up"))
        #expect(t.bodies.isEmpty)
    }
    @Test func developmentAndDiagnosticsBuildsSendNothing() async {
        let t = FakeTransport()
        let (e, _, _, _) = engine(sending: false, transport: t)
        e.page(.cpu)
        #expect(await e.flush() == .notAllowed("development build"))
        let (d, _, _, _) = engine(sending: false, recording: false, transport: t)
        d.page(.cpu)
        #expect(await d.flush() == .notAllowed("development build"))
        #expect(t.bodies.isEmpty)
    }
    @Test func nothingBeforeAnAnswerOrWhenBothOff() async {
        let t = FakeTransport()
        let (a, sa, _, _) = engine(usage: .undecided, reports: .undecided, transport: t)
        sa.enqueue(.page(.cpu), now: t0)
        #expect(await a.flush() == .notAllowed("no choice made yet"))
        let (b, _, _, _) = engine(usage: .off, reports: .off, transport: t)
        b.page(.cpu)
        #expect(await b.flush() == .notAllowed("statistics are turned off"))
        #expect(t.bodies.isEmpty)
    }
    @Test func sendsIdentifiedAndAnonymousBatchesSeparately() async throws {
        let t = FakeTransport()
        let (e, store, s, _) = engine(transport: t)
        e.recordDaily(helper: .running, motion: .calm, picture: .processCloud, appearance: .dark); e.page(.cpu); e.feature(.processQuit)
        e.recordPerf(launchMs: 800, frameDropPercent: nil, memoryMB: 200, sampleRate: 1)
        e.recordLog(entry())
        #expect(await e.flush() == .sent(6))
        #expect(t.bodies.count == 2)
        let bs = try t.bodies.map { try JSONDecoder().decode(TelemetryBatch.self, from: $0) }
        #expect(bs[0].installId == s.installID() && bs[0].events.count == 3 && bs[0].macOS == "26.1" && bs[0].appVersion == "0.9.0")
        #expect(bs[1].installId == nil && bs[1].events.count == 3)
        #expect(store.queued().isEmpty && store.lastSentJSON() != nil)
        #expect(await e.flush() == .nothingToSend)
    }
    @Test func logsAreSentOnlyWhileProblemReportsAreOn() async {
        let t = FakeTransport()
        let (e, store, _, _) = engine(reports: .off, transport: t)
        store.countLog(entry(), now: t0)   // as if counted before the switch was turned off
        e.page(.cpu)
        _ = await e.flush()
        #expect(t.bodies.count == 1 && !String(decoding: t.bodies[0], as: UTF8.self).contains("shaderCompileFailed"))
    }
    @Test func backoffDoublesAndCapsThenRecovers() async {
        let t = FakeTransport([.status(503)])
        let (e, store, _, c) = engine(transport: t)
        e.page(.cpu)
        #expect(await e.flush() == .retryLater)
        #expect(store.state().nextAttempt == t0.timeIntervalSince1970 + 60)
        #expect(await e.flush() == .waiting && t.bodies.count == 1)
        c.now = t0.addingTimeInterval(61)
        #expect(await e.flush() == .retryLater)
        #expect(store.state().nextAttempt == c.now.timeIntervalSince1970 + 120)
        for _ in 0..<12 { c.now = Date(timeIntervalSince1970: store.state().nextAttempt + 1); _ = await e.flush() }
        #expect(store.state().nextAttempt - c.now.timeIntervalSince1970 <= TelemetryEngine.backoffMax)
        t.answers = [.status(202)]
        c.now = Date(timeIntervalSince1970: store.state().nextAttempt + 1)
        #expect(await e.flush() == .sent(1))
        #expect(store.state().failures == 0)
    }
    @Test func status410StopsForever() async {
        let t = FakeTransport([.status(410)])
        let (e, store, _, c) = engine(transport: t)
        e.page(.cpu)
        #expect(await e.flush() == .stopped)
        #expect(store.queued().isEmpty && store.state().stopped)
        e.page(.gpu); c.now = t0.addingTimeInterval(10 * 86_400)
        t.answers = [.status(202)]
        #expect(await e.flush() == .stopped)
        #expect(t.bodies.count == 1)
    }
    @Test func rejectedBatchesAreDroppedNotRetried() async {
        let t = FakeTransport([.status(400)])
        let (e, store, _, _) = engine(transport: t)
        e.page(.cpu)
        _ = await e.flush()
        #expect(store.queued().isEmpty)
    }
    @Test func hugeQueuesAreSplitIntoBatchesOf50() {
        let ev = (0..<120).map { _ in TelemetryEvent.page(.cpu) }
        let b = TelemetryEngine.batches(from: ev, id: "b1d6e3f2-5c8a-4f0e-9a37-c4d2e8b1a6f5", machine: ctx)
        #expect(b.map(\.events.count) == [50, 50, 20])
    }
    @Test func endpointIsEventsUnderTheRelay() {
        let (e, _, _, _) = engine(relay: "https://relay.example.org")
        #expect(e.endpoint()?.absoluteString == "https://relay.example.org/v1/events")
    }
    @Test func previewShowsPendingAndLastSent() async throws {
        let t = FakeTransport()
        let (e, _, _, _) = engine(transport: t)
        e.page(.cpu)
        var j = try #require(JSONSerialization.jsonObject(with: Data(e.previewJSON().utf8)) as? [String: Any])
        #expect((j["pending"] as? [Any])?.count == 1 && j["lastSent"] is NSNull)
        _ = await e.flush()
        j = try #require(JSONSerialization.jsonObject(with: Data(e.previewJSON().utf8)) as? [String: Any])
        #expect((j["pending"] as? [Any])?.isEmpty == true && j["lastSent"] is [String: Any])
    }
    @Test func logSinkCountsOnlyTheCode() {
        let (e, store, _, _) = engine()
        e.attachLog()
        defer { LucidLog.setSink(nil) }
        LucidLog.error(.shaderCompileFailed, in: .cosmos, "failed for /Users/someone/secret.metal")
        store.materializeLogs(now: t0)
        let text = String(decoding: (try? JSONEncoder().encode(store.queued())) ?? Data(), as: UTF8.self)
        #expect(text.contains("shaderCompileFailed") && !text.contains("someone") && !text.contains("/Users"))
    }
}

// MARK: settings and install id

@Suite struct TelemetrySettingsTests {
    @Test func installIDIsStableAcrossLaunchesAndResetsOnRequest() {
        let d = suite()
        let a = TelemetrySettings(defaults: d).installID()
        #expect(UUID(uuidString: a) != nil && a == a.lowercased())
        #expect(TelemetrySettings(defaults: d).installID() == a)   // "next launch"
        let b = TelemetrySettings(defaults: d).resetInstallID()
        #expect(b != a && TelemetrySettings(defaults: d).installID() == b)
    }
    @Test func firstLaunchAnswersBothAndKeepsEarlierAnswers() {
        let d = suite(); let s = TelemetrySettings(defaults: d)
        #expect(s.needsAnswer && !s.usageEnabled && !s.problemReportsEnabled)
        s.answerFirstLaunch(share: true)
        #expect(!s.needsAnswer && s.usageEnabled && s.problemReportsEnabled)
        let d2 = suite(); let s2 = TelemetrySettings(defaults: d2)
        s2.problemReportsEnabled = false      // answered earlier (before usage statistics existed)
        s2.answerFirstLaunch(share: true)
        #expect(s2.usageEnabled && !s2.problemReportsEnabled)
        let d3 = suite(); let s3 = TelemetrySettings(defaults: d3)
        s3.answerFirstLaunch(share: false)
        #expect(!s3.needsAnswer && !s3.usageEnabled && !s3.problemReportsEnabled)
    }
    @Test func switchesPostAChangeNotification() async {
        let s = TelemetrySettings(defaults: suite())
        let box = Counter()
        let token = NotificationCenter.default.addObserver(forName: TelemetrySettings.didChange, object: nil, queue: nil) { _ in box.bump() }
        defer { NotificationCenter.default.removeObserver(token) }
        s.usageEnabled = true; s.problemReportsEnabled = true; s.resetInstallID()
        #expect(box.n >= 3)
    }
}
private final class Counter: @unchecked Sendable { private let l = NSLock(); private var _n = 0; var n: Int { l.lock(); defer { l.unlock() }; return _n }; func bump() { l.lock(); _n += 1; l.unlock() } }

// MARK: crash prompt

@Suite struct CrashPromptTests {
    private func finding(frames: Int = 5, sig: String = String(repeating: "ab", count: 16)) -> CrashFinding {
        CrashFinding(signature: sig, frames: (0..<frames).map { .init(imageUUID: uuidA, offset: 4096 * ($0 + 1)) }, appVersion: "0.9.0", build: 12, timestamp: nowSec, exception: "EXC_BAD_ACCESS/SIGSEGV")
    }
    private func caps() -> Capabilities { var c = Capabilities.current(profile: nil); c.modelIdentifier = "Mac16,1"; c.chip = "Apple M4 Pro"; c.macOS = "26.2.0"; return c }
    private func query(_ u: URL) -> [String: String] { Dictionary(uniqueKeysWithValues: URLComponents(url: u, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") }) }

    @Test func urlUsesTheCrashTemplateAndItsFieldIds() throws {
        let u = IssueLink.crashURL(for: finding(), capabilities: caps(), version: "0.9.0", build: "12")
        let q = query(u)
        #expect(u.absoluteString.hasPrefix("https://github.com/bentzi259/lucid-activity-monitor/issues/new?"))
        #expect(q["template"] == "crash.yml" && q["version"] == "0.9.0 (12)" && q["macos"] == "26.2.0" && q["model"] == "Mac16,1, Apple M4 Pro")
        #expect(q["title"]!.hasPrefix("Crash: abababab"))
        #expect(q["log"]!.contains("Crash signature: ") && q["log"]!.contains("EXC_BAD_ACCESS/SIGSEGV") && q["log"]!.contains("\(uuidA) +4096"))
        let form = try String(contentsOf: repoRoot.appendingPathComponent(".github/ISSUE_TEMPLATE/crash.yml"), encoding: .utf8)
        for k in ["version", "macos", "model", "log"] { #expect(form.contains("id: \(k)\n")) }
        #expect(Set(q.keys).isSubset(of: ["template", "title", "version", "macos", "model", "log"]))
        #expect(!u.absoluteString.contains("/Users/") && !u.absoluteString.contains(NSHomeDirectory()))
    }
    @Test func lengthCapHoldsAndKeepsTheTopFrames() {
        let u = IssueLink.crashURL(for: finding(frames: 400), capabilities: caps(), version: "0.9.0", build: "12")
        #expect(u.absoluteString.count <= IssueLink.maxCrashURLLength)
        #expect(query(u)["log"]!.contains("+4096"))
    }
    @Test func theExceptionLineOnlyKeepsTheFixedShape() {
        #expect(CrashFinding.cleanException("EXC_CRASH/SIGABRT") == "EXC_CRASH/SIGABRT")
        #expect(CrashFinding.cleanException("my name is /Users/bob") == "")
    }
    @Test func askedOncePerSignature() {
        let d = suite(); let f = finding(); let g = finding(sig: String(repeating: "cd", count: 16))
        #expect(CrashPrompt.pick([f], defaults: d, diagnostics: false) == f)
        CrashPrompt.markShown(f, defaults: d)
        #expect(CrashPrompt.pick([f], defaults: d, diagnostics: false) == nil)
        #expect(CrashPrompt.pick([f, g], defaults: d, diagnostics: false) == g)
    }
    @Test func neverInDiagnostics() { #expect(CrashPrompt.pick([finding()], defaults: suite(), diagnostics: true) == nil) }
    @Test func engineReportsNewCrashesOnceFromTheFiles() async throws {
        let dir = tempDir(); let crashDir = tempDir()
        let ips = fakeIPS()
        try ips.write(to: crashDir.appendingPathComponent("Lucid-2026-12-01-120000.ips"))
        let eng = ReportsEngine(settings: ReportsSettings(defaults: suite()), queue: ReportQueue(dir: dir), transport: FakeTransport(), sendingBuild: false, crashDir: crashDir, context: { ctx }, clock: { Date() })
        #expect(await eng.scanCrashes() == 1)
        let found = await eng.takeCrashFindings()
        #expect(found.count == 1 && found[0].signature.count == 32 && !found[0].frames.isEmpty)
        #expect(await eng.takeCrashFindings().isEmpty)
    }
}
