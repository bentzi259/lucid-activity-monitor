import Testing
import Foundation
import Darwin
@testable import LucidShared

// MARK: mach ticks to nanoseconds

@Test func machToNsWithTheAppleSiliconTimebase() {
    // Apple silicon: 24 MHz ticks, timebase 125/3. 24,000,000 ticks are exactly one second.
    #expect(MachTime.toNs(24_000_000, numer: 125, denom: 3) == 1_000_000_000)
    #expect(MachTime.toNs(0, numer: 125, denom: 3) == 0)
    #expect(MachTime.toNs(1, numer: 125, denom: 3) == 41)               // 41.67 ns, rounded down
    // Same value as 128-bit arithmetic, also for a 100-year uptime that would overflow t * 125.
    for t: UInt64 in [3, 7_999_999, 24_000_000 * 86_400 * 365 * 100, UInt64.max / 125] {
        let exact = (UInt128(t) * 125) / 3
        #expect(UInt128(MachTime.toNs(t, numer: 125, denom: 3)) == exact)
    }
    #expect(MachTime.toNs(12345, numer: 1, denom: 1) == 12345)         // Intel-style 1/1
    #expect(MachTime.toNs(5, numer: 1, denom: 0) == 5)                 // a broken timebase does not divide by zero
}

// MARK: idle exit

@Test func idleExitFiresOnlyWhenNoClientIsConnected() async throws {
    final class Counter: @unchecked Sendable { let l = NSLock(); var n = 0; func bump() { l.lock(); n += 1; l.unlock() }; var value: Int { l.lock(); defer { l.unlock() }; return n } }
    let fired = Counter()
    let idle = IdleExit(delay: 0.15) { fired.bump() }
    idle.opened()
    idle.start()
    try await Task.sleep(for: .milliseconds(400))
    #expect(fired.value == 0, "a connected client keeps the helper alive")
    idle.closed()
    idle.drain()
    try await Task.sleep(for: .milliseconds(80))
    #expect(fired.value == 0, "not before the delay")
    try await Task.sleep(for: .milliseconds(250))
    #expect(fired.value == 1, "the delay after the last client left")
}

@Test func aConnectionAcceptedJustBeforeTheTimerIsCountedFirst() async throws {
    final class Counter: @unchecked Sendable { let l = NSLock(); var n = 0; func bump() { l.lock(); n += 1; l.unlock() }; var value: Int { l.lock(); defer { l.unlock() }; return n } }
    let fired = Counter()
    let idle = IdleExit(delay: 1.0) { fired.bump() }
    idle.start()
    try await Task.sleep(for: .milliseconds(100))
    idle.opened()                       // returns only after the count is in: the queued timer must not fire now
    try await Task.sleep(for: .milliseconds(1400))
    #expect(fired.value == 0)
}

// MARK: helper start-up guard

@Test func helperRefusesCodeLoadingVariables() {
    #expect(HelperGuard.environmentIsClean(["PATH": "/usr/bin", "XPC_SERVICE_NAME": "x"]))
    #expect(!HelperGuard.environmentIsClean(["DYLD_INSERT_LIBRARIES": "/tmp/x.dylib"]))
    #expect(!HelperGuard.environmentIsClean(["DYLD_FRAMEWORK_PATH": "/tmp"]))
    #expect(!HelperGuard.environmentIsClean(["LD_LIBRARY_PATH": "/tmp"]))
    #expect(HelperGuard.dangerousVariables(in: ["B": "1", "DYLD_X": "1", "DYLD_A": "1"]) == ["DYLD_A", "DYLD_X"])
    #expect(HelperGuard.refusalStatus == 78)
}

// MARK: client check

@Test func startupEnvironmentIsParsedFromProcargs() {
    var buf: [UInt8] = withUnsafeBytes(of: Int32(2)) { Array($0) }
    buf += Array("/bin/x".utf8) + [0, 0, 0]
    buf += Array("x".utf8) + [0] + Array("-v".utf8) + [0]
    buf += Array("PATH=/usr/bin".utf8) + [0] + Array("DYLD_INSERT_LIBRARIES=/tmp/a.dylib".utf8) + [0]
    let env = HelperGuard.parseEnvironment(buf)
    #expect(env == ["PATH": "/usr/bin", "DYLD_INSERT_LIBRARIES": "/tmp/a.dylib"])
    #expect(!HelperGuard.environmentIsClean(env))
    // this very process: its start-up environment has PATH or HOME, and is readable
    #expect(!HelperGuard.startupEnvironment().isEmpty)
}

@Test func clientPathPinIsExact() {
    #expect(ClientCheck.isInstalledClient(path: LucidIDs.clientExecutablePath))
    #expect(!ClientCheck.isInstalledClient(path: nil))
    #expect(!ClientCheck.isInstalledClient(path: "/Applications/Lucid.app/Contents/MacOS/LucidHelper"))
    #expect(!ClientCheck.isInstalledClient(path: "/tmp/Lucid.app/Contents/MacOS/Lucid"))
    #expect(!ClientCheck.isInstalledClient(path: LucidIDs.clientExecutablePath + "/"))
}

@Test func executablePathFromTheAuditTokenOfThisProcess() throws {
    var token = audit_token_t()
    var count = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &token) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count) }
    }
    try #require(kr == KERN_SUCCESS)
    let viaToken = try #require(ClientCheck.executablePath(of: token))
    let viaPid = try #require(ClientCheck.pidPath(getpid()))
    #expect(viaToken == viaPid)
    // A token whose pid version no longer matches (the pid was reused) gives no path.
    var stale = token
    stale.val.7 = stale.val.7 &+ 1          // pid version
    #expect(ClientCheck.executablePath(of: stale) == nil)
}
