import Testing
import Foundation
import LucidCore
@testable import LucidInsight

private let me = getuid()
private let notMe: Int32 = 424_242   // a pid that is not this test process

private func rec(_ name: String, pid: Int32 = 5_000, uid: UInt32 = me, path: String) -> ProcessRecord {
    Syn.process(pid, name, uid: uid, path: path, group: "g")
}

@Test func policyTable() {
    struct Row { var p: ProcessRecord; var quit: Bool; var contains: String }
    let rows: [Row] = [
        // other users / root: never
        Row(p: rec("WindowServer", pid: 406, uid: 88, path: "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer"),
            quit: false, contains: "belongs to macOS or another user; the app never stops those"),
        Row(p: rec("launchd", pid: 1, uid: 0, path: "/sbin/launchd"), quit: false, contains: "belongs to macOS or another user"),
        Row(p: rec("kernel_task", pid: 0, uid: 0, path: ""), quit: false, contains: "belongs to macOS or another user"),
        Row(p: rec("mds", uid: 0, path: "/System/Library/Frameworks/CoreServices.framework/Frameworks/Metadata.framework/Support/mds"),
            quit: false, contains: "another user"),
        Row(p: rec("someone-elses-app", uid: me + 1, path: "/Applications/X.app/Contents/MacOS/X"), quit: false, contains: "another user"),
        // critical own-uid
        Row(p: rec("loginwindow", path: "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow"),
            quit: false, contains: "logs you out"),
        Row(p: rec("cfprefsd", path: "/usr/sbin/cfprefsd"), quit: false, contains: "macOS restarts it at once, so quitting it frees nothing"),
        Row(p: rec("SystemUIServer", path: "/System/Library/CoreServices/SystemUIServer.app/Contents/MacOS/SystemUIServer"),
            quit: false, contains: "frees nothing"),
        Row(p: rec("trustd", path: "/usr/libexec/trustd"), quit: false, contains: "frees nothing"),
        // allowed, with a consequence
        Row(p: rec("Finder", path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"), quit: true, contains: "restarts Finder at once"),
        Row(p: rec("Dock", path: "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock"), quit: true, contains: "restarts Dock at once"),
        Row(p: rec("Safari", path: "/Applications/Safari.app/Contents/MacOS/Safari"), quit: true, contains: "unsaved work is lost"),
        Row(p: rec("Calculator", path: "/System/Applications/Calculator.app/Contents/MacOS/Calculator"), quit: true, contains: "unsaved work is lost"),
        Row(p: rec("Google Chrome Helper", path: "/Applications/Google Chrome.app/Contents/Frameworks/X.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"),
            quit: true, contains: "helper of"),
        Row(p: rec("node", path: "/opt/homebrew/bin/node"), quit: true, contains: "anything it has not saved is lost"),
        Row(p: rec("sleep", path: "/bin/sleep"), quit: true, contains: "Force Quit"),
    ]
    for r in rows {
        let a = ActionPolicy.allowed(for: r.p, ownUID: me, ownPID: notMe)
        #expect(a.canQuit == r.quit && a.canForceQuit == r.quit, "\(r.p.name): \(a)")
        let text = (r.quit ? a.consequence : a.reason) ?? ""
        #expect(text.contains(r.contains), "\(r.p.name): \(text)")
        #expect(r.quit ? a.reason == nil : a.consequence == nil)
    }
}

@Test func theAppItselfIsRefused() {
    let p = rec("Lucid", pid: 777, path: "/Applications/Lucid.app/Contents/MacOS/Lucid")
    let a = ActionPolicy.allowed(for: p, ownUID: me, ownPID: 777)
    #expect(!a.canQuit && !a.canForceQuit && a.reason?.contains("Lucid itself") == true)
}

@Test func groupPolicy() {
    let main = Syn.process(10, "Slack", path: "/Applications/Slack.app/Contents/MacOS/Slack", ppid: 1, start: 100, group: "slack")
    let h1 = Syn.process(11, "Slack Helper", path: "/Applications/Slack.app/Contents/Frameworks/Slack Helper.app/Contents/MacOS/Slack Helper", ppid: 10, start: 101, group: "slack")
    let h2 = Syn.process(12, "Slack Helper (GPU)", path: "/Applications/Slack.app/Contents/Frameworks/Slack Helper (GPU).app/Contents/MacOS/Slack Helper (GPU)", ppid: 10, start: 99, group: "slack")
    let g = Syn.group("slack", "Slack", processes: [h2, h1, main])
    // main process = the one in Contents/MacOS, even though a helper started earlier
    #expect(ActionPolicy.mainProcess(of: g)?.pid == 10)
    let a = ActionPolicy.allowed(for: g, ownUID: me, ownPID: notMe)
    #expect(a.canQuit && a.consequence?.contains("2 helper processes") == true)
    #expect(!ActionPolicy.allowed(for: Syn.group("sys", "System", kind: .system), ownUID: me).canQuit)
    #expect(!ActionPolicy.allowed(for: Syn.group("oth", "Other", kind: .other), ownUID: me).canQuit)
    // a group whose main process belongs to another user is refused
    let rootMain = Syn.process(20, "Thing", uid: 0, path: "/Applications/Thing.app/Contents/MacOS/Thing", group: "t")
    #expect(!ActionPolicy.allowed(for: Syn.group("t", "Thing", processes: [rootMain]), ownUID: me).canQuit)
}

// MARK: real processes

private func spawnSleep() throws -> (Process, ProcessRecord) {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/bin/sleep")
    proc.arguments = ["300"]
    try proc.run()
    let pid = proc.processIdentifier
    let start = try #require(ProcessActions.startSeconds(pid: pid))
    let record = ProcessRecord(id: "\(pid)-\(start)", pid: pid, ppid: getpid(), uid: me, name: "sleep", path: "/bin/sleep",
                               startSec: start, groupID: "t", source: .own)
    return (proc, record)
}

private func isGone(_ pid: Int32) -> Bool { kill(pid, 0) == -1 && errno == ESRCH }

@MainActor @Test func quitSpawnedChild() throws {
    let (proc, rec) = try spawnSleep()
    defer { if proc.isRunning { proc.terminate() } }
    #expect(ActionPolicy.allowed(for: rec).canQuit)
    #expect(ProcessActions.quit(rec) == .done)
    proc.waitUntilExit()
    #expect(proc.terminationReason == .uncaughtSignal && proc.terminationStatus == SIGTERM)
    #expect(isGone(rec.pid), "the child is gone after Quit")
}

@MainActor @Test func forceQuitSpawnedChild() throws {
    let (proc, rec) = try spawnSleep()
    defer { if proc.isRunning { proc.terminate() } }
    #expect(ProcessActions.forceQuit(rec) == .done)
    proc.waitUntilExit()
    #expect(proc.terminationStatus == SIGKILL)
    #expect(isGone(rec.pid))
}

@MainActor @Test func groupQuitStopsTheMainProcess() throws {
    let (proc, rec) = try spawnSleep()
    defer { if proc.isRunning { proc.terminate() } }
    // a group whose main process is the child (path rewritten into a fake bundle so the policy sees an app)
    var main = rec
    main = ProcessRecord(id: rec.id, pid: rec.pid, ppid: getpid(), uid: me, name: "sleep", path: "/bin/sleep", startSec: rec.startSec, groupID: "t", source: .own)
    let g = GroupRecord(id: "t", name: "sleep", kind: .app, bundlePath: nil, processes: [main])
    #expect(ProcessActions.quit(g) == .done)
    proc.waitUntilExit()
    #expect(isGone(rec.pid))
}

@MainActor @Test func reusedPidIsRefusedAndNothingIsKilled() throws {
    let (proc, rec) = try spawnSleep()
    defer { if proc.isRunning { proc.terminate() }; proc.waitUntilExit() }
    let stale = ProcessRecord(id: "x", pid: rec.pid, ppid: getpid(), uid: me, name: "sleep", path: "/bin/sleep",
                              startSec: rec.startSec - 100, groupID: "t", source: .own)
    let r = ProcessActions.quit(stale)
    guard case .refused(let why) = r else { Issue.record("expected refused, got \(r)"); return }
    #expect(why.contains("different process"))
    #expect(ProcessActions.forceQuit(stale) != .done)
    #expect(kill(rec.pid, 0) == 0, "the process must still be alive")
}

@MainActor @Test func endedProcessFails() throws {
    let (proc, rec) = try spawnSleep()
    proc.terminate(); proc.waitUntilExit()
    guard case .failed = ProcessActions.quit(rec) else { Issue.record("expected failed"); return }
}

@MainActor @Test func launchdAndWindowServerAreRefused() async throws {
    // launchd: the real pid 1, read from the live process list.
    let snap = await LiveSnapshot.get()
    let all = snap.processes
    let launchd = try #require(all.first { $0.pid == 1 })
    #expect(!ActionPolicy.allowed(for: launchd).canQuit)   // refuse before any call that could signal
    guard case .refused(let r1) = ProcessActions.quit(launchd) else { Issue.record("launchd not refused"); return }
    #expect(r1.contains("belongs to macOS or another user"))
    guard case .refused = ProcessActions.forceQuit(launchd) else { Issue.record("launchd force not refused"); return }

    let ws = try #require(all.first { $0.name == "WindowServer" })
    try #require(!ActionPolicy.allowed(for: ws).canQuit, "stop here: the policy must refuse before anything is sent")
    guard case .refused(let r2) = ProcessActions.quit(ws) else { Issue.record("WindowServer not refused"); return }
    #expect(r2.contains("logs you out") && r2.contains("belongs to macOS or another user"))
    guard case .refused = ProcessActions.forceQuit(ws) else { Issue.record("WindowServer force not refused"); return }
    #expect(kill(ws.pid, 0) == 0 || errno == EPERM, "WindowServer still exists")
}
