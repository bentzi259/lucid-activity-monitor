import Testing
import Foundation
import Darwin
import Security
import IOKit
@testable import LucidCore
@testable import LucidInsight
import LucidShared

// MARK: BatterySource (T2, C4)

@Test func batterySignedReinterpretsNegativeBitPatterns() {
    // IOKit reports -1500 mA as the unsigned 64-bit value 0xFFFF_FFFF_FFFF_FA24
    #expect(BatterySource.signed(NSNumber(value: UInt64(bitPattern: -1500))) == -1500)
    #expect(BatterySource.signed(NSNumber(value: UInt64(bitPattern: -1))) == -1)
    #expect(BatterySource.signed(NSNumber(value: UInt64(bitPattern: Int64.min))) == Int.min)
    #expect(BatterySource.signed(NSNumber(value: 2345)) == 2345)
    #expect(BatterySource.signed(NSNumber(value: 0)) == 0)
    #expect(BatterySource.signed(NSNumber(value: Int64.max)) == Int.max)
    #expect(BatterySource.signed(NSNumber(value: Int64(-7))) == -7)
}

@Test func batterySnapshotMapsRegistryFields() throws {
    let props: [String: Any] = [
        "CurrentCapacity": 87, "ExternalConnected": true, "IsCharging": false, "FullyCharged": false,
        "Voltage": 12_345, "Amperage": NSNumber(value: UInt64(bitPattern: -1500)),
        "AvgTimeToFull": 65535, "AvgTimeToEmpty": 70, "Temperature": 3150, "CycleCount": 321, "DesignCycleCount9C": 1000,
        "NominalChargeCapacity": 5600, "DesignCapacity": 6249,
        "AdapterDetails": ["Watts": 30, "Name": "30W USB-C", "Manufacturer": "Apple Inc.", "AdapterVoltage": 20000, "Current": 1500, "IsWireless": false] as [String: Any],
        "PowerTelemetryData": ["SystemPowerIn": 30_000, "SystemLoad": 48_000, "BatteryPower": NSNumber(value: UInt64(bitPattern: -18_000)), "AdapterEfficiencyLoss": 2000] as [String: Any],
        "ChargerData": ["ChargingCurrent": 0, "ChargingVoltage": 13_000, "TimeChargingThermallyLimited": 42] as [String: Any],
    ]
    let b = try #require(BatterySource.snapshot { props[$0] })
    #expect(b.percent == 87 && b.externalConnected && !b.isCharging && !b.fullyCharged)
    #expect(b.voltageMV == 12_345 && b.amperageMA == -1500)
    #expect(b.minutesToFull == nil)                       // 65535 = unknown
    #expect(b.minutesToEmpty == 70)
    #expect(b.temperatureC == 31.5)
    #expect(b.cycleCount == 321 && b.designCycleCount == 1000 && b.nominalCapacityMAh == 5600 && b.designCapacityMAh == 6249)
    #expect(b.adapter == AdapterInfo(name: "30W USB-C", manufacturer: "Apple Inc.", watts: 30, voltageMV: 20000, currentMA: 1500, isWireless: false))
    #expect(b.systemPowerInMW == 30_000 && b.systemLoadMW == 48_000 && b.batteryPowerMW == -18_000 && b.adapterLossMW == 2000)
    #expect(b.chargingVoltageMV == 13_000 && b.thermallyLimitedCounter == 42)
    #expect(abs(b.batteryWatts - 12.345 * -1.5) < 1e-9)
}

@Test func batterySnapshotNeedsCapacityAndIgnoresAdapterWhenUnplugged() {
    #expect(BatterySource.snapshot { _ in nil } == nil)
    let b = BatterySource.snapshot { ["CurrentCapacity": 50, "ExternalConnected": false, "AdapterDetails": ["Watts": 30] as [String: Any]][$0] }
    #expect(b?.adapter == nil && b?.percent == 50)
}

