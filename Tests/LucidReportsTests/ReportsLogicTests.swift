import Testing
import Foundation
import LucidCore
@testable import LucidReports

// MARK: helpers

func tempDir() -> URL {
    let u = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lucid-reports-test-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}
func suite() -> UserDefaults { let n = "lucid-test-\(UUID().uuidString)"; let d = UserDefaults(suiteName: n)!; d.removePersistentDomain(forName: n); return d }

let uuidA = "6F2C0A1B-7D3E-4C55-9B1A-2E8F4D6A3C70"
let ctx = MachineContext(appVersion: "0.9.0", build: 12, macOS: "26.1", model: "Mac15,6", chip: .m3, cpuP: 8, cpuE: 4, gpuCores: 10, hasBattery: true, fanCount: 0, missingSensors: [.fans])
func report(_ kind: ProblemReport.Kind = .watchdog, sig: String = "a", ts: Int, install: String = "b1d6e3f2-5c8a-4f0e-9a37-c4d2e8b1a6f5") -> ProblemReport {
    ctx.report(kind: kind, signature: ReportSignature.make(kind: kind, frames: [], seed: sig), installId: install, timestamp: ts)
}

final class FakeTransport: ReportTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _bodies: [Data] = []
    var answers: [TransportResult]
    init(_ answers: [TransportResult] = [.status(200)]) { self.answers = answers }
    var bodies: [Data] { lock.lock(); defer { lock.unlock() }; return _bodies }
    func post(_ body: Data, to url: URL) async -> TransportResult { record(body) }
    private func record(_ body: Data) -> TransportResult {
        lock.lock(); defer { lock.unlock() }
        _bodies.append(body); return answers.count > 1 ? answers.removeFirst() : answers[0]
    }
}

func sender(consent: ReportConsent, relay: String? = "https://relay.test.invalid", sending: Bool = true, transport: FakeTransport, dir: URL) -> (ReportSender, ReportQueue, ReportsSettings) {
    let s = ReportsSettings(defaults: suite())
    s.consent = consent
    if let relay { s.defaults.set(relay, forKey: ReportsSettings.relayURLKey) }
    let q = ReportQueue(dir: dir)
    return (ReportSender(settings: s, queue: q, transport: transport, sendingBuild: sending), q, s)
}

let now = Date(timeIntervalSince1970: 1_797_900_000)
let nowSec = 1_797_900_000

// MARK: consent gating, placeholder, dev builds

