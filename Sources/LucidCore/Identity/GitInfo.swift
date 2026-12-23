import Foundation

/// Repo, worktree and branch of a folder, read from the .git files directly (no git process).
public struct GitInfo: Sendable, Equatable {
    /// Name of the main repository folder, e.g. "my-web".
    public var repo: String
    /// The folder the process is in, the root of its working tree.
    public var root: String
    /// Name of the linked worktree (the folder name under .git/worktrees), nil in the main working tree.
    public var worktree: String?
    public var branch: String?

    /// "my-web" or "my-web (worktree fix-login)".
    public var label: String { worktree.map { "\(repo) (worktree \($0))" } ?? repo }
    /// "my-web (worktree fix-login, feat/fix-login2)".
    public var labelWithBranch: String {
        var inner: [String] = []
        if let w = worktree { inner.append("worktree \(w)") }
        if let b = branch { inner.append(b) }
        return inner.isEmpty ? repo : "\(repo) (\(inner.joined(separator: ", ")))"
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var cache: [String: (info: GitInfo?, at: Date)] = [:]

    /// Cached per folder for `ttl` seconds.
    public static func read(cwd: String, ttl: TimeInterval = 60, now: Date = Date()) -> GitInfo? {
        lock.lock()
        if let c = cache[cwd], now.timeIntervalSince(c.at) < ttl { lock.unlock(); return c.info }
        lock.unlock()
        let info = find(from: cwd)
        lock.lock(); cache[cwd] = (info, now); if cache.count > 400 { cache = cache.filter { now.timeIntervalSince($0.value.at) < ttl } }; lock.unlock()
        return info
    }

    /// Walks up from `cwd` (at most 12 levels, never above the home folder's parent) to the first folder with .git.
    static func find(from cwd: String) -> GitInfo? {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var dir = cwd
        for _ in 0..<12 {
            if dir == "/" || dir == home || dir.isEmpty { return nil }
            let dotGit = dir + "/.git"
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: dotGit, isDirectory: &isDir) {
                if isDir.boolValue {
                    return GitInfo(repo: (dir as NSString).lastPathComponent, root: dir, worktree: nil, branch: branch(gitDir: dotGit))
                }
                return linked(root: dir, dotGitFile: dotGit)
            }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// `.git` is a file in a linked worktree: "gitdir: /path/to/repo/.git/worktrees/<name>".
    private static func linked(root: String, dotGitFile: String) -> GitInfo? {
        guard let text = try? String(contentsOfFile: dotGitFile, encoding: .utf8),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) else { return nil }
        var gitDir = line.dropFirst(7).trimmingCharacters(in: .whitespaces)
        if !gitDir.hasPrefix("/") { gitDir = (root as NSString).appendingPathComponent(gitDir) }
        gitDir = (gitDir as NSString).standardizingPath
        var common = gitDir
        if let c = try? String(contentsOfFile: gitDir + "/commondir", encoding: .utf8) {
            let rel = c.trimmingCharacters(in: .whitespacesAndNewlines)
            common = ((rel.hasPrefix("/") ? rel : (gitDir as NSString).appendingPathComponent(rel)) as NSString).standardizingPath
        }
        // The main repository folder is the parent of the common ".git" folder.
        let repoDir = (common as NSString).lastPathComponent == ".git" ? (common as NSString).deletingLastPathComponent : common
        let isWorktree = gitDir != common
        return GitInfo(repo: (repoDir as NSString).lastPathComponent, root: root,
                       worktree: isWorktree ? (gitDir as NSString).lastPathComponent : nil, branch: branch(gitDir: gitDir))
    }

    /// HEAD is "ref: refs/heads/<branch>" or a commit id (detached).
    static func branch(gitDir: String) -> String? {
        guard let head = try? String(contentsOfFile: gitDir + "/HEAD", encoding: .utf8) else { return nil }
        let h = head.trimmingCharacters(in: .whitespacesAndNewlines)
        if h.hasPrefix("ref:") {
            let ref = h.dropFirst(4).trimmingCharacters(in: .whitespaces)
            return ref.hasPrefix("refs/heads/") ? String(ref.dropFirst(11)) : ref
        }
        return h.count >= 7 ? "detached at \(h.prefix(7))" : nil
    }
}

/// Names the script or tool behind node, python, java and friends, from the command line.
public enum ArgsIdentity {
    public struct Tool: Equatable, Sendable {
        /// "eslint", "main", "http.server", "app" (jar name)
        public var name: String
        /// "node", "python", "java"
        public var runtime: String
        /// True when the name says nothing without the project ("main", "index", "server").
        public var generic: Bool
    }

