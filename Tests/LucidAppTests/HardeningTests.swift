import Testing
import Foundation
import LucidShared
import LucidDesign
import LucidHelperKit
@testable import Lucid

@Suite struct DiagnosticsSwitchTests {
    @Test func rule() {
        #expect(!Diagnostics.isEnabled(env: [:], defaultsFlag: false, debugBuild: false))
        #expect(Diagnostics.isEnabled(env: ["LUCID_DIAGNOSTICS": "1"], defaultsFlag: false, debugBuild: false))
        #expect(!Diagnostics.isEnabled(env: ["LUCID_DIAGNOSTICS": "0"], defaultsFlag: false, debugBuild: false))
        #expect(Diagnostics.isEnabled(env: [:], defaultsFlag: true, debugBuild: false))
        #expect(Diagnostics.isEnabled(env: [:], defaultsFlag: false, debugBuild: true))
    }

    @Test func probeOptionsAreRefusedWithoutIt() {
        let args = ["Lucid", "--helper-ping", "--dead-sim", "--register-helper", "--dump-capabilities", "--helper-status", "--unregister-helper"]
        #expect(Diagnostics.refusedOptions(in: args, enabled: false) == ["--helper-ping", "--dead-sim", "--register-helper"])
        #expect(Diagnostics.refusedOptions(in: args, enabled: true).isEmpty)
        #expect(Diagnostics.publicOptions.isDisjoint(with: Diagnostics.diagnosticOptions))
    }

    @Test func scrubRemovesHooksButNotTheSwitch() {
        setenv("LUCID_TEST_HOOK_A", "1", 1); setenv("LUCID_DIAGNOSTICS", "1", 1); setenv("NOT_LUCID_X", "1", 1)
        defer { unsetenv("LUCID_TEST_HOOK_A"); unsetenv("LUCID_DIAGNOSTICS"); unsetenv("NOT_LUCID_X") }
        let removed = Diagnostics.scrubEnvironment()
        #expect(removed.contains("LUCID_TEST_HOOK_A"))
        let env = ProcessInfo.processInfo.environment
        #expect(env["LUCID_TEST_HOOK_A"] == nil && env["LUCID_DIAGNOSTICS"] == "1" && env["NOT_LUCID_X"] == "1")
    }
}

@Suite struct SafeOutputTests {
    @Test func onlyInsideTempCachesLogs() {
        let roots = SafeOutput.roots(home: "/Users/x", temp: "/private/var/folders/ab/T/")
        #expect(SafeOutput.allowed("/private/var/folders/ab/T/perf.log", roots: roots) != nil)
        #expect(SafeOutput.allowed("/Users/x/Library/Caches/lucid/perf.log", roots: roots) != nil)
        #expect(SafeOutput.allowed("/Users/x/Library/Logs/lucid.log", roots: roots) != nil)
        #expect(SafeOutput.allowed("/Users/x/Documents/notes.txt", roots: roots) == nil)
        #expect(SafeOutput.allowed("/etc/hosts", roots: roots) == nil)
        #expect(SafeOutput.allowed("/Users/x/Library/Caches/../Documents/a", roots: roots) == nil)
        #expect(SafeOutput.allowed("relative.log", roots: roots) == nil)
        #expect(SafeOutput.allowed("/Users/x/Library/CachesEvil/a", roots: roots) == nil)
    }
}

@Suite struct ClientCheckTests {
    @Test func onlyTheInstalledPathPasses() {
        #expect(ClientCheck.isInstalledClient(path: "/Applications/Lucid.app/Contents/MacOS/Lucid"))
        #expect(!ClientCheck.isInstalledClient(path: "/Applications/Lucid.app/Contents/MacOS/LucidHelper"))
        #expect(!ClientCheck.isInstalledClient(path: "/Users/x/Lucid.app/Contents/MacOS/Lucid"))
        #expect(!ClientCheck.isInstalledClient(path: "/Applications/Lucid.app/Contents/MacOS/Lucid/"))
        #expect(!ClientCheck.isInstalledClient(path: nil))
    }