@Suite struct SendGateTests {
    @Test func nothingSentBeforeChoice() async {
        let t = FakeTransport(); let dir = tempDir()
        let (s, q, _) = sender(consent: .undecided, transport: t, dir: dir)
        q.enqueue(report(ts: nowSec), now: now)
        #expect(await s.sendNext(now: now) == .notAllowed("no choice made yet"))
        #expect(t.bodies.isEmpty)
        #expect(q.items().count == 1)   // kept locally
    }
    @Test func nothingSentWhenOff() async {
        let t = FakeTransport(); let dir = tempDir()
        let (s, q, _) = sender(consent: .off, transport: t, dir: dir)
        q.enqueue(report(ts: nowSec), now: now)
        #expect(await s.sendNext(now: now) == .notAllowed("reports are turned off"))
        #expect(t.bodies.isEmpty)
    }
    @Test func placeholderRelayNeverSends() async {
        let t = FakeTransport(); let dir = tempDir()
        let (s, q, st) = sender(consent: .on, relay: ReportsSettings.placeholderRelay, transport: t, dir: dir)
        #expect(st.isPlaceholderRelay)
        #expect(ReportsSettings.defaultRelay == "https://lucid-relay.bentzi259.workers.dev")
        q.enqueue(report(ts: nowSec), now: now)
        #expect(await s.sendNext(now: now) == .notAllowed("relay not set up"))
        #expect(t.bodies.isEmpty)
    }
    @Test func badOverrideFallsBackToTheBuiltInRelay() {
        let st = ReportsSettings(defaults: suite())
        st.defaults.set("http://insecure.example", forKey: ReportsSettings.relayURLKey)   // not https: ignored
        #expect(st.relayBase == ReportsSettings.defaultRelay && !st.isPlaceholderRelay)
    }
    @Test func devBuildNeverSends() async {
        let t = FakeTransport(); let dir = tempDir()
        let (s, q, _) = sender(consent: .on, sending: false, transport: t, dir: dir)
        q.enqueue(report(ts: nowSec), now: now)
        #expect(await s.sendNext(now: now) == .notAllowed("development build"))
        #expect(t.bodies.isEmpty)
    }
    @Test func sendingBuildRule() {
        #expect(ReportsSettings.isSendingBuild(diagnostics: false, debugBuild: false, bundlePath: "/Applications/Lucid.app"))
        #expect(!ReportsSettings.isSendingBuild(diagnostics: true, debugBuild: false, bundlePath: "/Applications/Lucid.app"))
        #expect(!ReportsSettings.isSendingBuild(diagnostics: false, debugBuild: true, bundlePath: "/Applications/Lucid.app"))
        #expect(!ReportsSettings.isSendingBuild(diagnostics: false, debugBuild: false, bundlePath: "/Users/x/Lucid/builds.noindex/build/Lucid.app"))
    }
    @Test func consentIsOneBoolUnderDocumentedKey() {
        let s = ReportsSettings(defaults: suite())
        #expect(ReportsSettings.enabledKey == "ReportsEnabled")
        #expect(s.consent == .undecided)
        s.consent = .on;  #expect(s.defaults.bool(forKey: "ReportsEnabled"))
        s.consent = .off; #expect(s.defaults.object(forKey: "ReportsEnabled") as? Bool == false)
        s.consent = .undecided; #expect(s.defaults.object(forKey: "ReportsEnabled") == nil)
    }
    @Test func installIdIsRandomStableAndAUUID() {
        let s = ReportsSettings(defaults: suite()), s2 = ReportsSettings(defaults: suite())
        #expect(s.installID() == s.installID())
        #expect(s.installID() != s2.installID())
        #expect(UUID(uuidString: s.installID()) != nil)
    }
}

// MARK: sending policy

