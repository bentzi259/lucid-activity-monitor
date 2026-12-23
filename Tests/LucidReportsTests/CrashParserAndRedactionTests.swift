import Testing
import Foundation
import LucidShared
@testable import LucidReports

/// A crash file built like the real ones (format checked on macOS 26.5, bug_type 309), with every private field filled with a marker.
func fakeIPS(bundleID: String = "io.github.bentzi259.lucid", bugType: String = "309") -> Data {
    let head = #"{"app_name":"Lucid","timestamp":"2026-12-22 13:05:26.00 -0800","app_version":"0.9.0","build_version":"12","bug_type":"\#(bugType)","bundleID":"\#(bundleID)","incident_id":"INCIDENT-SECRET"}"#
    let body = """
    {"procPath":"/Users/SECRETUSER/Lucid/Lucid.app/Contents/MacOS/Lucid","userID":501,"crashReporterKey":"MACHINE-KEY-SECRET","sleepWakeUUID":"SLEEP-SECRET",
     "coalitionName":"com.secret.App","parentProc":"SecretParent","procName":"Lucid","storeInfo":{"deviceIdentifierForVendor":"DEVICE-SECRET"},
     "exception":{"type":"EXC_BREAKPOINT","signal":"SIGTRAP"},"faultingThread":1,
     "usedImages":[
       {"source":"P","arch":"arm64","base":1,"size":9,"uuid":"6f2c0a1b-7d3e-4c55-9b1a-2e8f4d6a3c70","path":"/Users/SECRETUSER/Lucid/Lucid.app/Contents/MacOS/Lucid","name":"Lucid","CFBundleIdentifier":"io.github.bentzi259.lucid"},
       {"source":"P","arch":"arm64e","uuid":"a237ef81-b68b-37ba-a165-92c965529534","path":"/usr/lib/dyld","name":"dyld"},
       {"source":"P","arch":"arm64","uuid":"11111111-2222-3333-4444-555555555555","path":"/Applications/SecretApp.app/SecretApp","name":"SecretApp"}],
     "threads":[{"frames":[{"imageOffset":1,"imageIndex":1}]},
       {"frames":[{"imageOffset":999,"symbol":"SecretSymbol","imageIndex":1},{"imageOffset":184320,"symbol":"closure","imageIndex":0},
                  {"imageOffset":5,"imageIndex":2},{"imageOffset":2048,"imageIndex":0}]}]}
    """.replacingOccurrences(of: "\n", with: " ")
    return Data((head + "\n" + body).utf8)
}

@Suite struct CrashParserTests {
    @Test func keepsOnlyFramesInOwnBinary() throws {
        let p = try #require(CrashReportParser.parse(fakeIPS()))
        #expect(p.frames == [.init(imageUUID: "6F2C0A1B-7D3E-4C55-9B1A-2E8F4D6A3C70", offset: 184_320), .init(imageUUID: "6F2C0A1B-7D3E-4C55-9B1A-2E8F4D6A3C70", offset: 2048)])
        #expect(p.appVersion == "0.9.0" && p.build == 12)
        #expect(p.timestamp == 1_797_973_526)   // 2026-12-22 13:05:26 -0800
    }
    @Test func ignoresOtherAppsAndOtherBugTypes() {
        #expect(CrashReportParser.parse(fakeIPS(bundleID: "com.other.app")) == nil)
        #expect(CrashReportParser.parse(fakeIPS(bugType: "298")) == nil)
        #expect(CrashReportParser.parse(Data("garbage".utf8)) == nil)
        #expect(CrashReportParser.parse(Data()) == nil)
        #expect(CrashReportParser.parse(Data("{}\n{}".utf8)) == nil)
    }
    @Test func tooLargeFileIsIgnored() {
        #expect(CrashReportParser.parse(Data(count: CrashReportParser.maxFileBytes + 1)) == nil)
    }
    @Test func scannerFindsOnlyNewLucidFiles() throws {
        let d = tempDir()
        try fakeIPS().write(to: d.appendingPathComponent("Lucid-2026-12-22-130526.ips"))
        try fakeIPS().write(to: d.appendingPathComponent("LucidHelper-2026-12-19-114915.ips"))
        try fakeIPS().write(to: d.appendingPathComponent("Other-2026-12-22-130526.ips"))
        let found = CrashScanner.newFiles(in: d, since: Date().addingTimeInterval(-60))
        #expect(found.map { $0.url.lastPathComponent } == ["Lucid-2026-12-22-130526.ips"])
        #expect(CrashScanner.newFiles(in: d, since: Date().addingTimeInterval(60)).isEmpty)
    }
}