@Test func batterySourceInitReleasesAServiceWithoutAPackExactlyOnce() throws {
    // Any registry entry will do as a stand-in; take one extra user reference so a second release would show.
    let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
    try #require(s != 0)
    defer { IOObjectRelease(s) }
    IOObjectRetain(s)
    var refs: UInt32 = 0
    #expect(IOObjectGetUserRetainCount(s) == 2)
    let src = BatterySource(adopting: s, installedOverride: false)
    #expect(src == nil)
    refs = IOObjectGetUserRetainCount(s)
    #expect(refs == 1)                                  // released once by the init, not twice
    // with a pack the source keeps the reference and drops it in deinit
    IOObjectRetain(s)
    var kept: BatterySource? = BatterySource(adopting: s, installedOverride: true)
    #expect(kept != nil && IOObjectGetUserRetainCount(s) == 2)
    kept = nil
    #expect(IOObjectGetUserRetainCount(s) == 1)
}

// MARK: per-core CPU (T3)

@Test func hostCPUReaderReportsPerCoreLoads() throws {
    var r = HostCPUReader()
    #expect(r.total > 0)
    _ = r.readAll()                                          // baseline: the first read has nothing to subtract from
    let stop = Date().addingTimeInterval(0.4)
    var x = 1.0
    while Date() < stop { for _ in 0..<10_000 { x = x * 1.0000001 + 0.5 } }   // busy work on this thread
    #expect(x > 0)
    let reading = r.readAll()
    let m = try #require(reading)
    #expect(m.loads.count == r.total)
    #expect(m.loads.allSatisfy { (0...1).contains($0) })
    #expect(m.used > 0.3)                                    // one thread was busy the whole time
    #expect(abs(m.loads.reduce(0, +) - m.used) < 1e-9)       // used is the sum of the per-core loads
    #expect((m.loads.max() ?? 0) > 0.2)
}

@Test func hostCPUStateResetsWhenTheReadFails() {
    let good = SamplerMath.hostCPU(read: (used: 2.5, loads: [1, 0.5, 1]), previous: (nil, []))
    #expect(good.used == 2.5 && good.loads == [1, 0.5, 1])
    // a failed read must not keep showing the old per-core loads as if they were live
    let bad = SamplerMath.hostCPU(read: nil, previous: (2.5, [1, 0.5, 1]))
    #expect(bad.used == nil && bad.loads.isEmpty)
}

// MARK: rates, pid reuse, helper decode (U5)

private func cs(_ cpu: UInt64, _ en: UInt64 = 0, disk: UInt64 = 0, wk: UInt64 = 0, at: UInt64) -> CounterSample {
    CounterSample(cpuNs: cpu, energyNJ: en, diskBytes: disk, wakeups: wk, atNs: at)
}

@Test func ratesAreDeltasOverTheInterval() throws {
    // 0.5 s of CPU over 1 s = 0.5 cores; 2 J over 1 s = 2 W; 1 MB and 100 wakeups per second
    let r = try #require(SamplerMath.rates(from: cs(1_000_000_000, 5_000_000_000, disk: 100, wk: 10, at: 10_000_000_000),
                                           to: cs(1_500_000_000, 7_000_000_000, disk: 1_000_100, wk: 110, at: 11_000_000_000)))
    #expect(abs(r.cpu! - 0.5) < 1e-12)
    #expect(abs(r.energy! - 2.0) < 1e-12)
    #expect(abs(r.disk! - 1_000_000) < 1e-6)
    #expect(abs(r.wakeups! - 100) < 1e-9)
    // a 2 s interval halves every rate
    let r2 = try #require(SamplerMath.rates(from: cs(0, 0, disk: 0, wk: 0, at: 0), to: cs(1_000_000_000, 2_000_000_000, disk: 2_000_000, wk: 200, at: 2_000_000_000)))
    #expect(abs(r2.cpu! - 0.5) < 1e-12 && abs(r2.energy! - 1.0) < 1e-12 && abs(r2.disk! - 1_000_000) < 1e-6 && abs(r2.wakeups! - 100) < 1e-9)
}

@Test func ratesRefuseNonAdvancingTimeAndBackwardCounters() {
    #expect(SamplerMath.rates(from: cs(10, at: 100), to: cs(20, at: 100)) == nil)       // same instant
    #expect(SamplerMath.rates(from: cs(10, at: 100), to: cs(20, at: 50)) == nil)        // time went back
    #expect(SamplerMath.rates(from: cs(20, at: 100), to: cs(10, at: 200)) == nil)       // CPU went back: a different process
    #expect(SamplerMath.rates(from: cs(10, 20, at: 100), to: cs(20, 10, at: 200)) == nil) // energy went back
}

