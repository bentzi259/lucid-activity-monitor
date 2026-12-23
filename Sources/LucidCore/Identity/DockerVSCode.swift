import Foundation

// MARK: Docker

public struct DockerContainer: Sendable, Equatable {
    public var name: String
    public var bytes: UInt64
}

public struct DockerReport: Sendable, Equatable {
    public var vmPid: Int32
    public var vmBytes: UInt64
    public var containers: [DockerContainer]

    public var containerBytes: UInt64 { containers.reduce(0) { $0 + $1.bytes } }

    /// "containers use about 0.6 GB: my-postgres 156 MB, localstack 138 MB and 3 more; the rest is VM cache"
    public func breakdown(top: Int = 3) -> String {
        let sorted = containers.sorted { $0.bytes > $1.bytes }
        guard !sorted.isEmpty else { return "no containers are running; the VM keeps its memory until Docker restarts" }
        var s = "containers use about \(IdentityFormat.bytes(containerBytes)): " +
            sorted.prefix(top).map { "\($0.name) \(IdentityFormat.bytes($0.bytes))" }.joined(separator: ", ")
        if sorted.count > top { s += " and \(sorted.count - top) more" }
        if vmBytes > containerBytes { s += "; the rest is VM cache" }
        return s
    }
    public var headline: String { "Docker VM \(IdentityFormat.bytes(vmBytes)) \u{00B7} " + breakdown() }
}

public enum DockerStats {
    /// "155.9MiB / 7.668GiB" -> bytes of the first number. Docker uses B, kB, KiB, MiB, GiB (and MB, GB, TB).
    public static func parseBytes(_ s: String) -> UInt64? {
        let first = s.split(separator: "/").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? s
        let digits = first.prefix { $0.isNumber || $0 == "." }
        guard let v = Double(digits), v >= 0 else { return nil }
        let unit = first.dropFirst(digits.count).trimmingCharacters(in: .whitespaces).lowercased()
        let mult: Double
        switch unit {
        case "b", "": mult = 1
        case "kb": mult = 1000
        case "kib": mult = 1024
        case "mb": mult = 1_000_000
        case "mib": mult = 1_048_576
        case "gb": mult = 1_000_000_000
        case "gib": mult = 1_073_741_824
        case "tb": mult = 1_000_000_000_000
        case "tib": mult = 1_099_511_627_776
        default: return nil
        }
        return UInt64(exactly: (v * mult).rounded(.down))
    }

    /// Output of `docker stats --no-stream --format '{{json .}}'`: one JSON object per line.
    public static func parse(_ output: String) -> [DockerContainer] {
        var out: [DockerContainer] = []
        for line in output.split(whereSeparator: \.isNewline) {
            guard let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let name = o["Name"] as? String, let usage = o["MemUsage"] as? String, let b = parseBytes(usage) else { continue }
            out.append(DockerContainer(name: name, bytes: b))
        }
        return out
    }

    public static func cliPath() -> String? {
        for p in ["/usr/local/bin/docker", "/opt/homebrew/bin/docker", "/Applications/Docker.app/Contents/Resources/bin/docker"]
        where FileManager.default.isExecutableFile(atPath: p) { return p }
        return nil
    }

    /// The Docker VM is the virtualization process whose responsible app is Docker.
    public static func vmProcess(in procs: [ProcessRecord]) -> ProcessRecord? {
        let byPid = Dictionary(procs.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        return procs.filter { $0.path.contains("com.apple.Virtualization.VirtualMachine") }
            .first { p in (byPid[p.responsiblePid]?.path ?? "").contains("Docker.app") }
    }
}

public final class DockerProvider: IdentityProvider, @unchecked Sendable {
    public let id = "docker"
    public let setting = IdentitySource.docker
    public let cadence: TimeInterval = 20
    public let onlyWhileHeavyPageVisible = true
    private let run: @Sendable (String, [String], TimeInterval) -> String?
    private let socketExists: @Sendable () -> Bool

    public init(run: @escaping @Sendable (String, [String], TimeInterval) -> String? = { Subprocess.run($0, $1, timeout: $2) },
                socketExists: @escaping @Sendable () -> Bool = {
                    FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.docker/run/docker.sock") || FileManager.default.fileExists(atPath: "/var/run/docker.sock")
                }) {
        self.run = run; self.socketExists = socketExists
    }

