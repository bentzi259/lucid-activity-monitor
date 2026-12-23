import Foundation
import Darwin

/// One Claude Code session file: ~/.claude/sessions/<pid>.json (an internal format; every field is optional
/// except pid and sessionId, and a file that does not parse is simply ignored).
public struct ClaudeSession: Sendable, Equatable {
    public var pid: Int32
    public var sessionId: String
    public var cwd: String?
    public var entrypoint: String?
    public var name: String?
    public var nameSource: String?
    public var status: String?
    public var updatedAt: Date?
    public var statusUpdatedAt: Date?
    /// "Tue Dec  8 18:24:06 2026": when the process started, as Claude Code wrote it.
    public var procStart: String?

    /// When the status last changed (idle and waiting sessions only: a busy one has no "idle since").
    public var idleSince: Date? {
        guard let s = status, s != "busy" else { return nil }
        return statusUpdatedAt ?? updatedAt
    }
}

public enum ClaudeSessions {
    public static var sessionsDir: String { NSHomeDirectory() + "/.claude/sessions" }
    public static var projectsDir: String { NSHomeDirectory() + "/.claude/projects" }

    // MARK: session file

    public static func parseSession(_ data: Data) -> ClaudeSession? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let pid = (o["pid"] as? NSNumber)?.int32Value, pid > 0,
              let sid = o["sessionId"] as? String, isSafeID(sid) else { return nil }
        func date(_ k: String) -> Date? { (o[k] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) } }
        return ClaudeSession(pid: pid, sessionId: sid, cwd: o["cwd"] as? String, entrypoint: o["entrypoint"] as? String,
                             name: o["name"] as? String, nameSource: o["nameSource"] as? String, status: o["status"] as? String,
                             updatedAt: date("updatedAt"), statusUpdatedAt: date("statusUpdatedAt"), procStart: o["procStart"] as? String)
    }

    /// A session id becomes part of a file name: letters, digits and dashes only.
    static func isSafeID(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 80 && s.allSatisfy { $0.isHexDigit || $0 == "-" || $0.isLetter || $0.isNumber }
    }

    /// "Tue Dec  8 18:24:06 2026" to unix seconds. Claude Code writes it in UTC; `utc: false` reads it as local
    /// time, for a file written under another setting.
    public static func parseProcStart(_ s: String, utc: Bool = true) -> Int? {
        var t = tm()
        let ok = s.withCString { strptime($0, "%a %b %e %H:%M:%S %Y", &t) } != nil
        guard ok else { return nil }
        t.tm_isdst = -1
        let r = utc ? timegm(&t) : mktime(&t)
        return r == -1 ? nil : Int(r)
    }

    /// pid reuse: the session file belongs to the process only when its start time is the process's own
    /// (read as UTC or as local time). A file with no readable start time is not trusted.
    public static func matches(_ s: ClaudeSession, processStartSec: Int) -> Bool {
        guard let ps = s.procStart else { return false }
        return [true, false].contains { utc in parseProcStart(ps, utc: utc).map { abs($0 - processStartSec) <= 2 } ?? false }
    }

    /// The label of a session whose transcript has no title: the plain name unless it was derived
    /// (nameSource "derived" gives names like "user-3e", which say nothing).
    public static func fallbackTitle(_ s: ClaudeSession) -> String {
        if let n = s.name, let src = s.nameSource, src != "derived", let c = IdentityFormat.cleanTitle(n) { return c }
        return "Claude Code session"
    }

    // MARK: transcript tail

    /// The last aiTitle in a chunk of a transcript (the end of the file). Only lines that carry an "aiTitle"
    /// key and are short are parsed; message lines (long, or with the key only inside text) are never read.
    public static func lastTitle(inTail data: Data) -> String? {
        let needle = Data("\"aiTitle\"".utf8)
        var searchEnd = data.endIndex
        while let r = data.range(of: needle, options: .backwards, in: data.startIndex..<searchEnd) {
            searchEnd = r.lowerBound
            var s = r.lowerBound
            while s > data.startIndex, data[s - 1] != 0x0A { s -= 1 }
            var e = r.upperBound
            while e < data.endIndex, data[e] != 0x0A { e += 1 }
            guard e - s <= 8192 else { continue }
            guard let o = (try? JSONSerialization.jsonObject(with: data.subdata(in: s..<e))) as? [String: Any],
                  let t = o["aiTitle"] as? String else { continue }
            if let type = o["type"] as? String, type != "ai-title" { continue }
            if let c = IdentityFormat.cleanTitle(t) { return c }
        }
        return nil
    }

    public struct TitleRead: Sendable, Equatable {
        public var title: String?
        public var size: UInt64
        public var mtime: Date
    }

    /// Reads only the last `maxBytes` of the file (seek to the end). nil when the file cannot be read.
    public static func readTitle(path: String, maxBytes: Int = 3 << 20) -> TitleRead? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attrs[.size] as? NSNumber)?.uint64Value, let mtime = attrs[.modificationDate] as? Date else { return nil }
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        do { try fh.seek(toOffset: start) } catch { return nil }
        guard let data = try? fh.read(upToCount: maxBytes) else { return nil }
        return TitleRead(title: lastTitle(inTail: data), size: size, mtime: mtime)
    }

    /// ~/.claude/projects/<any folder>/<sessionId>.jsonl
    public static func transcriptPath(sessionId: String, projectsDir: String) -> String? {
        guard isSafeID(sessionId), let dirs = try? FileManager.default.contentsOfDirectory(atPath: projectsDir) else { return nil }
        for d in dirs {
            let p = projectsDir + "/" + d + "/" + sessionId + ".jsonl"
            if FileManager.default.fileExists(atPath: p) { return p }
        }
        return nil
    }

    private static let flagLock = NSLock()
    private nonisolated(unsafe) static var resumeChecked: Bool?

    /// `claude --help` mentions --resume: checked once on a background thread (`verifyResumeFlag`), so the
    /// "resume with" hint is never a guess. nil until the check has run; never blocks the caller.
    public static var resumeFlagVerified: Bool { flagLock.withLock { resumeChecked } ?? false }

    public static func verifyResumeFlag() {
        if flagLock.withLock({ resumeChecked != nil }) { return }
        var ok = false
        let home = NSHomeDirectory()
        for p in [home + "/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        where FileManager.default.isExecutableFile(atPath: p) {
            ok = Subprocess.run(p, ["--help"], timeout: 8)?.contains("--resume") ?? false
            break
        }
        flagLock.withLock { resumeChecked = ok }
    }
}