@Test func backwardDiskOrWakeupsDropOnlyThatRate() throws {
    let r = try #require(SamplerMath.rates(from: cs(0, 0, disk: 500, wk: 50, at: 0), to: cs(1_000_000_000, 0, disk: 100, wk: 60, at: 1_000_000_000)))
    #expect(r.disk == nil)
    #expect(abs(r.wakeups! - 10) < 1e-9)
    #expect(r.cpu != nil)
}

@Test func helperReadingsDecodeToCounters() throws {
    var h = ProcSample(pid: 42)
    #expect(SamplerMath.counters(from: h, atNs: 7) == nil)                 // nothing readable
    h.cpuTimeNs = 100
    #expect(SamplerMath.counters(from: h, atNs: 7) == nil)                 // energy missing: no rates from half a reading
    h.energyNJ = 200
    var c = try #require(SamplerMath.counters(from: h, atNs: 7))
    #expect(c == cs(100, 200, disk: 0, wk: 0, at: 7))                      // missing disk and wakeups count as 0
    h.diskBytesRead = 10; h.diskBytesWritten = 5; h.idleWakeups = 3; h.interruptWakeups = 4
    c = try #require(SamplerMath.counters(from: h, atNs: 9))
    #expect(c.diskBytes == 15 && c.wakeups == 7 && c.atNs == 9)
}

@Test func identityChangeTellsReuseFromExecFromReparent() {
    let a = SamplerMath.Identity(startAbsNs: 1000, exec: ExecID(a: 1, b: 2), ppid: 50)
    #expect(SamplerMath.change(cached: a, now: a) == .none)
    // another start time: the pid was reused by a different process
    #expect(SamplerMath.change(cached: a, now: .init(startAbsNs: 2000, exec: ExecID(a: 9, b: 9), ppid: 1)) == .reused)
    // same process, another executable: exec
    #expect(SamplerMath.change(cached: a, now: .init(startAbsNs: 1000, exec: ExecID(a: 1, b: 3), ppid: 50)) == .reload)
    // same process, other parent: reparented (e.g. to launchd when the parent exited)
    #expect(SamplerMath.change(cached: a, now: .init(startAbsNs: 1000, exec: ExecID(a: 1, b: 2), ppid: 1)) == .reload)
    // unknown values never count as a change
    let unknown = SamplerMath.Identity(startAbsNs: 0, exec: ExecID(), ppid: 50)
    #expect(SamplerMath.change(cached: unknown, now: .init(startAbsNs: 5, exec: ExecID(a: 4, b: 4), ppid: 50)) == .none)
    #expect(SamplerMath.change(cached: a, now: .init(startAbsNs: 1000, exec: ExecID(a: 1, b: 2), ppid: -1)) == .none)
}

// MARK: history ring (U5)

@Test func historyStoreKeepsOnePointPerSecondAndWraps() {
    let h = HistoryStore()
    var t: UInt64 = 1_000_000_000
    func push(_ v: Float) {
        let slots = h.slots(at: t)
        h.push(slots: slots, at: t) { add in add("g", v, v * 2, 0, 0, 0, 0) }
        t += 1_000_000_000
    }
    #expect(h.slots(at: t) == 1)                                       // first push
    for i in 1...(HistoryStore.capacity + 20) { push(Float(i)) }
    let cpu = h.series(id: "g", metric: .cpu, seconds: HistoryStore.capacity)
    #expect(cpu.count == HistoryStore.capacity)                        // capped
    #expect(cpu.last == Float(HistoryStore.capacity + 20))             // newest last
    #expect(cpu.first == Float(21))                                    // oldest 20 were overwritten, order kept
    #expect(h.series(id: "g", metric: .cpu, seconds: 3) == [Float(HistoryStore.capacity + 18), Float(HistoryStore.capacity + 19), Float(HistoryStore.capacity + 20)])
    #expect(h.series(id: "g", metric: .memory, seconds: 1) == [Float(HistoryStore.capacity + 20) * 2])
    #expect(h.series(id: "nope", metric: .cpu, seconds: 5).isEmpty)
}

