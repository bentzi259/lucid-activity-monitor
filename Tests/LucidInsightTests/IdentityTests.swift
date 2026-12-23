import Testing
import Foundation
import Darwin
import LucidCore
@testable import LucidCore

// Fixtures only: no real session, no real docker, no real VS Code is touched.

private func tempDir(_ name: String = "id") -> String {
    let d = NSTemporaryDirectory() + "lucid-\(name)-\(UUID().uuidString)"
    try! FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
    return d
}
private func write(_ path: String, _ text: String) {
    try! FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try! text.write(toFile: path, atomically: true, encoding: .utf8)
}
private func ctimeString(_ unix: Int, utc: Bool = true) -> String {
    var t = time_t(unix); var tmv = tm(); if utc { gmtime_r(&t, &tmv) } else { localtime_r(&t, &tmv) }
    var buf = [CChar](repeating: 0, count: 64)
    strftime(&buf, 64, "%a %b %e %H:%M:%S %Y", &tmv)
    return String(cString: buf)
}
private func proc(_ pid: Int32, _ name: String, path: String = "/usr/local/bin/x", start: Int = 1_700_000_000, fp: UInt64? = 500 << 20,
                  cpuNs: UInt64? = nil, responsible: Int32 = -1, cwd: String? = nil, ports: [UInt16] = []) -> ProcessRecord {
    var p = ProcessRecord(id: "\(pid)-\(start)", pid: pid, ppid: 1, uid: getuid(), name: name, path: path, startSec: start,
                          responsiblePid: responsible, groupID: "g", source: .own, footprint: fp, cumCPUns: cpuNs)
    p.cwd = cwd; p.listeningPorts = ports
    return p
}
private func snap(_ procs: [ProcessRecord]) -> Snapshot {
    let g = GroupRecord(id: "g", name: "g", kind: .other, processes: procs)
    return Snapshot(timestampNs: 0, groups: [g], memory: SystemMemory(total: 1, app: 0, wired: 0, compressed: 0, cached: 0, free: 0, swapUsedMiB: 0, swapTotalMiB: 0, pressureLevel: 1), processCount: procs.count)
}

// MARK: Claude sessions

private let sessionJSON = """
{"pid":60415,"sessionId":"7c2e9a41-5b3d-4f08-9a6e-1d2c3b4a5f60","cwd":"/Users/x/my-web","startedAt":1796754246311,
"procStart":"Tue Dec  8 18:24:06 2026","version":"2.1.339","kind":"interactive","entrypoint":"claude-vscode",
"name":"user-3e","nameSource":"derived","updatedAt":1797502302765,"status":"idle","statusUpdatedAt":1797502000000,"peerToken":"SECRET"}
"""

@Suite struct ClaudeSessionTests {
    @Test func parsesTheSessionFile() throws {
        let s = try #require(ClaudeSessions.parseSession(Data(sessionJSON.utf8)))
        #expect(s.pid == 60415 && s.sessionId == "7c2e9a41-5b3d-4f08-9a6e-1d2c3b4a5f60")
        #expect(s.status == "idle" && s.entrypoint == "claude-vscode" && s.nameSource == "derived")
        #expect(s.idleSince == Date(timeIntervalSince1970: 1797502000))      // statusUpdatedAt wins over updatedAt
    }

    @Test func rejectsBrokenOrUnsafeFiles() {
        #expect(ClaudeSessions.parseSession(Data("not json".utf8)) == nil)
        #expect(ClaudeSessions.parseSession(Data(#"{"pid":1}"#.utf8)) == nil)
        #expect(ClaudeSessions.parseSession(Data(#"{"pid":1,"sessionId":"../../etc/passwd"}"#.utf8)) == nil)
        #expect(ClaudeSessions.parseSession(Data(#"{"pid":0,"sessionId":"abc"}"#.utf8)) == nil)
    }

    @Test func aBusySessionHasNoIdleSince() throws {
        let s = try #require(ClaudeSessions.parseSession(Data(#"{"pid":5,"sessionId":"abc-1","status":"busy","updatedAt":1797502302765}"#.utf8)))
        #expect(s.idleSince == nil)
    }

    @Test func aDerivedNameIsNeverShown() throws {
        let derived = try #require(ClaudeSessions.parseSession(Data(sessionJSON.utf8)))
        #expect(ClaudeSessions.fallbackTitle(derived) == "Claude Code session")
        var auto = derived; auto.nameSource = "auto"; auto.name = "Mac high CPU usage while idle"
        #expect(ClaudeSessions.fallbackTitle(auto) == "Mac high CPU usage while idle")
        var none = derived; none.nameSource = nil
        #expect(ClaudeSessions.fallbackTitle(none) == "Claude Code session")
    }

    @Test func pidReuseIsCaughtByTheStartTime() throws {
        let start = 1_796_754_246
        var s = try #require(ClaudeSessions.parseSession(Data(sessionJSON.utf8)))
        s.procStart = ctimeString(start)
        #expect(ClaudeSessions.matches(s, processStartSec: start))
        s.procStart = ctimeString(start, utc: false)
        #expect(ClaudeSessions.matches(s, processStartSec: start))
        s.procStart = ctimeString(start)
        #expect(ClaudeSessions.matches(s, processStartSec: start + 2))
        #expect(!ClaudeSessions.matches(s, processStartSec: start + 3600))     // a different process got the pid
        s.procStart = "garbage"
        #expect(!ClaudeSessions.matches(s, processStartSec: start))            // unreadable: not trusted
        s.procStart = nil
        #expect(!ClaudeSessions.matches(s, processStartSec: start))
    }