@Suite struct SenderPolicyTests {
    @Test func sendsOneReportAndRemovesIt() async {
        let t = FakeTransport([.status(200)]); let dir = tempDir()
        let (s, q, _) = sender(consent: .on, transport: t, dir: dir)
        q.enqueue(report(ts: nowSec), now: now)
        #expect(await s.sendNext(now: now) == .sent)
        #expect(t.bodies.count == 1)
        #expect(q.items().isEmpty)
        #expect(await s.sendNext(now: now) == .nothingToSend)
    }
    @Test func atMostThreePerDay() async {
        let t = FakeTransport([.status(200)]); let dir = tempDir()
        let (s, q, _) = sender(consent: .on, transport: t, dir: dir)
        for i in 0..<5 { q.enqueue(report(sig: "s\(i)", ts: nowSec - i), now: now) }
        var outcomes: [ReportSender.Outcome] = []
        for _ in 0..<5 { outcomes.append(await s.sendNext(now: now)) }
        #expect(outcomes.filter { $0 == .sent }.count == 3)
        #expect(outcomes.contains(.dailyLimit))
        #expect(q.items().count == 2)
        // next UTC day: allowed again
        #expect(await s.sendNext(now: now.addingTimeInterval(86_400)) != .dailyLimit)
    }
    @Test func stopsForeverOn410() async {
        let t = FakeTransport([.status(410)]); let dir = tempDir()
        let (s, q, _) = sender(consent: .on, transport: t, dir: dir)
        q.enqueue(report(sig: "x", ts: nowSec), now: now)
        q.enqueue(report(sig: "y", ts: nowSec), now: now)
        #expect(await s.sendNext(now: now) == .stopped)
        #expect(s.loadState().stopped)
        #expect(q.items().isEmpty)
        q.enqueue(report(sig: "z", ts: nowSec), now: now)
        t.answers = [.status(200)]
        #expect(await s.sendNext(now: now.addingTimeInterval(7 * 86_400)) == .stopped)   // still stopped a week later
        #expect(t.bodies.count == 1)
    }
    @Test func backoffDoublesAndCaps() async {
        let t = FakeTransport([.failure]); let dir = tempDir()
        let (s, q, _) = sender(consent: .on, transport: t, dir: dir)
        q.enqueue(report(ts: nowSec), now: now)
        #expect(await s.sendNext(now: now) == .retryLater)
        #expect(s.loadState().nextAttempt == now.timeIntervalSince1970 + 60)
        #expect(await s.sendNext(now: now.addingTimeInterval(30)) == .waiting)
        #expect(await s.sendNext(now: now.addingTimeInterval(61)) == .retryLater)
        #expect(s.loadState().nextAttempt == now.timeIntervalSince1970 + 61 + 120)
        #expect(q.items().count == 1)   // kept for later
        var st = s.loadState(); st.failures = 30; s.save(st)
        q.clearAll(); q.enqueue(report(sig: "late", ts: nowSec + 1_000_000), now: now.addingTimeInterval(1_000_000))
        #expect(await s.sendNext(now: now.addingTimeInterval(1_000_000)) == .retryLater)
        #expect(s.loadState().nextAttempt - (now.timeIntervalSince1970 + 1_000_000) == ReportSender.backoffMax)
    }
    @Test func serverErrorsAndLimitsRetry() async {
        for code in [429, 500, 503] {
            let t = FakeTransport([.status(code)]); let dir = tempDir()
            let (s, q, _) = sender(consent: .on, transport: t, dir: dir)
            q.enqueue(report(ts: nowSec), now: now)
            #expect(await s.sendNext(now: now) == .retryLater)
            #expect(q.items().count == 1)
        }
    }
    @Test func rejectedReportIsDroppedWithoutBackoff() async {
        let t = FakeTransport([.status(400)]); let dir = tempDir()
        let (s, q, _) = sender(consent: .on, transport: t, dir: dir)
        q.enqueue(report(ts: nowSec), now: now)
        #expect(await s.sendNext(now: now) == .dropped)
        #expect(q.items().isEmpty)
        #expect(s.loadState().failures == 0)
    }
    @Test func tooOldReportIsNeverSent() async {
        let t = FakeTransport(); let dir = tempDir()
        let (s, q, _) = sender(consent: .on, transport: t, dir: dir)
        q.enqueue(report(ts: nowSec - 3 * 86_400), now: now)   // before consent, long ago: the relay would refuse it
        #expect(await s.sendNext(now: now) == .dropped)
        #expect(t.bodies.isEmpty)
    }
    @Test func bodySentIsExactlyTheValidatedReport() async throws {
        let t = FakeTransport(); let dir = tempDir()
        let (s, q, _) = sender(consent: .on, transport: t, dir: dir)
        let r = report(ts: nowSec); q.enqueue(r, now: now)
        _ = await s.sendNext(now: now)
        #expect(try JSONDecoder().decode(ProblemReport.self, from: t.bodies[0]) == r)
        #expect(ReportValidator.problem(r, now: nowSec) == nil)
    }
}

// MARK: queue

