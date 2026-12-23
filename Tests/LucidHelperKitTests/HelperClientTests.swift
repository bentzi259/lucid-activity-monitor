import Testing
import Foundation
import ServiceManagement
import LucidShared
@testable import LucidHelperKit

private final class FakeClock: @unchecked Sendable {
    private let l = NSLock(); private var t: UInt64 = 1_000_000_000_000
    var now: UInt64 { l.lock(); defer { l.unlock() }; return t }
    func advance(seconds: Double) { l.lock(); t += UInt64(seconds * 1e9); l.unlock() }
}

private func client(_ clock: FakeClock, reuseAge: TimeInterval = 2.5, maxAge: TimeInterval = 5) -> HelperClient {
    HelperClient(timeout: 0.2, machService: "io.github.bentzi259.lucid.helper.doesnotexist", maxAge: maxAge, reuseAge: reuseAge, clock: { clock.now })
}

private func snapshot(_ n: Int = 2) -> HelperSnapshot {
    var samples: [ProcSample] = []
    for i in 0..<n {
        var s = ProcSample(pid: Int32(100 + i))
        s.physFootprint = 1 << 20; s.cpuTimeNs = 5_000_000_000; s.energyNJ = 42
        samples.append(s)
    }
    return HelperSnapshot(takenAtNs: 99, helperUID: 0, samples: samples)
}

// MARK: decode

@Test func decodeReadsWhatTheHelperEncodes() throws {
    var a = ProcSample(pid: 1)                         // only pid set: every other field nil
    var b = ProcSample(pid: 4242)
    b.physFootprint = 123; b.cpuTimeNs = 456; b.energyNJ = 789
    b.diskBytesRead = 10; b.diskBytesWritten = 20; b.idleWakeups = 30; b.interruptWakeups = 40
    a.cpuTimeNs = nil
    let snap = HelperSnapshot(takenAtNs: 987_654_321, helperUID: 0, samples: [a, b])
    let enc = PropertyListEncoder(); enc.outputFormat = .binary
    let decoded = try HelperClient.decode(try enc.encode(snap))
    #expect(decoded.takenAtNs == 987_654_321 && decoded.helperUID == 0 && decoded.samples.count == 2)
    #expect(decoded.samples[0] == a, "absent keys stay nil, never 0")
    #expect(decoded.samples[1] == b)
    // The hand-written decoder must agree with the Codable one.
    let viaCodable = try PropertyListDecoder().decode(HelperSnapshot.self, from: try enc.encode(snap))
    #expect(decoded.samples == viaCodable.samples)
}

@Test func decodeRejectsGarbage() {
    #expect(throws: (any Error).self) { try HelperClient.decode(Data("not a plist".utf8)) }
    let noSamples = try! PropertyListSerialization.data(fromPropertyList: ["takenAtNs": 1], format: .binary, options: 0)
    #expect(throws: HelperClientError.self) { try HelperClient.decode(noSamples) }
}

// MARK: back-off

@Test func backoffDoublesUpToFifteenSeconds() {
    let clock = FakeClock()
    let c = client(clock)
    var waits: [Double] = []
    for _ in 0..<7 {
        let start = clock.now
        _ = c.claimFetch(now: start)            // claim the slot, as a fetch does
        c.recordFailure()
        waits.append(Double(c.nextAttemptNs - start) / 1e9)
    }
    #expect(waits == [1, 2, 4, 8, 15, 15, 15])
}

@Test func claimFetchRespectsBackoffAndInFlight() {
    let clock = FakeClock()
    let c = client(clock)
    #expect(c.claimFetch(now: clock.now) == true)       // first claim
    #expect(c.claimFetch(now: clock.now) == nil)        // one runs already
    c.recordFailure()                                   // fails: back off 1 s
    #expect(c.claimFetch(now: clock.now) == false)
    clock.advance(seconds: 1.01)
    #expect(c.claimFetch(now: clock.now) == true)
}

@Test func successResetsTheBackoff() {
    let clock = FakeClock()
    let c = client(clock)
    _ = c.claimFetch(now: clock.now); c.recordFailure()
    _ = c.claimFetch(now: clock.now + 2_000_000_000); c.recordFailure()
    #expect(c.failures == 2)
    #expect(c.recordSuccess(snapshot()) == true, "the first success asks for the version")
    #expect(c.failures == 0 && c.nextAttemptNs == 0)
    #expect(c.recordSuccess(snapshot()) == true, "still true until a ping has stored the version")
}

// MARK: windows

@Test func latestReturnsTheHeldSnapshotWhileItIsYoungerThanReuseAge() async {
    let clock = FakeClock()
    let c = client(clock, reuseAge: 2.5)
    _ = c.recordSuccess(snapshot(3))
    clock.advance(seconds: 2.4)
    let s = await c.latest()
    #expect(s?.samples.count == 3, "no new fetch is needed under reuseAge")
    let state = c.cacheState(now: clock.now)
    #expect(abs(state.age - 2.4) < 0.001 && state.snap != nil)
}

@Test func cacheAgeIsInfiniteBeforeTheFirstSnapshot() {
    let c = client(FakeClock())
    let state = c.cacheState(now: 1)
    #expect(state.snap == nil && state.age == .infinity)
}

// MARK: health

@Test func healthMapsTheServiceStatusAndRecentAnswers() {
    let clock = FakeClock()
    let c = client(clock)
    #expect(c.healthNow(status: .notRegistered) == .notRegistered)
    #expect(c.healthNow(status: .notFound) == .notRegistered)
    #expect(c.healthNow(status: .requiresApproval) == .needsApproval)
    #expect(c.healthNow(status: .enabled) == .unknown, "enabled, no attempt yet")
    _ = c.claimFetch(now: clock.now); c.recordFailure()
    #expect(c.healthNow(status: .enabled) == .unknown, "one failure is not yet 'not answering'")
    _ = c.claimFetch(now: clock.now + 2_000_000_000); c.recordFailure()
    #expect(c.healthNow(status: .enabled) == .enabledNotAnswering)
    _ = c.recordSuccess(snapshot())
    #expect(c.healthNow(status: .enabled) == .running(version: LucidIDs.helperVersion))
    clock.advance(seconds: 6)
    #expect(c.healthNow(status: .enabled) == .unknown, "an answer older than 5 s no longer proves it runs")
}

// MARK: install rules

@Test func registerOnlyFromApplications() {
    #expect(HelperInstaller.runsFromApplications(bundlePath: "/Applications/Lucid.app"))
    #expect(!HelperInstaller.runsFromApplications(bundlePath: "/Users/x/Downloads/Lucid.app"))
    #expect(!HelperInstaller.runsFromApplications(bundlePath: "/Applications/Lucid.app/Contents"))
}

@Test func aTranslocatedFirstOpenIsRecognised() {
    let t = "/private/var/folders/xy/T/AppTranslocation/0A1B2C3D-4E5F/d/Lucid.app"
    #expect(HelperInstaller.isTranslocated(bundlePath: t))
    #expect(!HelperInstaller.runsFromApplications(bundlePath: t))
    #expect(!HelperInstaller.isTranslocated(bundlePath: "/Applications/Lucid.app"))
}

// MARK: connection to a helper that does not exist

@Test func aMissingHelperTimesOutAndDoesNotLeakTheConnection() async {
    let c = client(FakeClock())
    for _ in 0..<3 {
        await #expect(throws: HelperClientError.self) { try await c.ping() }
    }
    c.invalidate()            // releases the current connection; a second call is harmless
    c.invalidate()
}