    @Test func pidPathOfThisProcess() {
        let p = ClientCheck.pidPath(getpid())
        #expect(p != nil && p?.hasPrefix("/") == true)
    }

    /// In-process connection through an anonymous listener: the audit token (when this macOS exposes it) names this process.
    @Test func auditTokenPathMatchesPid() throws {
        final class D: NSObject, NSXPCListenerDelegate {
            var seen: NSXPCConnection?
            func listener(_ l: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool { seen = c; return false }
        }
        let d = D(); let l = NSXPCListener.anonymous(); l.delegate = d; l.resume()
        let c = NSXPCConnection(listenerEndpoint: l.endpoint)
        c.remoteObjectInterface = NSXPCInterface(with: LucidHelperProtocol.self)
        c.resume()
        (c.remoteObjectProxyWithErrorHandler { _ in } as? LucidHelperProtocol)?.ping { _ in }   // the listener is asked on the first message
        for _ in 0..<100 where d.seen == nil { Thread.sleep(forTimeInterval: 0.02) }
        let server = try #require(d.seen)
        #expect(ClientCheck.auditToken(of: server) != nil, "this macOS exposes NSXPCConnection.auditToken")
        if let tok = ClientCheck.auditToken(of: server) {
            #expect(ClientCheck.executablePath(of: tok) == ClientCheck.pidPath(getpid()))
        }
        // Whatever the OS exposes, the combined check names this very process.
        #expect(ClientCheck.clientPath(of: server) == ClientCheck.pidPath(getpid()))
        c.invalidate()
    }
}

@Suite struct HelperRegistrationGuardTests {
    @Test func onlyFromApplications() {
        #expect(HelperInstaller.runsFromApplications(bundlePath: "/Applications/Lucid.app"))
        #expect(!HelperInstaller.runsFromApplications(bundlePath: "/Users/x/Downloads/Lucid.app"))
        #expect(!HelperInstaller.runsFromApplications(bundlePath: "/Applications/Other/Lucid.app"))
        #expect(!HelperInstaller.runsFromApplications())            // the test runner is not the installed app
        #expect(throws: HelperInstaller.RegisterError.self) { try HelperInstaller.register() }
    }
}

/// Paths to files that do not exist yet under /private/tmp and the temporary folder are allowed (Foundation's symlink
/// resolution maps an existing /private/tmp to /tmp but leaves a missing file as /private/tmp/…, which once refused both).
@Test func safeOutputAllowsNotYetCreatedFilesUnderPrivateTmpAndTemp() {
    let id = UUID().uuidString
    #expect(SafeOutput.allowed("/private/tmp/lucid-\(id)/sub/perf.log") != nil)
    #expect(SafeOutput.allowed("/tmp/lucid-\(id)/perf.log") != nil)
    #expect(SafeOutput.allowed(NSTemporaryDirectory() + "lucid-\(id)/x.png") != nil)
    #expect(SafeOutput.allowed("/private/tmp/../../etc/lucid-\(id)") == nil)
    #expect(SafeOutput.allowed("/Users/Shared/lucid-\(id).log") == nil)
}

@Test func safeOutputRefusesADanglingSymlinkAtTheFileName() throws {
    let dir = NSTemporaryDirectory() + "lucid-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let link = dir + "/perf.log"
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/Users/Shared/lucid-planted-\(UUID().uuidString)")
    #expect(SafeOutput.allowed(link) == nil)
    #expect(SafeOutput.allowed(dir + "/other.log") != nil)
}

@MainActor @Test func motionDefaultsToFullAndSettingsExplainsIt() {
    let saved = UserDefaults.standard.object(forKey: MotionSetting.key)
    defer { UserDefaults.standard.set(saved, forKey: MotionSetting.key) }
    UserDefaults.standard.removeObject(forKey: MotionSetting.key)
    #expect(MotionSetting.current == .full)
    #expect(MotionSettingsSection.explanation(.full, reduceMotion: false).contains("Calm by itself"))
    #expect(MotionSettingsSection.explanation(.full, reduceMotion: true).contains("Reduce Motion"))
}