    public func refresh(_ ctx: IdentityContext) async -> IdentityResult {
        // Never start Docker: no VM process or no socket means it is not running, and nothing is asked.
        guard let vm = DockerStats.vmProcess(in: ctx.snapshot.processes), let vmBytes = vm.footprint,
              let cli = DockerStats.cliPath(), socketExists(),
              let text = run(cli, ["stats", "--no-stream", "--format", "{{json .}}"], 6) else { return IdentityResult() }
        let report = DockerReport(vmPid: vm.pid, vmBytes: vmBytes, containers: DockerStats.parse(text))
        let id = ProcessIdentity(kind: .docker, title: "Docker VM", subtitle: report.breakdown(), source: "from docker stats",
                                 tip: "Docker usually keeps this memory until it restarts or its memory limit is lowered.", startSec: vm.startSec)
        return IdentityResult(identities: [vm.pid: id], docker: report)
    }
}

// MARK: VS Code

public struct VSCodeRole: Sendable, Equatable {
    public var pid: Int32
    public var role: String
    public var detail: String?
}

public enum VSCodeStatus {
    /// Rows of the process table in `code --status` (CPU, Mem MB, PID, name). Its Mem MB column is garbage
    /// (values like 185245719048) and is ignored. Rows that are plain command lines (child processes) are skipped.
    public static func parse(_ output: String) -> [VSCodeRole] {
        var roles: [VSCodeRole] = []
        var inTable = false
        for raw in output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(raw)
            if line.hasPrefix("CPU %") { inTable = true; continue }
            guard inTable else { continue }
            if line.hasPrefix("Workspace Stats") { break }
            let f = line.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
            guard f.count == 4, Int(f[0]) != nil, Int(f[1]) != nil, let pid = Int32(f[2]) else { continue }
            let name = f[3].trimmingCharacters(in: .whitespaces)
            if let r = role(name) { roles.append(VSCodeRole(pid: pid, role: r.0, detail: r.1)) }
        }
        return roles
    }

    static func role(_ name: String) -> (String, String?)? {
        if name.hasPrefix("/") || name.hasPrefix("\\") || name.contains(" --") { return nil }
        if name == "code" { return ("main process", nil) }
        if name.hasPrefix("window ["), let open = name.firstIndex(of: "("), name.last == ")" {
            let n = name[..<open].trimmingCharacters(in: .whitespaces)
            return ("window " + n.dropFirst(7), String(name[name.index(after: open)..<name.index(before: name.endIndex)]))
        }
        if name.hasPrefix("window [") { return ("window " + name.dropFirst(7), nil) }
        let map: [(String, String)] = [("file-watcher", "file watcher"), ("extension-host", "extension host"), ("pty-host", "terminal host"),
                                       ("shared-process", "shared process"), ("gpu-process", "graphics"), ("utility-network-service", "network service"),
                                       ("agent-host", "agent host")]
        for (k, v) in map where name.hasPrefix(k) {
            if name.hasSuffix("]"), let open = name.lastIndex(of: "[") { return (v + " " + String(name[open...]), nil) }
            return (v, nil)
        }
        if name.hasPrefix("electron-nodejs"), let o = name.firstIndex(of: "("), name.last == ")" {
            return ("language server", String(name[name.index(after: o)..<name.index(before: name.endIndex)]))
        }
        return nil
    }

    public static let watcherTipBytes: UInt64 = 1 << 30
    public static let watcherTip = "VS Code is watching a very large folder; files.watcherExclude can shrink this"

    public static func cliPath(runningAppPath: String?) -> String? {
        var c: [String] = []
        if let app = runningAppPath { c.append(app + "/Contents/Resources/app/bin/code") }
        c += ["/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code", "/usr/local/bin/code", "/opt/homebrew/bin/code"]
        return c.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

public final class VSCodeProvider: IdentityProvider, @unchecked Sendable {
    public let id = "vscode"
    public let setting = IdentitySource.vscode
    /// `code --status` blocks a thread for seconds: every 5 min, and at once when a page that shows it opens (the store wakes the providers then).
    public let cadence: TimeInterval = 300
    public let onlyWhileHeavyPageVisible = true
    private let run: @Sendable (String, [String], TimeInterval) -> String?

    public init(run: @escaping @Sendable (String, [String], TimeInterval) -> String? = { Subprocess.run($0, $1, timeout: $2) }) { self.run = run }

    public func refresh(_ ctx: IdentityContext) async -> IdentityResult {
        let procs = ctx.snapshot.processes
        // Only when VS Code is running: the CLI would otherwise try to start it.
        guard let main = procs.first(where: { $0.path.hasSuffix("/Visual Studio Code.app/Contents/MacOS/Code") }),
              let cli = VSCodeStatus.cliPath(runningAppPath: AppPaths.appFolder(ofExecutable: main.path)),
              let text = run(cli, ["--status"], 5) else { return IdentityResult() }
        let byPid = Dictionary(procs.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [Int32: ProcessIdentity] = [:]
        for r in VSCodeStatus.parse(text) {
            guard let p = byPid[r.pid] else { continue }
            var tip: String? = nil
            if r.role.hasPrefix("file watcher"), (p.footprint ?? 0) > VSCodeStatus.watcherTipBytes { tip = VSCodeStatus.watcherTip }
            out[r.pid] = ProcessIdentity(kind: .vscode, title: "VS Code \u{00B7} " + r.role, subtitle: r.detail, source: "from code --status",
                                         tip: tip, startSec: p.startSec)
        }
        return IdentityResult(identities: out)
    }
}