    private static let valueFlags: Set<String> = ["-r", "--require", "--import", "--loader", "--experimental-loader", "--env-file",
                                                  "--conditions", "-C", "--title", "--inspect-port", "-W", "-X", "-Q"]
    private static let genericNames: Set<String> = ["main", "index", "server", "app", "cli", "start", "run", "dev", "bin", "entry", "serve"]

    public static func runtime(of exe: String) -> String? {
        let e = (exe as NSString).lastPathComponent.lowercased()
        if ["node", "nodejs", "bun", "deno", "tsx", "ts-node"].contains(e) { return "node" }
        if e.hasPrefix("python") { return "python" }
        if e == "java" { return "java" }
        if ["ruby", "perl", "php"].contains(e) { return e }
        return nil
    }

    /// `args` is argv, argv[0] first.
    public static func tool(args: [String]) -> Tool? {
        guard let first = args.first, let rt = runtime(of: first) else { return nil }
        let rest = Array(args.dropFirst())
        switch rt {
        case "python": return python(rest)
        case "java": return java(rest)
        default: return scripted(rt, rest)
        }
    }

    private static func scripted(_ rt: String, _ rest: [String]) -> Tool? {
        var i = 0
        while i < rest.count {
            let a = rest[i]
            if a == "-e" || a == "--eval" || a == "-p" || a == "--print" || a == "-c" { return Tool(name: "inline script", runtime: rt, generic: false) }
            if a.hasPrefix("-") { i += valueFlags.contains(a) ? 2 : 1; continue }
            return Tool(name: scriptName(a), runtime: rt, generic: genericNames.contains(scriptName(a).lowercased()))
        }
        return nil
    }

    /// "/x/node_modules/.bin/eslint" -> eslint; "/x/node_modules/eslint/bin/eslint.js" -> eslint (the package);
    /// "dist/main" -> main; "app.ts" -> app.
    static func scriptName(_ script: String) -> String {
        let comps = script.split(separator: "/").map(String.init)
        if let b = comps.lastIndex(of: ".bin"), b + 1 < comps.count { return strip(comps[b + 1]) }
        if let nm = comps.lastIndex(of: "node_modules"), nm + 1 < comps.count {
            let p = comps[nm + 1]
            if p.hasPrefix("@"), nm + 2 < comps.count { return comps[nm + 2] }
            return p
        }
        return strip(comps.last ?? script)
    }
    private static func strip(_ s: String) -> String {
        for ext in [".js", ".mjs", ".cjs", ".ts", ".mts", ".py", ".jar"] where s.hasSuffix(ext) && s.count > ext.count { return String(s.dropLast(ext.count)) }
        return s
    }

    private static func python(_ rest: [String]) -> Tool? {
        var i = 0
        while i < rest.count {
            let a = rest[i]
            if a == "-m", i + 1 < rest.count { return Tool(name: rest[i + 1], runtime: "python", generic: false) }
            if a == "-c" { return Tool(name: "inline script", runtime: "python", generic: false) }
            if a.hasPrefix("-") { i += valueFlags.contains(a) ? 2 : 1; continue }
            let n = (a as NSString).lastPathComponent
            return Tool(name: strip(n), runtime: "python", generic: genericNames.contains(strip(n).lowercased()))
        }
        return nil
    }

    private static func java(_ rest: [String]) -> Tool? {
        var i = 0
        while i < rest.count {
            let a = rest[i]
            if a == "-jar", i + 1 < rest.count { return Tool(name: strip((rest[i + 1] as NSString).lastPathComponent), runtime: "java", generic: false) }
            if a == "-cp" || a == "-classpath" || a == "--class-path" || a == "-p" || a == "--module-path" { i += 2; continue }
            if a.hasPrefix("-") { i += 1; continue }
            return Tool(name: String(a.split(separator: ".").last ?? Substring(a)), runtime: "java", generic: false)
        }
        return nil
    }

    // MARK: secrets

    private static let secretWord = try! NSRegularExpression(pattern: "(token|secret|passw|pwd|api[-_]?key|apikey|auth|credential|private[-_]?key|access[-_]?key|bearer|cookie)", options: [.caseInsensitive])
    private static let secretShape = try! NSRegularExpression(pattern: "^(sk-|ghp_|gho_|ghs_|github_pat_|xox[abpr]-|AKIA|ASIA|AIza|eyJ)[A-Za-z0-9_\\-\\.]{8,}|^[A-Fa-f0-9]{40,}$|^[A-Za-z0-9+/=_\\-]{48,}$", options: [])
    private static let urlAuth = try! NSRegularExpression(pattern: "(://[^/\\s:@]+):[^@\\s/]+@", options: [])