@Test func historyStoreSlotsSkipFastPassesAndFillGaps() {
    let h = HistoryStore()
    let s: UInt64 = 1_000_000_000
    h.push(slots: h.slots(at: 10 * s), at: 10 * s) { $0("a", 1, 0, 0, 0, 0, 0) }
    #expect(h.slots(at: 10 * s + s / 2) == 0)          // less than ~1 s later: skipped
    #expect(h.slots(at: 12 * s) == 2)                  // 2 s later: two slots so the chart keeps its time axis
    #expect(h.slots(at: 500 * s) == 10)                // long gap is capped
}

@Test func historyStoreDropsIdsThatAreGone() {
    let h = HistoryStore()
    h.push(slots: 1, at: 1) { add in add("a", 1, 0, 0, 0, 0, 0); add("b", 1, 0, 0, 0, 0, 0) }
    #expect(h.idCount == 2)
    h.push(slots: 1, at: 2) { add in add("a", 2, 0, 0, 0, 0, 0) }
    #expect(h.idCount == 1)
    #expect(h.series(id: "b", metric: .cpu, seconds: 5).isEmpty)
    #expect(h.series(id: "a", metric: .cpu, seconds: 5) == [1, 2])
}

// MARK: network (O3 pre-existing: closed sockets)

@Test func netLedgerReportsDeltasPerPid() {
    var l = NetLedger<Int>()
    l.add(1); l.setPid(1, 100); l.setCounts(1, rx: 1000, tx: 500)
    _ = l.finish(dt: 0)                                       // baseline: nothing reported
    l.setCounts(1, rx: 3000, tx: 700)
    let r = l.finish(dt: 2)
    #expect(r[100]?.rx == 1000 && r[100]?.tx == 100)
    let m1 = l.finish(dt: 2)
    #expect(m1[100] == nil)                      // no new bytes
}

@Test func netLedgerKeepsBytesOfSocketsThatCloseBetweenPolls() {
    var l = NetLedger<Int>()
    l.add(1); l.setPid(1, 100); l.setCounts(1, rx: 0, tx: 0)
    _ = l.finish(dt: 0)
    // a socket opens and closes between two polls; another one of the same pid stays
    l.add(2); l.setPid(2, 100); l.setCounts(2, rx: 4000, tx: 2000)
    l.setCounts(1, rx: 1000, tx: 0)
    l.remove(2)
    // an old socket moves bytes after the last poll and then closes
    l.add(3); l.setPid(3, 200); l.setCounts(3, rx: 0, tx: 0)
    _ = l.finish(dt: 1)
    l.setCounts(3, rx: 600, tx: 0)
    l.remove(3)
    let r = l.finish(dt: 2)
    #expect(r[200]?.rx == 300)                                // socket 3: 600 bytes over 2 s
    // and the counts of socket 2 were reported with the poll that followed its closing
    var l2 = NetLedger<Int>()
    l2.add(1); l2.setPid(1, 100); l2.setCounts(1, rx: 0, tx: 0)
    _ = l2.finish(dt: 0)
    l2.add(2); l2.setPid(2, 100); l2.setCounts(2, rx: 4000, tx: 2000)
    l2.remove(2)
    let r2 = l2.finish(dt: 2)
    #expect(r2[100]?.rx == 2000 && r2[100]?.tx == 1000)
    let m2 = l2.finish(dt: 2)
    #expect(m2[100] == nil)                     // reported once, not again
}

@Test func netLedgerDoesNotDoubleCountBytesAlreadyReported() {
    var l = NetLedger<Int>()
    l.add(1); l.setPid(1, 7); l.setCounts(1, rx: 100, tx: 0)
    _ = l.finish(dt: 0)
    l.setCounts(1, rx: 900, tx: 0)
    let m3 = l.finish(dt: 1)
    #expect(m3[7]?.rx == 800)
    l.remove(1)                                               // closes with nothing new since the poll
    let m4 = l.finish(dt: 1)
    #expect(m4[7] == nil)
}