/// Titles of Claude Code sessions, joined to running processes.
public final class ClaudeProvider: IdentityProvider, @unchecked Sendable {
    public let id = "claude"
    public let setting = IdentitySource.claude
    public let cadence: TimeInterval = 10
    public let onlyWhileHeavyPageVisible = false

    private let sessionsDir: String
    private let projectsDir: String
    private let titleEvery: TimeInterval
    private struct Cached { var title: String?; var size: UInt64; var mtime: Date; var readAt: Date; var path: String? }
    private let lock = NSLock()
    private var cache: [String: Cached] = [:]

    public init(sessionsDir: String = ClaudeSessions.sessionsDir, projectsDir: String = ClaudeSessions.projectsDir, titleEvery: TimeInterval = 60) {
        self.sessionsDir = sessionsDir; self.projectsDir = projectsDir; self.titleEvery = titleEvery
    }

    public func refresh(_ ctx: IdentityContext) async -> IdentityResult {
        let byPid = Dictionary(ctx.snapshot.processes.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: sessionsDir) else { return IdentityResult() }
        var out: [Int32: ProcessIdentity] = [:]
        for n in names where n.hasSuffix(".json") {
            // <pid>.json only: the other files in the folder hold keys and are never opened.
            let stem = String(n.dropLast(5))
            guard let pid = Int32(stem), String(pid) == stem, let proc = byPid[pid],
                  let data = FileManager.default.contents(atPath: sessionsDir + "/" + n),
                  let s = ClaudeSessions.parseSession(data), s.pid == pid,
                  ClaudeSessions.matches(s, processStartSec: proc.startSec) else { continue }
            let title = sessionTitle(s, now: ctx.now) ?? ClaudeSessions.fallbackTitle(s)
            let home = NSHomeDirectory()
            var project: String? = nil
            var branch: String? = nil
            var repo: String? = nil, worktree: String? = nil
            if let cwd = s.cwd, cwd != home, cwd != "/" {
                project = (cwd as NSString).lastPathComponent
                if IdentitySettings.isOn(.git), let g = GitInfo.read(cwd: cwd) { project = g.label; branch = g.branch; repo = g.repo; worktree = g.worktree }
            }
            let where_ = s.entrypoint == "claude-vscode" ? "in VS Code" : (s.entrypoint == "cli" ? "in a terminal" : nil)
            var sub = ["Claude Code"]
            if let w = where_ { sub.append(w) }
            if let st = s.status { sub.append(st) }
            if let p = project { sub.append(p) }
            out[pid] = ProcessIdentity(kind: .claude, title: title, subtitle: sub.joined(separator: " \u{00B7} "),
                                       source: "from Claude Code session file", status: s.status, idleSince: s.idleSince,
                                       project: project, branch: branch, groupKey: s.sessionId, repo: repo, worktree: worktree, startSec: proc.startSec)
        }
        return IdentityResult(identities: out)
    }

    /// The last aiTitle of the transcript; looked up again at most every `titleEvery` seconds per session,
    /// and not at all while the file has not changed. Any failure keeps the last title that was found.
    func sessionTitle(_ s: ClaudeSession, now: Date) -> String? {
        lock.lock()
        let c = cache[s.sessionId]
        lock.unlock()
        if let c, now.timeIntervalSince(c.readAt) < titleEvery { return c.title }
        let path = c?.path ?? ClaudeSessions.transcriptPath(sessionId: s.sessionId, projectsDir: projectsDir)
        var entry = c ?? Cached(title: nil, size: 0, mtime: .distantPast, readAt: now, path: path)
        entry.path = path
        entry.readAt = now
        if let path {
            let attrs = try? FileManager.default.attributesOfItem(atPath: path)
            let size = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
            let mtime = (attrs?[.modificationDate] as? Date) ?? .distantPast
            if c == nil || size != entry.size || mtime != entry.mtime {
                if let r = ClaudeSessions.readTitle(path: path) {
                    if let t = r.title { entry.title = t }
                    entry.size = r.size; entry.mtime = r.mtime
                }
            }
        }
        lock.lock(); cache[s.sessionId] = entry; lock.unlock()
        return entry.title
    }
}