    @Test func takesTheLastTitleInTheTail() {
        let tail = """
        {"type":"ai-title","aiTitle":"First title","sessionId":"x"}
        {"type":"user","message":{"content":"hello"}}
        {"type":"ai-title","aiTitle":"Second title","sessionId":"x"}
        {"type":"assistant","message":{"content":"the key \\"aiTitle\\" is used for titles"}}
        {"type":"ai-title","aiTitle":"  Example\\nchat   prompt ","sessionId":"x"}
        {"type":"assistant","message":{"content":"done"}}
        """
        #expect(ClaudeSessions.lastTitle(inTail: Data(tail.utf8)) == "Example chat prompt")
    }

    @Test func aTornFirstLineAndMessageLinesAreSkipped() {
        let big = String(repeating: "x", count: 9000)
        let tail = "ps\":1,\"aiTitle\":\"torn\"}\n" +
            "{\"type\":\"ai-title\",\"aiTitle\":\"Real\"}\n" +
            "{\"type\":\"user\",\"aiTitle\":\"Injected\",\"pad\":\"\(big)\"}\n" +
            "{\"type\":\"assistant\",\"aiTitle\":\"Wrong type\"}\n"
        #expect(ClaudeSessions.lastTitle(inTail: Data(tail.utf8)) == "Real")
        #expect(ClaudeSessions.lastTitle(inTail: Data("{\"type\":\"user\"}\n".utf8)) == nil)
    }

    @Test func readsOnlyTheEndOfALargeFile() throws {
        let dir = tempDir("tail"); defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = dir + "/t.jsonl"
        let filler = String(repeating: "{\"type\":\"user\",\"message\":\"" + String(repeating: "a", count: 900) + "\"}\n", count: 5000)   // ~4.7 MB
        write(path, "{\"type\":\"ai-title\",\"aiTitle\":\"Old title\"}\n" + filler + "{\"type\":\"ai-title\",\"aiTitle\":\"New title\"}\n" + "{\"type\":\"user\"}\n")
        #expect(ClaudeSessions.readTitle(path: path)?.title == "New title")
        // Only an old title, further back than the window: not found (the caller keeps what it had).
        write(path, "{\"type\":\"ai-title\",\"aiTitle\":\"Old title\"}\n" + filler)
        let r = try #require(ClaudeSessions.readTitle(path: path))
        #expect(r.title == nil && r.size > 4_000_000)
        #expect(ClaudeSessions.readTitle(path: dir + "/missing.jsonl") == nil)
    }

    @Test func theProviderJoinsSessionTranscriptAndProcess() async throws {
        let home = tempDir("claude"); defer { try? FileManager.default.removeItem(atPath: home) }
        let start = 1_796_754_246
        let sid = "7c2e9a41-5b3d-4f08-9a6e-1d2c3b4a5f60"
        func session(_ pid: Int, _ procStart: Int, status: String) -> String {
            #"{"pid":\#(pid),"sessionId":"\#(sid)","cwd":"/Users/x","procStart":"\#(ctimeString(procStart))","entrypoint":"claude-vscode","name":"user-3e","nameSource":"derived","status":"\#(status)","statusUpdatedAt":1797502000000,"peerToken":"SECRET"}"#
        }
        write(home + "/sessions/60415.json", session(60415, start, status: "idle"))
        write(home + "/sessions/78109.json", session(78109, start, status: "busy"))            // pid reused by another process
        write(home + "/sessions/60415.abcdef.key", "SECRET-KEY-FILE")                         // never opened
        write(home + "/projects/-Users-x/\(sid).jsonl", "{\"type\":\"ai-title\",\"aiTitle\":\"Example chat prompt\"}\n{\"type\":\"user\"}\n")
        let procs = [proc(60415, "claude", start: start), proc(78109, "claude", start: start + 9999)]
        let out = await ClaudeProvider(sessionsDir: home + "/sessions", projectsDir: home + "/projects").refresh(IdentityContext(snapshot: snap(procs)))
        let id = try #require(out.identities[60415])
        #expect(id.title == "Example chat prompt" && id.kind == .claude && id.status == "idle")
        #expect(id.source == "from Claude Code session file" && id.groupKey == sid)
        #expect(id.subtitle?.contains("in VS Code") == true)
        #expect(out.identities[78109] == nil)
        let all = "\(out)"
        #expect(!all.contains("SECRET"))
    }