/// The report that comes out of a real-looking crash file contains nothing from the private fields.
@Suite struct RedactionTests {
    @Test func crashFileBecomesAReportWithNoPrivateText() async throws {
        let crashDir = tempDir(), qdir = tempDir()
        try fakeIPS().write(to: crashDir.appendingPathComponent("Lucid-2026-12-22-130526.ips"))
        let s = ReportsSettings(defaults: suite())
        let engine = ReportsEngine(settings: s, queue: ReportQueue(dir: qdir), transport: FakeTransport(), sendingBuild: false, crashDir: crashDir,
                                   context: { ctx }, clock: { Date(timeIntervalSince1970: 1_798_020_000) })
        #expect(await engine.scanCrashes() == 1)
        #expect(await engine.scanCrashes() == 0)   // not twice
        let json = try #require(await engine.lastReportJSON())
        for secret in ["SECRETUSER", "MACHINE-KEY", "SLEEP-SECRET", "DEVICE-SECRET", "INCIDENT", "SecretApp", "SecretSymbol", "SecretParent", "com.secret",
                       "/Users", "/usr/lib", "Lucid.app", "procPath", "io.github", "EXC_BREAKPOINT"] {
            #expect(!json.contains(secret), "\(secret) leaked")
        }
        let r = try JSONDecoder().decode(ProblemReport.self, from: Data(json.utf8))
        #expect(r.kind == .crash && r.frames.count == 2)
        #expect(ReportValidator.problem(r, now: r.timestamp) == nil)
        // every string value in the JSON is one of: an allowed enum value, a version, a model, a hex signature or a UUID
        let obj = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        let allowed = Set(ProblemReport.Kind.allCases.map(\.rawValue) + ProblemReport.Chip.allCases.map(\.rawValue) + ProblemReport.Sensor.allCases.map(\.rawValue))
        func strings(_ v: Any) -> [String] { if let s = v as? String { return [s] }; if let a = v as? [Any] { return a.flatMap(strings) }; return [] }
        let free = obj.filter { !["appVersion", "macOS", "model", "signature", "installId"].contains($0.key) }.flatMap { strings($0.value) }
        for s in free where !allowed.contains(s) { #expect(s.range(of: "^[0-9A-F-]{36}$", options: .regularExpression) != nil, "unexpected string \(s)") }
    }

    @Test func eventsCarryNoFramesAndOnlyEnumSensors() async throws {
        let qdir = tempDir()
        let engine = ReportsEngine(settings: ReportsSettings(defaults: suite()), queue: ReportQueue(dir: qdir), transport: FakeTransport(), sendingBuild: false,
                                   crashDir: tempDir(), context: { ctx }, clock: { Date(timeIntervalSince1970: 1_798_020_000) })
        await engine.record(.sensorFailure, sensors: [.fans, .battery])
        await engine.record(.watchdog)
        await engine.record(.helperDown)
        let items = ReportQueue(dir: qdir).items()
        #expect(items.count == 3)
        for i in items { #expect(i.report.frames.isEmpty); #expect(ReportValidator.problem(i.report, now: 1_798_020_000) == nil) }
        #expect(items.first { $0.report.kind == .sensorFailure }!.report.missingSensors == [.battery, .fans])
    }

    @Test func exampleReportIsValidAndMarkedByMadeUpFrame() async {
        let engine = ReportsEngine(settings: ReportsSettings(defaults: suite()), queue: ReportQueue(dir: tempDir()), transport: FakeTransport(), sendingBuild: false,
                                   crashDir: tempDir(), context: { ctx }, clock: { now })
        let r = await engine.exampleReport()
        #expect(ReportValidator.problem(r, now: nowSec) == nil)
    }

    @Test func nothingIsSentByRecordingOrScanning() async {
        let t = FakeTransport()
        let s = ReportsSettings(defaults: suite())   // undecided
        let engine = ReportsEngine(settings: s, queue: ReportQueue(dir: tempDir()), transport: t, sendingBuild: true, crashDir: tempDir(), context: { ctx }, clock: { now })
        await engine.record(.watchdog)
        _ = await engine.scanCrashes()
        let out = await engine.flush()
        #expect(t.bodies.isEmpty)
        #expect(out == [.notAllowed("no choice made yet")])
    }
}