    private static func matches(_ r: NSRegularExpression, _ s: String) -> Bool {
        r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// The command line with anything secret-looking replaced by dots: values of flags and KEY=value pairs whose
    /// name says token/secret/password/key/auth, values after such a flag, user:password in URLs, and long
    /// token-shaped strings (sk-..., ghp_..., hex or base64 of 40+ characters).
    public static func redact(_ args: [String]) -> [String] {
        var out: [String] = []
        var hideNext = false
        for a in args {
            if hideNext { out.append("\u{2022}\u{2022}\u{2022}"); hideNext = false; continue }
            var s = a
            if let eq = s.firstIndex(of: "="), !s.hasPrefix("http"), matches(secretWord, String(s[..<eq])) {
                out.append(String(s[...eq]) + "\u{2022}\u{2022}\u{2022}"); continue
            }
            if s.hasPrefix("-"), matches(secretWord, s) { out.append(s); hideNext = true; continue }
            if s.contains("://"), matches(urlAuth, s) {
                s = urlAuth.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "$1:\u{2022}\u{2022}\u{2022}@")
            }
            if matches(secretShape, s) { s = "\u{2022}\u{2022}\u{2022}" }
            out.append(s)
        }
        return out
    }
}

// MARK: process arguments

/// argv of a process, for callers outside this module (`Libproc` is internal).
public enum ProcessArguments {
    public static func read(pid: Int32) -> [String]? { Libproc.arguments(pid) }
}

extension Libproc {
    /// argv of an own-uid process (KERN_PROCARGS2). nil when unreadable.
    static func arguments(_ pid: Int32) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 8 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 8 else { return nil }
        let argc = Int(buf.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var i = 4
        while i < size, buf[i] != 0 { i += 1 }
        while i < size, buf[i] == 0 { i += 1 }
        var args: [String] = []
        while args.count < argc, i < size {
            var j = i
            while j < size, buf[j] != 0 { j += 1 }
            args.append(String(decoding: buf[i..<j], as: UTF8.self))
            i = j + 1
        }
        return args.isEmpty ? nil : args
    }
}

/// Names node/python/java processes by what they run and where.
public final class ToolProvider: IdentityProvider, @unchecked Sendable {
    public let id = "tool"
    public let setting = IdentitySource.git
    public let cadence: TimeInterval = 20
    public let onlyWhileHeavyPageVisible = false

    private let lock = NSLock()
    private var argv: [String: [String]?] = [:]
    private let argsReader: @Sendable (Int32) -> [String]?

    public init(argsReader: (@Sendable (Int32) -> [String]?)? = nil) { self.argsReader = argsReader ?? { Libproc.arguments($0) } }

    public func refresh(_ ctx: IdentityContext) async -> IdentityResult {
        let own = getuid()
        var out: [Int32: ProcessIdentity] = [:]
        var live = Set<String>()
        for p in ctx.snapshot.processes where p.uid == own && p.footprint != nil {
            guard ArgsIdentity.runtime(of: p.name) != nil || ArgsIdentity.runtime(of: p.path) != nil else { continue }
            let key = p.id
            live.insert(key)
            let known = lock.withLock { argv[key] }
            let args: [String]?
            if let known { args = known } else {
                args = argsReader(p.pid)
                lock.withLock { argv[key] = .some(args) }
            }
            guard let args, let tool = ArgsIdentity.tool(args: args) else { continue }
            let git = p.cwd.flatMap { GitInfo.read(cwd: $0) }
            let cwdName = p.cwd.flatMap { c -> String? in c == NSHomeDirectory() || c == "/" ? nil : (c as NSString).lastPathComponent }
            let project = git?.repo ?? cwdName
            let title = tool.generic ? (project ?? tool.name) : tool.name
            var sub = [tool.runtime]
            if tool.generic, project != nil { sub.append(tool.name) }
            if let g = git { sub.append(g.labelWithBranch) } else if let c = cwdName, !tool.generic { sub.append(c) }
            if !p.listeningPorts.isEmpty { sub.append("listening on " + p.listeningPorts.prefix(3).map { ":\($0)" }.joined(separator: " ")) }
            out[p.pid] = ProcessIdentity(kind: .tool, title: title, subtitle: sub.joined(separator: " \u{00B7} "),
                                         source: "from the command line and working folder",
                                         project: git?.label ?? project, branch: git?.branch, ports: p.listeningPorts,
                                         command: ArgsIdentity.redact(args).joined(separator: " ").prefix(240).description,
                                         repo: git?.repo, worktree: git?.worktree, startSec: p.startSec)
        }
        lock.withLock { argv = argv.filter { live.contains($0.key) } }
        return IdentityResult(identities: out)
    }
}