    @Test func aSessionWithoutATranscriptFallsBackToThePlainName() async throws {
        let home = tempDir("claude2"); defer { try? FileManager.default.removeItem(atPath: home) }
        let start = 1_796_754_246
        write(home + "/sessions/7.json", #"{"pid":7,"sessionId":"abc-123","procStart":"\#(ctimeString(start))","name":"user-3e","nameSource":"derived","status":"idle"}"#)
        try FileManager.default.createDirectory(atPath: home + "/projects", withIntermediateDirectories: true)
        let out = await ClaudeProvider(sessionsDir: home + "/sessions", projectsDir: home + "/projects").refresh(IdentityContext(snapshot: snap([proc(7, "claude", start: start)])))
        #expect(out.identities[7]?.title == "Claude Code session")
    }

    @Test func aTitleIsReadAgainAtMostOncePerInterval() async throws {
        let home = tempDir("claude3"); defer { try? FileManager.default.removeItem(atPath: home) }
        let start = 1_796_754_246
        let sid = "abc-123"
        write(home + "/sessions/7.json", #"{"pid":7,"sessionId":"\#(sid)","procStart":"\#(ctimeString(start))","status":"idle"}"#)
        let tr = home + "/projects/p/\(sid).jsonl"
        write(tr, "{\"type\":\"ai-title\",\"aiTitle\":\"One\"}\n")
        let prov = ClaudeProvider(sessionsDir: home + "/sessions", projectsDir: home + "/projects", titleEvery: 60)
        let ctx = IdentityContext(snapshot: snap([proc(7, "claude", start: start)]), now: Date())
        #expect(await prov.refresh(ctx).identities[7]?.title == "One")
        write(tr, "{\"type\":\"ai-title\",\"aiTitle\":\"One\"}\n{\"type\":\"ai-title\",\"aiTitle\":\"Two\"}\n")
        var soon = ctx; soon.now = ctx.now.addingTimeInterval(30)
        #expect(await prov.refresh(soon).identities[7]?.title == "One")          // under 60 s: not read again
        var later = ctx; later.now = ctx.now.addingTimeInterval(61)
        #expect(await prov.refresh(later).identities[7]?.title == "Two")
    }
}

// MARK: git, args

@Suite struct GitArgsTests {
    @Test func mainRepoAndBranch() throws {
        let d = tempDir("git"); defer { try? FileManager.default.removeItem(atPath: d) }
        write(d + "/my-web/.git/HEAD", "ref: refs/heads/main\n")
        try FileManager.default.createDirectory(atPath: d + "/my-web/src/deep", withIntermediateDirectories: true)
        let g = try #require(GitInfo.find(from: d + "/my-web/src/deep"))
        #expect(g.repo == "my-web" && g.worktree == nil && g.branch == "main" && g.label == "my-web")
    }

    @Test func linkedWorktreeRelativeAndAbsolute() throws {
        let d = tempDir("wt"); defer { try? FileManager.default.removeItem(atPath: d) }
        let common = d + "/my-web/.git"
        write(common + "/HEAD", "ref: refs/heads/main\n")
        write(common + "/worktrees/fix-login/HEAD", "ref: refs/heads/feat/fix-login2\n")
        write(common + "/worktrees/fix-login/commondir", "../..\n")
        write(d + "/wt/fix-login/.git", "gitdir: \(common)/worktrees/fix-login\n")
        let g = try #require(GitInfo.find(from: d + "/wt/fix-login"))
        #expect(g.repo == "my-web" && g.worktree == "fix-login" && g.branch == "feat/fix-login2")
        #expect(g.label == "my-web (worktree fix-login)")
        #expect(g.labelWithBranch == "my-web (worktree fix-login, feat/fix-login2)")
        // relative gitdir
        write(d + "/rel/.git", "gitdir: ../my-web/.git/worktrees/fix-login\n")
        #expect(GitInfo.find(from: d + "/rel")?.worktree == "fix-login")
    }

    @Test func detachedHeadAndNoRepo() throws {
        let d = tempDir("det"); defer { try? FileManager.default.removeItem(atPath: d) }
        write(d + "/r/.git/HEAD", "0123456789abcdef0123456789abcdef01234567\n")
        #expect(GitInfo.find(from: d + "/r")?.branch == "detached at 0123456")
        try FileManager.default.createDirectory(atPath: d + "/plain", withIntermediateDirectories: true)
        #expect(GitInfo.find(from: d + "/plain") == nil)
        #expect(GitInfo.find(from: "/") == nil)
        #expect(GitInfo.find(from: NSHomeDirectory()) == nil)
    }

    @Test func nodeScripts() {
        func t(_ a: [String]) -> ArgsIdentity.Tool? { ArgsIdentity.tool(args: a) }
        #expect(t(["node", "/w/node_modules/eslint/bin/eslint.js", "."])?.name == "eslint")
        #expect(t(["/usr/local/bin/node", "/w/node_modules/.bin/vitest", "run"])?.name == "vitest")
        #expect(t(["node", "--enable-source-maps", "dist/main"]) == .init(name: "main", runtime: "node", generic: true))
        #expect(t(["node", "-r", "ts-node/register", "--inspect", "src/worker.ts"])?.name == "worker")
        #expect(t(["node", "/w/node_modules/@nestjs/cli/bin/nest.js", "start"])?.name == "cli")
        #expect(t(["node", "-e", "console.log(1)"])?.name == "inline script")
        #expect(t(["node"]) == nil)
        #expect(t(["/bin/zsh", "-c", "x"]) == nil)
    }

    @Test func pythonAndJava() {
        func t(_ a: [String]) -> ArgsIdentity.Tool? { ArgsIdentity.tool(args: a) }
        #expect(t(["python3.12", "-m", "http.server", "8000"])?.name == "http.server")
        #expect(t(["python3", "-u", "/x/train.py"])?.name == "train")
        #expect(t(["python3", "-c", "print(1)"])?.name == "inline script")
        #expect(t(["java", "-Xmx2g", "-jar", "/x/app-1.2.jar"])?.name == "app-1.2")
        #expect(t(["java", "-cp", "a:b", "-Dx=1", "com.acme.Server"])?.name == "Server")
    }

    @Test func secretsAreRedacted() {
        let r = ArgsIdentity.redact(["node", "x.js", "--token", "abc123", "--api-key=zzz", "--port", "3000", "DB_PASSWORD=hunter2",
                                     "https://user:pw123@host/path", "sk-abcdefghijklmnop", String(repeating: "a", count: 45), "--name", "web"])
        let line = r.joined(separator: " ")
        for leak in ["abc123", "zzz", "hunter2", "pw123", "sk-abcdefghijklmnop"] { #expect(!line.contains(leak)) }
        #expect(line.contains("--port 3000") && line.contains("--name web") && line.contains("user:") && line.contains("x.js"))
        #expect(!line.contains(String(repeating: "a", count: 45)))
    }

    @Test func theToolProviderNamesAServerByProjectAndPorts() async throws {
        let d = tempDir("tp"); defer { try? FileManager.default.removeItem(atPath: d) }
        write(d + "/be-cc-local-test/.git/HEAD", "ref: refs/heads/fix/x\n")
        let p = proc(100, "node", path: "/usr/local/bin/node", cwd: d + "/be-cc-local-test", ports: [3000])
        let e = proc(101, "node", path: "/usr/local/bin/node", cwd: nil)
        let prov = ToolProvider(argsReader: { pid in pid == 100 ? ["node", "--enable-source-maps", "dist/main", "--token", "S3CR3T"] : ["node", "/w/node_modules/eslint/bin/eslint.js", "."] })
        let out = await prov.refresh(IdentityContext(snapshot: snap([p, e])))
        let a = try #require(out.identities[100])
        #expect(a.title == "be-cc-local-test" && a.ports == [3000] && a.branch == "fix/x")
        #expect(a.subtitle?.contains(":3000") == true)
        #expect(a.command?.contains("S3CR3T") == false && a.command?.contains("dist/main") == true)
        #expect(out.identities[101]?.title == "eslint")
    }
}

// MARK: idle, growth

@Suite struct IdleGrowthTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func claudeIdleUsesTheStatusFile() throws {
        let since = now.addingTimeInterval(-120 * 3600)
        let i = try #require(IdleRule.evaluate(footprint: 450 << 20, claudeStatus: "idle", claudeSince: since, quietSince: nil, now: now))
        #expect(i.headline(now: now) == "idle 120 h" && i.bytes == 450 << 20)
        #expect(IdleRule.evaluate(footprint: 450 << 20, claudeStatus: "busy", claudeSince: since, quietSince: since, now: now) == nil)
        #expect(IdleRule.evaluate(footprint: 450 << 20, claudeStatus: "idle", claudeSince: now.addingTimeInterval(-600), quietSince: nil, now: now) == nil)
        #expect(IdleRule.evaluate(footprint: 450 << 20, claudeStatus: "waiting", claudeSince: since, quietSince: nil, now: now)?.headline(now: now) == "waiting 120 h")
    }

    @Test func otherProcessesNeedThirtyQuietMinutesAndWeight() {
        #expect(IdleRule.evaluate(footprint: 300 << 20, claudeStatus: nil, claudeSince: nil, quietSince: now.addingTimeInterval(-31 * 60), now: now) != nil)
        #expect(IdleRule.evaluate(footprint: 300 << 20, claudeStatus: nil, claudeSince: nil, quietSince: now.addingTimeInterval(-29 * 60), now: now) == nil)
        #expect(IdleRule.evaluate(footprint: 100 << 20, claudeStatus: nil, claudeSince: nil, quietSince: now.addingTimeInterval(-9 * 3600), now: now) == nil)
        #expect(IdleRule.evaluate(footprint: 300 << 20, claudeStatus: nil, claudeSince: nil, quietSince: nil, now: now) == nil)
    }

    @Test func eligibility() {
        let me = getuid()
        #expect(IdleRule.eligible(path: "/usr/local/bin/node", uid: me, ownUID: me, named: false) == false)   // /usr/
        #expect(IdleRule.eligible(path: "/Users/x/bin/devserver", uid: me, ownUID: me, named: false))
        #expect(IdleRule.eligible(path: "/Applications/Chrome.app/Contents/Helper", uid: me, ownUID: me, named: false) == false)
        #expect(IdleRule.eligible(path: "/Applications/Code.app/Contents/Helper", uid: me, ownUID: me, named: true))
        #expect(IdleRule.eligible(path: "/Users/x/bin/devserver", uid: 0, ownUID: me, named: true) == false)
        #expect(IdleRule.eligible(path: "/System/Library/x", uid: me, ownUID: me, named: true) == false)
    }

    private func ring(_ f: (Int) -> Double, n: Int = 60) -> [(t: TimeInterval, bytes: UInt64)] {
        (0..<n).map { (t: TimeInterval($0 * 30), bytes: UInt64(max(0, f($0)) * 1_048_576)) }
    }

    @Test func steadyGrowthIsFlagged() throws {
        let g = try #require(GrowthRule.evaluate(ring { 500 + Double($0) * 4 }))      // 8 MB/min
        #expect(abs(g.mbPerMin - 8) < 0.5 && g.text.hasPrefix("growing about 8 MB/min"))
        #expect(!g.text.lowercased().contains("leak"))
    }

    @Test func noiseSpikesAndFlatLinesAreNot() {
        #expect(GrowthRule.evaluate(ring { _ in 500 }) == nil)
        #expect(GrowthRule.evaluate(ring { 500 + Double(($0 * 7919) % 13) }) == nil)                  // jitter
        #expect(GrowthRule.evaluate(ring { $0 < 30 ? 500 : 900 }) == nil)                              // one jump, then flat
        #expect(GrowthRule.evaluate(ring { 500 + Double($0) * 4 }) != nil)
        #expect(GrowthRule.evaluate(ring({ 500 + Double($0) * 4 }, n: 10)) == nil)                     // too few samples
        #expect(GrowthRule.evaluate(ring { 900 - Double($0) * 4 }) == nil)                             // shrinking
        #expect(GrowthRule.evaluate(ring { 500 + Double($0) * 0.3 }) == nil)                           // 0.6 MB/min: slow
    }

    @Test func theTrackerSeesQuietAndActive() {
        let t = InsightTracker()
        let p0 = proc(1, "a", cpuNs: 1_000_000_000)
        _ = t.update([p0], now: now)
        // 30 s later: 20 ms of CPU, quiet
        var r = t.update([proc(1, "a", cpuNs: 1_020_000_000)], now: now.addingTimeInterval(30))
        #expect(r[1]?.quietSince == now)
        // 30 s later: 2 s of CPU: active, quiet time restarts
        r = t.update([proc(1, "a", cpuNs: 3_020_000_000)], now: now.addingTimeInterval(60))
        #expect(r[1]?.quietSince == now.addingTimeInterval(60))
        // a new process with the same pid starts fresh
        r = t.update([proc(1, "b", start: 1_700_000_999, cpuNs: 9)], now: now.addingTimeInterval(90))
        #expect(r[1]?.quietSince == now.addingTimeInterval(90))
        // small processes are not tracked
        #expect(t.update([proc(2, "tiny", fp: 10 << 20)], now: now)[2] == nil)
    }
}

// MARK: docker, vscode

private let dockerSample = """
{"BlockIO":"0B / 0B","CPUPerc":"0.50%","Container":"a1","ID":"a1","MemPerc":"1.98%","MemUsage":"155.9MiB / 7.668GiB","Name":"my-postgres","NetIO":"1kB / 1kB","PIDs":"9"}
{"BlockIO":"0B / 0B","CPUPerc":"0.10%","Container":"b2","ID":"b2","MemPerc":"1.8%","MemUsage":"137.9MiB / 7.668GiB","Name":"localstack","NetIO":"1kB / 1kB","PIDs":"30"}
{"Name":"redis","MemUsage":"9.8MiB / 7.668GiB"}
{"Name":"tiny","MemUsage":"512kB / 7.668GiB"}
not json at all
{"Name":"broken","MemUsage":"???"}
"""

private let codeStatusSample = """
Version:          Code 1.149.0 (fd90a6deb021003d28f232fd2199a70348aa3d28, 2026-12-01T22:46:00Z)
Memory (System):  36.00GB (0.16GB free)
CPU %\tMem MB\t   PID\tProcess
    3\t99747694872\t 16036\tcode
    0\t28499341392\t 16039\t   gpu-process
    0\t185245719048\t 16041\t   window [1] (Release planning … — user)
    0\t14249670696\t 16049\t   pty-host
    0\t     0\t 16065\t     /bin/zsh -il
    5\t170996048352\t 16050\t   extension-host [1]
    0\t14249670696\t 16949\t     electron-nodejs (languageserver.js)
    0\t99747694872\t 26094\t     /Users/x/.vscode/extensions/anthropic.claude-code-2.1.339-darwin-arm64/resources/native-binary/claude --output-format stream-json
    0\t14249670696\t 16060\t   shared-process
    0\t783731888279\t 16061\t   file-watcher [1]

Workspace Stats:
|  Window (Release planning)
"""

@Suite struct DockerVSCodeTests {
    @Test func dockerUnits() {
        #expect(DockerStats.parseBytes("155.9MiB / 7.668GiB") == UInt64(155.9 * 1_048_576))
        #expect(DockerStats.parseBytes("1.5GiB") == UInt64(1.5 * 1_073_741_824))
        #expect(DockerStats.parseBytes("512kB") == 512_000)
        #expect(DockerStats.parseBytes("0B") == 0)
        #expect(DockerStats.parseBytes("??") == nil)
    }

    @Test func dockerStatsLinesAndTheMessage() {
        let c = DockerStats.parse(dockerSample)
        #expect(c.map(\.name) == ["my-postgres", "localstack", "redis", "tiny"])
        let r = DockerReport(vmPid: 1, vmBytes: UInt64(2.3 * 1_073_741_824), containers: c)
        #expect(r.headline.hasPrefix("Docker VM 2.3 GB \u{00B7} containers use about 304 MB: my-postgres 156 MB, localstack 138 MB, redis 9.8 MB and 1 more"))
        #expect(r.headline.hasSuffix("the rest is VM cache"))
        #expect(DockerReport(vmPid: 1, vmBytes: 2 << 30, containers: []).breakdown().contains("no containers"))
    }

    @Test func dockerIsNotAskedWhenItIsNotRunning() async {
        let asked = Box()
        let prov = DockerProvider(run: { _, _, _ in asked.n += 1; return dockerSample }, socketExists: { true })
        // no VM process: nothing is run
        let none = await prov.refresh(IdentityContext(snapshot: snap([proc(1, "node")])))
        #expect(none.identities.isEmpty && none.docker == nil && asked.n == 0)
        // VM process whose responsible app is not Docker: nothing is run
        let other = await prov.refresh(IdentityContext(snapshot: snap([proc(2, "vm", path: "/System/x/com.apple.Virtualization.VirtualMachine", responsible: 1)])))
        #expect(other.docker == nil && asked.n == 0)
    }

    @Test func dockerVMGetsABreakdownWhenItRuns() async throws {
        guard DockerStats.cliPath() != nil else { return }      // the CLI path check is part of the rule
        let vm = proc(3824, "com.apple.Virtualization.VirtualMachine", path: "/System/Library/Frameworks/Virtualization.framework/XPCServices/com.apple.Virtualization.VirtualMachine.xpc/Contents/MacOS/com.apple.Virtualization.VirtualMachine",
                      fp: 2 << 30, responsible: 95759)
        let backend = proc(95759, "com.docker.backend", path: "/Applications/Docker.app/Contents/MacOS/com.docker.backend")
        let prov = DockerProvider(run: { _, args, _ in args.first == "stats" ? dockerSample : nil }, socketExists: { true })
        let out = await prov.refresh(IdentityContext(snapshot: snap([vm, backend])))
        let id = try #require(out.identities[3824])
        #expect(id.title == "Docker VM" && id.subtitle?.contains("my-postgres") == true && out.docker?.containers.count == 4)
        let down = await DockerProvider(run: { _, _, _ in nil }, socketExists: { true }).refresh(IdentityContext(snapshot: snap([vm, backend])))
        #expect(down.identities.isEmpty)
        let nosock = await DockerProvider(run: { _, _, _ in dockerSample }, socketExists: { false }).refresh(IdentityContext(snapshot: snap([vm, backend])))
        #expect(nosock.identities.isEmpty)
    }

    @Test func codeStatusRoles() {
        let r = Dictionary(uniqueKeysWithValues: VSCodeStatus.parse(codeStatusSample).map { ($0.pid, $0) })
        #expect(r[16061]?.role == "file watcher [1]")
        #expect(r[16050]?.role == "extension host [1]")
        #expect(r[16049]?.role == "terminal host")
        #expect(r[16060]?.role == "shared process")
        #expect(r[16041]?.role == "window [1]" && r[16041]?.detail?.hasPrefix("Release planning") == true)
        #expect(r[16949]?.role == "language server" && r[16949]?.detail == "languageserver.js")
        #expect(r[16036]?.role == "main process")
        #expect(r[16065] == nil && r[26094] == nil)           // plain command lines are left to the other providers
        #expect(VSCodeStatus.parse("garbage\nmore").isEmpty)
    }

    @Test func theWatcherTipOnlyAboveOneGB() async throws {
        let code = proc(16036, "Code", path: "/Applications/Visual Studio Code.app/Contents/MacOS/Code")
        let big = proc(16061, "Code Helper", fp: 2400 << 20), small = proc(16060, "Code Helper", fp: 300 << 20)
        let prov = VSCodeProvider(run: { _, args, _ in args == ["--status"] ? codeStatusSample : nil })
        guard VSCodeStatus.cliPath(runningAppPath: "/Applications/Visual Studio Code.app") != nil else { return }
        let out = await prov.refresh(IdentityContext(snapshot: snap([code, big, small])))
        #expect(out.identities[16061]?.title == "VS Code \u{00B7} file watcher [1]")
        #expect(out.identities[16061]?.tip == "VS Code is watching a very large folder; files.watcherExclude can shrink this")
        #expect(out.identities[16060]?.tip == nil)
        // VS Code not running: the CLI is not called
        let calls = Box()
        let idle = await VSCodeProvider(run: { _, _, _ in calls.n += 1; return codeStatusSample }).refresh(IdentityContext(snapshot: snap([big])))
        #expect(idle.identities.isEmpty && calls.n == 0)
    }
}

final class Box: @unchecked Sendable { var n = 0 }

// MARK: the store

@Suite struct IdentityStoreTests {
    @Test func higherPriorityWinsAndAReusedPidGetsNothing() {
        let store = IdentityStore(providers: [ClaudeProvider(sessionsDir: "/nonexistent", projectsDir: "/nonexistent"), ToolProvider(argsReader: { _ in nil })])
        let p = proc(10, "node")
        store.ingest(snap([p]))
        store.store("tool", [10: ProcessIdentity(kind: .tool, title: "eslint", source: "x", startSec: p.startSec)], docker: nil, clearDocker: false)
        #expect(store.view().identity(pid: 10, startSec: p.startSec)?.title == "eslint")
        store.store("claude", [10: ProcessIdentity(kind: .claude, title: "My session", source: "y", startSec: p.startSec)], docker: nil, clearDocker: false)
        #expect(store.view().identity(pid: 10, startSec: p.startSec)?.title == "My session")
        #expect(store.view().identity(pid: 10, startSec: p.startSec + 5000) == nil)       // pid reused
        store.store("claude", [:], docker: nil, clearDocker: false)
        #expect(store.view().identity(pid: 10, startSec: p.startSec)?.title == "eslint")
    }

    @Test func idleHeavyCountsASharedSessionOnce() {
        let store = IdentityStore(providers: [])
        let now = Date()
        let a = proc(60415, "claude", path: "/Users/x/.vscode/extensions/claude", fp: 500 << 20)
        let b = proc(78109, "claude", path: "/Users/x/.local/bin/claude", fp: 300 << 20)
        store.ingest(snap([a, b]))
        let since = now.addingTimeInterval(-3600 * 5)
        func ident(_ p: ProcessRecord) -> ProcessIdentity {
            ProcessIdentity(kind: .claude, title: "Same session", source: "s", status: "idle", idleSince: since, groupKey: "sid-1", startSec: p.startSec)
        }
        store.store("claude", [60415: ident(a), 78109: ident(b)], docker: nil, clearDocker: false)
        // let the tracker see both pids once
        let t = InsightTracker()
        _ = t.update([a, b], now: now)
        store.testSetQuiet(t.update([a, b], now: now.addingTimeInterval(30)))
        store.rebuild()
        let v = store.view()
        #expect(v.insights.idle.count == 1 && v.insights.idleBytes == 800 << 20)
        #expect(v.idle(pid: 60415)?.bytes == 500 << 20)
        #expect(v.insights.growing.isEmpty)
        #expect(v.insightText(pid: 60415, identity: ident(a))?.contains("quit frees about 500 MB") == true)
    }

    @Test func aProviderRunsOnlyWhileItsSettingIsOn() async {
        let key = "identity.claude"
        let old = UserDefaults.standard.object(forKey: key)
        defer { if let old { UserDefaults.standard.set(old, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) } }
        let calls = Box()
        struct P: IdentityProvider {
            let id = "claude"; let setting = IdentitySource.claude; let cadence = 1.0; let onlyWhileHeavyPageVisible = false; let box: Box
            func refresh(_ ctx: IdentityContext) async -> IdentityResult { box.n += 1; return IdentityResult() }
        }
        let store = IdentityStore(providers: [P(box: calls)])
        store.ingest(snap([proc(1, "x")]))
        IdentitySettings.set(.claude, false)
        await store.runOnce(P(box: calls))
        #expect(calls.n == 0)
        IdentitySettings.set(.claude, true)
        await store.runOnce(P(box: calls))
        #expect(calls.n == 1)
    }

    @Test func pageBoundProvidersWaitForTheirPage() async {
        let calls = Box()
        struct P: IdentityProvider {
            let id = "docker"; let setting = IdentitySource.docker; let cadence = 1.0; let onlyWhileHeavyPageVisible = true; let box: Box
            func refresh(_ ctx: IdentityContext) async -> IdentityResult { box.n += 1; return IdentityResult() }
        }
        let store = IdentityStore(providers: [P(box: calls)])
        store.ingest(snap([proc(1, "x")]))
        await store.runOnce(P(box: calls)); #expect(calls.n == 0)
        store.setHeavyPageVisible(true)
        await store.runOnce(P(box: calls)); #expect(calls.n == 1)
    }
}

// MARK: second line of "Using the most" and Project / Task grouping

private func mp(_ pid: Int32, _ name: String, ppid: Int32 = 1, mb: UInt64, cpu: Double = 0) -> ProcessRecord {
    ProcessRecord(id: "\(pid)-1", pid: pid, ppid: ppid, uid: getuid(), name: name, path: "/Applications/\(name).app/x", startSec: 1,
                  groupID: "g", source: .own, footprint: mb << 20, cpuCores: cpu)
}
private func ident(_ kind: IdentityKind, _ title: String, key: String? = nil, repo: String? = nil, worktree: String? = nil,
                   branch: String? = nil, project: String? = nil) -> ProcessIdentity {
    ProcessIdentity(kind: kind, title: title, source: "test", project: project ?? repo, branch: branch, groupKey: key,
                    repo: repo, worktree: worktree, startSec: 1)
}
private func view(_ m: [Int32: ProcessIdentity]) -> IdentityView { var v = IdentityView(); v.identities = m; return v }
private func fmtMB(_ v: Double) -> String { String(format: "%.0f MB", v / 1_048_576) }

@Suite struct IdentityRollupTests {
    @Test func namesTheBiggestPartsAndSumsSameLabels() {
        let g = GroupRecord(id: "code", name: "Code", kind: .app, processes: [
            mp(10, "Code", mb: 3000), mp(11, "Code Helper", mb: 517), mp(12, "Code Helper", mb: 1200), mp(13, "Code Helper", mb: 1200), mp(14, "Code Helper", mb: 10)])
        let v = view([11: ident(.claude, "Example chat prompt", key: "s1"), 12: ident(.vscode, "file watcher"),
                      13: ident(.vscode, "file watcher"), 14: ident(.vscode, "tiny")])
        let parts = IdentityRollup.contributors(of: g, ids: v, metric: .memory)
        #expect(parts.map(\.title) == ["file watcher", "Example chat prompt"])      // the 10 MB part is under the floor, the unnamed 3000 MB is not a part
        #expect(parts[0].value == Double(2400 << 20) && parts[0].count == 2)
        #expect(IdentityRollup.line(parts, format: fmtMB) == "file watcher 2400 MB \u{00B7} Example chat prompt 517 MB")
        #expect(IdentityRollup.list(parts, format: fmtMB).contains("file watcher (2)  2400 MB"))
    }

    @Test func onlyTwoOnTheLineAndTitlesAreCut() {
        let g = GroupRecord(id: "x", name: "X", kind: .app, processes: (1...4).map { mp(Int32($0), "p", mb: UInt64(100 * $0)) })
        let v = view(Dictionary(uniqueKeysWithValues: (1...4).map { (Int32($0), ident(.tool, String(repeating: "a", count: 60) + "\($0)")) }))
        let parts = IdentityRollup.contributors(of: g, ids: v, metric: .memory)
        let line = IdentityRollup.line(parts, format: fmtMB)
        #expect(line.components(separatedBy: " \u{00B7} ").count == 2)
        #expect(line.contains("\u{2026}") && !line.contains("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))
        #expect(IdentityRollup.list(parts, limit: 3, format: fmtMB).hasSuffix("and 1 more"))
    }

    @Test func nothingNamedMeansNoLine() {
        let g = GroupRecord(id: "x", name: "X", kind: .app, processes: [mp(1, "p", mb: 900)])
        #expect(IdentityRollup.contributors(of: g, ids: IdentityView(), metric: .memory).isEmpty)
        #expect(IdentityRollup.contributors(of: g, ids: view([2: ident(.tool, "other")]), metric: .memory).isEmpty)
        #expect(IdentityRollup.line([], format: fmtMB) == "")
    }

    @Test func cpuUsesCoresAndItsOwnFloor() {
        let g = GroupRecord(id: "x", name: "X", kind: .app, processes: [mp(1, "a", mb: 10, cpu: 0.5), mp(2, "b", mb: 10, cpu: 0.001)])
        let parts = IdentityRollup.contributors(of: g, ids: view([1: ident(.tool, "vite"), 2: ident(.tool, "idle")]), metric: .cpu)
        #expect(parts.map(\.title) == ["vite"])
    }
}

@Suite struct RegroupTests {
    // Code: window 10 (VS Code), Claude session in a terminal 20 with children 21 (bash) and 22 (node, other app group);
    // two dev tools in repo "web" worktree "wt" (30 vite, child 31); a tool in repo "web" main tree (40); an unrelated process (50).
    private func fixture() -> ([GroupRecord], IdentityView) {
        let code = GroupRecord(id: "code", name: "Code", kind: .app, bundlePath: "/Applications/Code.app", processes: [mp(10, "Code", mb: 500), mp(30, "node", ppid: 10, mb: 700), mp(31, "esbuild", ppid: 30, mb: 80)])
        let term = GroupRecord(id: "term", name: "Terminal", kind: .app, bundlePath: "/Applications/Terminal.app", processes: [mp(20, "claude", mb: 900), mp(21, "zsh", ppid: 20, mb: 5)])
        let other = GroupRecord(id: "other", name: "Other", kind: .other, processes: [mp(22, "node", ppid: 21, mb: 300), mp(40, "node", mb: 200), mp(50, "foo", mb: 50)])
        let v = view([20: ident(.claude, "Release planning", key: "sess", repo: "web", worktree: "wt", branch: "feat/x"),
                      30: ident(.tool, "vite", repo: "web", worktree: "wt", branch: "feat/x", project: "web (worktree wt)"),
                      40: ident(.tool, "eslint", repo: "web", branch: "main"),
                      10: ident(.vscode, "window")])
        return ([code, term, other], v)
    }

    @Test func appModeChangesNothing() {
        let (g, v) = fixture()
        let r = Regroup.groups(g, mode: .app, ids: v)
        #expect(r.groups.map(\.id) == g.map(\.id) && r.leads.isEmpty)
    }

    @Test func groupSparklineLeavesOutProcessesThatMovedAway() throws {
        var (g, v) = fixture()
        for i in g.indices { g[i].cpuHistory = [Float](repeating: Float(g[i].cpuCores ?? 0), count: 5) }
        var h = RegroupHistory()
        var r = Regroup.groups(g, mode: .task, ids: v)
        for _ in 0..<3 { r = Regroup.groups(g, mode: .task, ids: v); h.apply(&r.groups, original: g) }
        let s = try #require(r.groups.first { $0.id == "task:claude:sess" })
        let sumNow = s.processes.reduce(0.0) { $0 + ($1.cpuCores ?? 0) }
        #expect(s.cpuHistory.count == 3)                                  // only what the rings cover
        #expect(s.cpuHistory.allSatisfy { abs(Double($0) - sumNow) < 0.001 })
        // every app group that gave processes away: its history is its own minus theirs
        for out in r.groups where !out.id.hasPrefix("task:") {
            guard let o = g.first(where: { $0.id == out.id }), o.processes.count != out.processes.count else { continue }
            let moved = o.processes.filter { p in !out.processes.contains { $0.pid == p.pid } }.reduce(0.0) { $0 + ($1.cpuCores ?? 0) }
            let want = max(0, (o.cpuCores ?? 0) - moved)
            #expect(out.cpuHistory.allSatisfy { abs(Double($0) - want) < 0.001 })
            #expect(out.cpuHistory.count <= 3)
        }
        // the first sample after grouping turns on has no rings for the moved processes: nothing is drawn rather than a wrong line
        var fresh = RegroupHistory(); var r2 = Regroup.groups(g, mode: .task, ids: v); fresh.apply(&r2.groups, original: g)
        #expect(r2.groups.filter { !$0.id.hasPrefix("task:") && $0.cpuHistory.count > 1 }.isEmpty)
    }

    @Test func taskModeMakesASessionGroupWithItsDescendants() throws {
        let (g, v) = fixture()
        let r = Regroup.groups(g, mode: .task, ids: v)
        let s = try #require(r.groups.first { $0.id == "task:claude:sess" })
        #expect(s.name == "Release planning")
        #expect(Set(s.processes.map(\.pid)) == [20, 21, 22])               // the shell and the node it started, from two other app groups
        #expect(s.footprint == UInt64(900 + 5 + 300) << 20)
        #expect(s.detail?.hasPrefix("Claude Code session") == true)
        #expect(s.bundlePath == "/Applications/Terminal.app")
        #expect(r.leads["task:claude:sess"] == "20-1")
        let t = try #require(r.groups.first { $0.id == "task:tool:web (worktree wt)" })
        #expect(Set(t.processes.map(\.pid)) == [30, 31])                   // dev server + its child, by worktree
        #expect(r.groups.contains { $0.id == "task:tool:web" })           // the main tree is another task
    }

    @Test func theRestStaysInItsAppWithRightSums() throws {
        let (g, v) = fixture()
        let r = Regroup.groups(g, mode: .task, ids: v)
        let code = try #require(r.groups.first { $0.id == "code" })
        #expect(code.processes.map(\.pid) == [10] && code.footprint == 500 << 20)
        #expect(r.groups.first { $0.id == "term" } == nil)                 // all its processes moved
        let other = try #require(r.groups.first { $0.id == "other" })
        #expect(other.processes.map(\.pid) == [50])
        // every process appears exactly once
        #expect(r.groups.flatMap(\.processes).map(\.pid).sorted() == [10, 20, 21, 22, 30, 31, 40, 50])
        let total = r.groups.reduce(UInt64(0)) { $0 + ($1.footprint ?? 0) }
        let expectedMB: UInt64 = 500 + 700 + 80 + 900 + 5 + 300 + 200 + 50
        #expect(total == expectedMB << 20)
    }

    @Test func projectModeGroupsByRepoAcrossWorktrees() throws {
        let (g, v) = fixture()
        let r = Regroup.groups(g, mode: .project, ids: v)
        let web = try #require(r.groups.first { $0.id == "proj:repo:web" })
        #expect(web.name == "web")
        #expect(Set(web.processes.map(\.pid)) == [20, 21, 22, 30, 31, 40])
        #expect(web.detail == "Project \u{00B7} worktree wt \u{00B7} feat/x, main")
        #expect(r.groups.filter { $0.id.hasPrefix("proj:") }.count == 1)
    }

    @Test func staleIdentityIsIgnoredAndNoIdentitiesMeansNoGroups() {
        let (g, _) = fixture()
        var i = ident(.claude, "old", key: "k"); i.startSec = 999
        #expect(Regroup.groups(g, mode: .task, ids: view([20: i])).groups.map(\.id) == g.map(\.id))   // pid reused: no stranger label
        #expect(Regroup.groups(g, mode: .task, ids: IdentityView()).groups.map(\.id) == g.map(\.id))
    }
}