@Suite struct QueueTests {
    @Test func capsAtFiftyKeepingNewest() {
        let q = ReportQueue(dir: tempDir())
        for i in 0..<60 { q.enqueue(report(sig: "s\(i)", ts: nowSec - 1000 + i), now: now) }
        let items = q.items()
        #expect(items.count == 50)
        #expect(items.last!.report.timestamp == nowSec - 1000 + 59)
        #expect(items.first!.report.timestamp == nowSec - 1000 + 10)
    }
    @Test func dropsReportsOlderThanThirtyDays() {
        let q = ReportQueue(dir: tempDir())
        q.enqueue(report(sig: "old", ts: nowSec - 31 * 86_400), now: now.addingTimeInterval(-31 * 86_400))
        #expect(q.items().count == 1)
        q.prune(now: now)
        #expect(q.items().isEmpty)
    }
    @Test func sameProblemIsQueuedOncePerDay() {
        let q = ReportQueue(dir: tempDir())
        #expect(q.enqueue(report(sig: "same", ts: nowSec), now: now))
        #expect(!q.enqueue(report(sig: "same", ts: nowSec + 60), now: now))
        #expect(q.enqueue(report(sig: "other", ts: nowSec), now: now))
        #expect(q.enqueue(report(sig: "same", ts: nowSec + 2 * 86_400), now: now.addingTimeInterval(2 * 86_400)))
    }
    @Test func lastReportKeepsExactJSON() {
        let q = ReportQueue(dir: tempDir())
        let r = report(ts: nowSec)
        q.enqueue(r, now: now)
        #expect(q.lastReportJSON() == r.json())
        q.clearAll()
        #expect(q.lastReportJSON() == r.json())   // still there after the queue was emptied
    }
    @Test func corruptFilesAreRemoved() {
        let d = tempDir(); let q = ReportQueue(dir: d)
        try? Data("not json".utf8).write(to: d.appendingPathComponent("r-000000000001-aa.json"))
        #expect(q.items().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: d.appendingPathComponent("r-000000000001-aa.json").path))
    }
}

// MARK: watches, context, signature