// MARK: signer (pre-existing: platform identifier on ad-hoc code)

@Test func adHocCodeWithAPlatformIdentifierIsNotApple() {
    let adhoc = SecCodeSignatureFlags.adhoc.rawValue
    // the claim sits in the file; there is no certificate behind it
    let a = FactsProvider.classify(identifier: "com.example.tool", team: nil, flags: adhoc, platformID: 26, certCount: 0, leafCN: "", appleAnchored: { true })
    #expect(a.kind == .adHoc)
    // a certificate named "Software Signing" that does not chain to Apple's root is not Apple either
    let forged = FactsProvider.classify(identifier: "x", team: nil, flags: 0, platformID: 0, certCount: 1, leafCN: "Software Signing", appleAnchored: { false })
    #expect(forged.kind == .unknown)
    // a platform identifier with a non-Apple certificate falls through to its real signer
    let dev = FactsProvider.classify(identifier: "x", team: "ABCDE12345", flags: 0, platformID: 26, certCount: 3,
                                     leafCN: "Developer ID Application: Acme Inc (ABCDE12345)", appleAnchored: { false })
    #expect(dev.kind == .developerID(team: "ABCDE12345", name: "Acme Inc"))
    // the genuine case
    let real = FactsProvider.classify(identifier: "com.apple.ls", team: nil, flags: 0, platformID: 26, certCount: 3, leafCN: "Software Signing", appleAnchored: { true })
    #expect(real.kind == .apple)
}

@Test func systemBinariesStillCountAsApple() {
    #expect(FactsProvider.signer(path: "/bin/ls").kind == .apple)
    #expect(FactsProvider.signer(path: "/usr/bin/true").kind == .apple)
}

@Test func anAdHocResignedCopyOfASystemBinaryIsNotApple() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lucid-signer-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let copy = dir.appendingPathComponent("tool")
    try FileManager.default.copyItem(atPath: "/bin/ls", toPath: copy.path)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    p.arguments = ["--force", "-s", "-", copy.path]
    p.standardError = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice
    try p.run(); p.waitUntilExit()
    try #require(p.terminationStatus == 0)
    #expect(FactsProvider.signer(path: copy.path).kind == .adHoc)
}

// MARK: live sampler: exec and reparent of an own process (pre-existing C1)

private func spawn(_ script: String) throws -> (Process, Pipe, Pipe) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", script]
    let i = Pipe(), o = Pipe()
    p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
    try p.run()
    return (p, i, o)
}

private func waitUntil(_ seconds: Double = 5, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { if cond() { return true }; Thread.sleep(forTimeInterval: 0.02) }
    return cond()
}

@Test func samplerFollowsAnExecOfAnOwnProcess() async throws {
    let (p, stdin, _) = try spawn("read x; exec /bin/sleep 30")
    defer { p.terminate(); p.waitUntilExit() }
    let pid = p.processIdentifier
    let sampler = Sampler(sources: .none)
    let first = await sampler.sample().processes.first { $0.pid == pid }
    #expect(first?.name == "sh")
    try stdin.fileHandleForWriting.write(contentsOf: Data("go\n".utf8))
    #expect(waitUntil { Libproc.path(pid)?.hasSuffix("/sleep") == true })
    let after = await sampler.sample().processes.first { $0.pid == pid }
    #expect(after?.name == "sleep")
    #expect(after?.path.hasSuffix("/sleep") == true)
}

@Test func samplerFollowsTheReparentingOfAnOwnProcess() async throws {
    let (mid, _, out) = try spawn("/bin/sleep 30 & echo $!; wait")
    defer { mid.terminate(); mid.waitUntilExit() }
    let line = String(decoding: out.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    let child = try #require(Int32(line))
    defer { kill(child, SIGKILL) }
    let sampler = Sampler(sources: .none)
    let first = await sampler.sample().processes.first { $0.pid == child }
    #expect(first?.ppid == mid.processIdentifier)
    kill(mid.processIdentifier, SIGKILL)
    #expect(waitUntil { Libproc.ppid(child) == 1 })
    let after = await sampler.sample().processes.first { $0.pid == child }
    #expect(after?.ppid == 1)
}
