import Testing
import Foundation
@testable import Lucid

@Suite struct SpeedTestTests {
    // A real `networkQuality -c -M 10` run (Wi-Fi, en0); the long per-request lists are cut to 3 entries.
    static let fixture = #"""
{
  "base_rtt": 34.0073356628418,
  "dl_bytes_transferred": 286863604,
  "dl_flows": 10,
  "dl_phase_duration": 9.848878979682922,
  "dl_phase_end": "2026-12-23 16:25:20.814",
  "dl_phase_start": "2026-12-23 16:25:10.965",
  "dl_throughput": 393402624,
  "end_date": "2026-12-23 16:25:20.819",
  "il_h2_req_resp": [
    28.200984954833984,
    26.767969131469727,
    31.692981719970703
  ],
  "il_tcp_handshake_443": [
    26,
    26,
    26
  ],
  "il_tls_handshake": [
    44,
    44,
    42
  ],
  "interface_name": "en0",
  "lud_foreign_h2_req_resp": [
    20,
    142,
    268
  ],
  "lud_foreign_tcp_handshake_443": [
    13,
    42,
    40
  ],
  "lud_foreign_tls_handshake": [
    35,
    103,
    159
  ],
  "lud_self_h2_req_resp": [
    255,
    291,
    539
  ],
  "os_version": "Version 26.5 (Build 25F71)",
  "other": {
    "ecn_values": {
      "ecn_disabled": 186
    },
    "interface-type": {
      "wifi": 186
    },
    "l4s_enablement": {
      "disabled": 186
    },
    "protocols_seen": {
      "h2": 186
    },
    "proxy_state": {
      "not_proxied": 186
    },
    "rat": {
      "unknown": 186
    }
  },
  "responsiveness": 351.31640625,
  "start_date": "2026-12-23 16:25:10.508",
  "test_endpoint": "uslax1-edge-fx-028.aaplimg.com",
  "ul_bytes_transferred": 28377087,
  "ul_flows": 10,
  "ul_phase_duration": 9.848878979682922,
  "ul_phase_end": "2026-12-23 16:25:20.814",
  "ul_phase_start": "2026-12-23 16:25:10.965",
  "ul_throughput": 26891494
}
"""#
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: JSON

    @Test func parsesARealRun() throws {
        let r = try NetworkQualityOutput.result(from: Data(Self.fixture.utf8), date: Self.t0, automatic: true)
        #expect(abs(r.downMbps! - 393.402624) < 1e-6)
        #expect(abs(r.upMbps! - 26.891494) < 1e-6)
        #expect(abs(r.rpm! - 351.31640625) < 1e-9)
        #expect(r.interfaceName == "en0")
        #expect(r.interfaceKind == "wifi")
        #expect(r.bytes == Int64(315_240_691))
        #expect(r.automatic)
    }
    @Test func toleratesMissingFields() throws {
        let r = try NetworkQualityOutput.result(from: Data(#"{"dl_throughput": 5000000}"#.utf8), date: Self.t0, automatic: false)
        #expect(r.downMbps == 5)
        #expect(r.upMbps == nil && r.rpm == nil && r.bytes == nil && r.interfaceName == nil && r.interfaceKind == nil)
    }
    @Test func refusesJunk() {
        #expect(throws: SpeedError.unreadable) { try NetworkQualityOutput.result(from: Data("Error: no route".utf8), date: Self.t0, automatic: false) }
        #expect(throws: SpeedError.noNumbers) { try NetworkQualityOutput.result(from: Data(#"{"responsiveness": 100}"#.utf8), date: Self.t0, automatic: false) }
    }

    // MARK: words

    @Test func formatsSpeeds() {
        #expect(SpeedFormat.speed(393.4) == ("393", "Mbps"))
        #expect(SpeedFormat.speed(8.46) == ("8.5", "Mbps"))
        #expect(SpeedFormat.speed(1240) == ("1.24", "Gbps"))
        #expect(SpeedFormat.speed(nil).value == "\u{2014}")
        #expect(SpeedFormat.speedText(26.9) == "27 Mbps")
    }
    @Test func rpmBandsAndWords() {
        #expect(SpeedFormat.band(rpm: 199) == .low)
        #expect(SpeedFormat.band(rpm: 200) == .medium)
        #expect(SpeedFormat.band(rpm: 999) == .medium)
        #expect(SpeedFormat.band(rpm: 1000) == .high)
        #expect(SpeedFormat.responsiveness(351) == "Medium \u{00B7} Fine for most video calls")
        #expect(SpeedFormat.responsiveness(80) == "Low \u{00B7} Calls may stutter")
        #expect(SpeedFormat.responsiveness(2500) == "High \u{00B7} Good for video calls")
        #expect(SpeedFormat.responsiveness(nil) == nil)
        #expect(SpeedFormat.rpmText(351.3) == "351 RPM")
    }
    @Test func agoAndInterfaceAndData() {
        #expect(SpeedFormat.ago(Self.t0, now: Self.t0.addingTimeInterval(20)) == "just now")
        #expect(SpeedFormat.ago(Self.t0, now: Self.t0.addingTimeInterval(5 * 60)) == "5 min ago")
        #expect(SpeedFormat.ago(Self.t0, now: Self.t0.addingTimeInterval(2 * 3600 + 100)) == "2 h ago")
        #expect(SpeedFormat.ago(Self.t0, now: Self.t0.addingTimeInterval(3 * 86_400)) == "3 d ago")
        #expect(SpeedFormat.interfaceText(kind: "wifi", name: "en0") == "Wi-Fi (en0)")
        #expect(SpeedFormat.interfaceText(kind: "wired", name: "en5") == "Ethernet (en5)")
        #expect(SpeedFormat.interfaceText(kind: nil, name: "en0") == "en0")
        #expect(SpeedFormat.interfaceText(kind: nil, name: nil) == nil)
        #expect(SpeedFormat.data(315_240_691) == "315 MB")
        #expect(SpeedFormat.data(2_400_000_000) == "2.4 GB")
        #expect(SpeedFormat.data(nil) == nil)
    }

    // MARK: policy

    static let okPath = SpeedPathState(satisfied: true, expensive: false, constrained: false, interface: .wifi)
    static let okPower = SpeedPowerState(onAC: true, lowPower: false)
    static func block(now: Date = t0, last: Date? = nil, path: SpeedPathState = okPath, power: SpeedPowerState = okPower, quiet: TimeInterval? = 300,
                      enabled: Bool = true, diagnostics: Bool = false, running: Bool = false) -> SpeedTestPolicy.Block? {
        SpeedTestPolicy.blocker(now: now, lastRun: last, path: path, power: power, quietFor: quiet, enabled: enabled, diagnostics: diagnostics, running: running)
    }

    @Test func runsWhenEverythingHolds() {
        #expect(Self.block() == nil)
        #expect(SpeedTestPolicy.shouldRunAutomatically(now: Self.t0, lastRun: nil, path: Self.okPath, power: Self.okPower, quietFor: 120))
        #expect(Self.block(path: SpeedPathState(satisfied: true, expensive: false, constrained: false, interface: .wired)) == nil)
        #expect(Self.block(last: Self.t0.addingTimeInterval(-86_400)) == nil)
    }
    @Test func eachConditionBlocks() {
        #expect(Self.block(enabled: false) == .off)
        #expect(Self.block(diagnostics: true) == .diagnostics)
        #expect(Self.block(running: true) == .running)
        #expect(Self.block(last: Self.t0.addingTimeInterval(-86_399)) == .tooSoon)
        #expect(Self.block(path: SpeedPathState(satisfied: false, expensive: false, constrained: false, interface: .wifi)) == .offline)
        #expect(Self.block(path: SpeedPathState(satisfied: true, expensive: true, constrained: false, interface: .wifi)) == .expensive)
        #expect(Self.block(path: SpeedPathState(satisfied: true, expensive: false, constrained: true, interface: .wifi)) == .constrained)
        #expect(Self.block(path: SpeedPathState(satisfied: true, expensive: false, constrained: false, interface: .other)) == .notWifiOrWired)
        #expect(Self.block(power: SpeedPowerState(onAC: false, lowPower: false)) == .battery)
        #expect(Self.block(power: SpeedPowerState(onAC: true, lowPower: true)) == .lowPower)
        #expect(Self.block(quiet: 119) == .busy)
        #expect(Self.block(quiet: 0) == .busy)
        #expect(Self.block(quiet: nil) == .quietUnknown)
    }
    @Test func pageOpenRunsWhenStaleAndLineIsFine() {
        let t = Self.t0
        func go(last: Date? = nil, path: SpeedPathState = Self.okPath, running: Bool = false, enabled: Bool = true, diagnostics: Bool = false) -> Bool {
            SpeedTestPolicy.shouldRunOnPageOpen(now: t, lastRun: last, path: path, running: running, enabled: enabled, diagnostics: diagnostics)
        }
        #expect(go())
        #expect(go(last: t.addingTimeInterval(-3600)))
        #expect(go(last: t.addingTimeInterval(7200)))   // clock set back
        // on battery, busy line, Low Power Mode and other interfaces do not matter here
        #expect(go(path: SpeedPathState(satisfied: true, expensive: false, constrained: false, interface: .other)))
        #expect(!go(last: t.addingTimeInterval(-3599)))
        #expect(!go(path: SpeedPathState(satisfied: false, expensive: false, constrained: false, interface: .wifi)))
        #expect(!go(path: SpeedPathState(satisfied: true, expensive: true, constrained: false, interface: .wifi)))
        #expect(!go(path: SpeedPathState(satisfied: true, expensive: false, constrained: true, interface: .wifi)))
        #expect(!go(running: true))
        #expect(!go(enabled: false))
        #expect(!go(diagnostics: true))
    }
    @Test func cardPhases() {
        typealias C = SpeedCard
        #expect(C.phase(running: true, online: false, metered: true, hasResult: true) == .testing)
        #expect(C.phase(running: false, online: true, metered: false, hasResult: true) == .result)
        #expect(C.phase(running: false, online: true, metered: true, hasResult: true) == .result)
        #expect(C.phase(running: false, online: false, metered: false, hasResult: false) == .offline)
        #expect(C.phase(running: false, online: true, metered: true, hasResult: false) == .metered)
        #expect(C.phase(running: false, online: true, metered: false, hasResult: false) == .empty)
        #expect(C.meteredText == "Not tested on a hotspot or Low Data Mode, to save your data.")
    }
    @Test func aClockSetBackCountsAsDue() {
        #expect(Self.block(last: Self.t0.addingTimeInterval(3600)) == nil)
    }
    @Test func quietTrackerNeedsTwoQuietMinutes() {
        var q = SpeedQuietTracker()
        #expect(q.quietFor(now: Self.t0) == nil)
        q.feed(bytesPerSecond: 200_000, at: Self.t0)
        #expect(q.quietFor(now: Self.t0.addingTimeInterval(130)) == 130)
        q.feed(bytesPerSecond: 900_000, at: Self.t0.addingTimeInterval(60))
        #expect(q.quietFor(now: Self.t0.addingTimeInterval(130)) == 130)       // still quiet: the clock keeps running
        q.feed(bytesPerSecond: 1_000_000, at: Self.t0.addingTimeInterval(90))   // 1 MB/s is busy
        #expect(q.quietFor(now: Self.t0.addingTimeInterval(130)) == nil)
        q.feed(bytesPerSecond: 10, at: Self.t0.addingTimeInterval(150))
        #expect(q.quietFor(now: Self.t0.addingTimeInterval(160)) == 10)
    }

    // MARK: settings and store

    @Test func settingsDefaultOnAndRemember() {
        let d = UserDefaults(suiteName: "SpeedTestTests.\(UUID().uuidString)")!
        let s = SpeedSettings(defaults: d)
        #expect(s.autoEnabled)
        s.autoEnabled = false
        #expect(!SpeedSettings(defaults: d).autoEnabled)
        #expect(s.lastAutoAttempt == nil)
        s.lastAutoAttempt = Self.t0
        #expect(s.lastAutoAttempt == Self.t0)
    }
    @Test func storeKeepsTheLastTenNewestFirst() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lucid-speed-\(UUID().uuidString)/results.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = SpeedResultStore(url: url)
        #expect(store.load().isEmpty)
        for i in 0..<14 {
            store.add(SpeedResult(date: Self.t0.addingTimeInterval(Double(i) * 100), downMbps: Double(i), upMbps: nil, rpm: nil, baseRttMs: nil, interfaceKind: nil, interfaceName: nil, bytes: nil, automatic: false))
        }
        let all = SpeedResultStore(url: url).load()
        #expect(all.count == 10)
        #expect(all.first?.downMbps == 13)
        #expect(all.last?.downMbps == 4)
        #expect(all.map(\.date) == all.map(\.date).sorted(by: >))
    }
    @Test func storeSurvivesAnUnreadableFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lucid-speed-\(UUID().uuidString)/results.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        #expect(SpeedResultStore(url: url).load().isEmpty)
    }

    // MARK: runner

    @Test func runnerKillsAHungToolAndReportsNoToolAsNotRun() async {
        let t0 = Date()
        let r = await SpeedTestRunner.run(executable: "/bin/sleep", arguments: ["30"], timeout: 1, automatic: false)
        #expect(r == .failure(.timedOut))
        #expect(Date().timeIntervalSince(t0) < 6)
        #expect(await SpeedTestRunner.run(executable: "/nonexistent/tool", arguments: [], timeout: 1, automatic: false) == .failure(.notRun))
    }
    @Test func runnerReadsJSONFromAnyTool() async {
        let r = await SpeedTestRunner.run(executable: "/bin/echo", arguments: [#"{"dl_throughput": 8000000, "ul_throughput": 1000000}"#], timeout: 5, automatic: true)
        guard case .success(let res) = r else { Issue.record("expected a result"); return }
        #expect(res.downMbps == 8 && res.upMbps == 1 && res.automatic)
    }
}