@Suite struct WatchTests {
    @Test func sensorFailureAfterThresholdOnceOnly() {
        var w = SensorWatch(expected: [.fans, .battery], failAfter: 3)
        do { let r = w.observe(present: [.fans, .battery]); #expect(r.isEmpty) }
        do { let r = w.observe(present: [.battery]); #expect(r.isEmpty) }
        do { let r = w.observe(present: [.battery]); #expect(r.isEmpty) }
        do { let r = w.observe(present: [.battery]); #expect(r == [.fans]) }
        do { let r = w.observe(present: [.battery]); #expect(r.isEmpty) }   // once per launch
    }
    @Test func aBlipResetsTheCount() {
        var w = SensorWatch(expected: [.fans], failAfter: 3)
        _ = w.observe(present: []); _ = w.observe(present: [])
        _ = w.observe(present: [.fans])
        do { let r = w.observe(present: []); #expect(r.isEmpty) }
    }
    @Test func sensorsNotOfferedAreNeverExpected() {
        var w = SensorWatch(expected: [], failAfter: 1)
        do { let r = w.observe(present: []); #expect(r.isEmpty) }
    }
    @Test func helperDownNeedsTenContinuousMinutes() {
        var h = HelperWatch(after: 600)
        do { let r = h.observe(.enabledNotAnswering, now: now); #expect(!r) }
        do { let r = h.observe(.enabledNotAnswering, now: now.addingTimeInterval(599)); #expect(!r) }
        do { let r = h.observe(.running(version: "1"), now: now.addingTimeInterval(700)); #expect(!r) }   // answered again: reset
        do { let r = h.observe(.enabledNotAnswering, now: now.addingTimeInterval(710)); #expect(!r) }
        do { let r = h.observe(.enabledNotAnswering, now: now.addingTimeInterval(1_311)); #expect(r) }
        do { let r = h.observe(.enabledNotAnswering, now: now.addingTimeInterval(5_000)); #expect(!r) }
    }
    @Test func notApprovedIsNotAProblem() {
        var h = HelperWatch(after: 0)
        do { let r = h.observe(.needsApproval, now: now); #expect(!r) }; do { let r = h.observe(.notRegistered, now: now); #expect(!r) }
    }
    @Test func chipFamilies() {
        #expect(MachineContext.chipFamily("Apple M3 Pro") == .m3)
        #expect(MachineContext.chipFamily("Apple M5 Max") == .m5)
        #expect(MachineContext.chipFamily("Apple M1") == .m1)
        #expect(MachineContext.chipFamily("Apple Virtual") == .other)
        #expect(MachineContext.chipFamily(nil) == .other)
        #expect(MachineContext.chipFamily("Apple M9") == .other)
    }
    @Test func signatureIsStableAndSensitive() {
        let f1 = [ProblemReport.Frame(imageUUID: uuidA, offset: 100)], f2 = [ProblemReport.Frame(imageUUID: uuidA, offset: 101)]
        let a = ReportSignature.make(kind: .crash, frames: f1)
        #expect(a == ReportSignature.make(kind: .crash, frames: f1))
        #expect(a != ReportSignature.make(kind: .crash, frames: f2))
        #expect(a != ReportSignature.make(kind: .hang, frames: f1))
        #expect(a.count == 32 && a.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        // only the first 5 frames count
        let six = (0..<6).map { ProblemReport.Frame(imageUUID: uuidA, offset: $0) }
        #expect(ReportSignature.make(kind: .crash, frames: six) == ReportSignature.make(kind: .crash, frames: Array(six.prefix(5))))
    }
    @Test func contextFromCapabilitiesIsRelayValid() {
        var c = Capabilities.current(profile: nil)
        c.modelIdentifier = "Mac16,1"; c.chip = "Apple M4 Pro"; c.macOS = "26.2.0"
        let m = MachineContext.from(c, version: "1.2.3", build: "7")
        let r = m.report(kind: .sensorFailure, signature: ReportSignature.make(kind: .sensorFailure, frames: []), installId: UUID().uuidString.lowercased(), timestamp: nowSec)
        #expect(ReportValidator.problem(r, now: nowSec) == nil)
        #expect(m.chip == .m4 && m.appVersion == "1.2.3" && m.build == 7)
        let junk = MachineContext.from(c, version: "dev build!", build: nil)
        #expect(junk.appVersion == "0.0.0" && junk.build == 0)
    }

    @Test func localRelayOverrideIsHonouredOnlyInDiagnosticsAndOnlyForThisMac() {
        let ok = ["LUCID_RELAY_LOCAL": "http://127.0.0.1:8787"]
        #expect(ReportsSettings.localRelayOverride(env: ok, diagnostics: true) == "http://127.0.0.1:8787")
        #expect(ReportsSettings.localRelayOverride(env: ["LUCID_RELAY_LOCAL": "http://localhost:8787/"], diagnostics: true) == "http://localhost:8787")
        // not in a normal run
        #expect(ReportsSettings.localRelayOverride(env: ok, diagnostics: false) == nil)
        // never another host, https, credentials, paths, look-alikes
        for bad in ["http://example.com", "http://192.168.1.5:8787", "http://127.0.0.1.evil.com", "http://evil.com@127.0.0.1", "http://127.0.0.1@evil.com",
                    "https://127.0.0.1:8787", "http://127.0.0.1:8787/x", "http://127.0.0.1:8787?a=1", "http://[::1]:8787", "http://0.0.0.0:8787", "ftp://127.0.0.1", "127.0.0.1:8787"] {
            #expect(ReportsSettings.localRelayOverride(env: ["LUCID_RELAY_LOCAL": bad], diagnostics: true) == nil, "\(bad)")
        }
        // a normal build ignores it; a test run with it may send, one without may not
        #expect(!ReportsSettings.isSendingBuild(diagnostics: false, debugBuild: false, bundlePath: "/x/Lucid.app", env: ok))
        #expect(ReportsSettings.isSendingBuild(diagnostics: true, debugBuild: false, bundlePath: "/x/Lucid.app", env: ok))
        #expect(!ReportsSettings.isSendingBuild(diagnostics: true, debugBuild: false, bundlePath: "/x/Lucid.app", env: [:]))
        #expect(!ReportsSettings.isSendingBuild(diagnostics: true, debugBuild: false, bundlePath: "/x/Lucid.app", env: ["LUCID_RELAY_LOCAL": "http://example.com"]))
    }
}
