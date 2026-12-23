import Foundation

/// What a process is doing, in words a person recognises: the title of a Claude Code session, the
/// project and branch of a dev server, the role of a VS Code helper. Built by the `IdentityProvider`s
/// on background threads and shown next to (never instead of) the real process name.
public enum IdentityKind: String, Sendable, Equatable {
    case claude, vscode, docker, tool
}

public struct ProcessIdentity: Sendable, Equatable {
    public var kind: IdentityKind
    /// Main line of a row, e.g. "Planning the release" or "eslint".
    public var title: String
    /// Small second line, e.g. "Claude Code · VS Code · my-web".
    public var subtitle: String?
    /// "Why this label?": where the words came from, e.g. "from Claude Code session file".
    public var source: String
    /// Claude Code: busy, idle or waiting.
    public var status: String?
    /// Claude Code: when the status last changed (for "idle 120 h").
    public var idleSince: Date?
    public var project: String?
    public var branch: String?
    /// Name of the main git repository and of the linked worktree (nil in the main working tree): what Project grouping uses.
    public var repo: String?
    public var worktree: String?
    public var ports: [UInt16]
    /// Claude Code: the session id. Two pids (a VS Code window and a terminal) can share one session.
    public var groupKey: String?
    /// A hint worth showing in the inspector ("VS Code is watching a very large folder ...").
    public var tip: String?
    /// The command line with secrets removed (inspector only).
    public var command: String?
    /// Start time of the process this belongs to: a reused pid never gets a stranger's identity.
    public var startSec: Int

    public init(kind: IdentityKind, title: String, subtitle: String? = nil, source: String, status: String? = nil,
                idleSince: Date? = nil, project: String? = nil, branch: String? = nil, ports: [UInt16] = [],
                groupKey: String? = nil, tip: String? = nil, command: String? = nil,
                repo: String? = nil, worktree: String? = nil, startSec: Int) {
        self.kind = kind; self.title = title; self.subtitle = subtitle; self.source = source; self.status = status
        self.idleSince = idleSince; self.project = project; self.branch = branch; self.ports = ports
        self.repo = repo; self.worktree = worktree
        self.groupKey = groupKey; self.tip = tip; self.command = command; self.startSec = startSec
    }
}

/// What a provider gets each time it runs: the latest sample (a value; the arrays are shared, not copied).
public struct IdentityContext: Sendable {
    public var snapshot: Snapshot
    public var now: Date
    public init(snapshot: Snapshot, now: Date = Date()) { self.snapshot = snapshot; self.now = now }
}

public struct IdentityResult: Sendable {
    public var identities: [Int32: ProcessIdentity] = [:]
    public var docker: DockerReport? = nil
    public init(identities: [Int32: ProcessIdentity] = [:], docker: DockerReport? = nil) {
        self.identities = identities; self.docker = docker
    }
}

/// One source of identities with its own cadence. `refresh` runs off the main thread.
public protocol IdentityProvider: Sendable {
    var id: String { get }
    /// The Settings switch that turns this provider off.
    var setting: IdentitySource { get }
    var cadence: TimeInterval { get }
    /// True: runs only while Memory, Apps or Processes is the visible page (it starts a program or is costly).
    var onlyWhileHeavyPageVisible: Bool { get }
    func refresh(_ ctx: IdentityContext) async -> IdentityResult
}

/// The Settings switches ("Identity sources"). All on by default; nothing is sent anywhere.
public enum IdentitySource: String, CaseIterable, Sendable {
    case claude, git, docker, vscode

    public var title: String {
        switch self {
        case .claude: return "Claude Code session titles"
        case .git: return "Project, branch and script names"
        case .docker: return "Docker containers"
        case .vscode: return "VS Code roles"
        }
    }
    public var detail: String {
        switch self {
        case .claude: return "Reads the title of each session from ~/.claude (the last part of its transcript file; message text is never read or shown)."
        case .git: return "Reads the working folder's git files and the command line (secrets are hidden) to name node, python and java tools."
        case .docker: return "Runs docker stats about every 20 s while a page shows the Docker VM. Never starts Docker."
        case .vscode: return "Runs code --status when Memory, Apps or Processes opens and then every 5 minutes while it stays open, to say what each VS Code helper does."
        }
    }
}

public enum IdentitySettings {
    public static let didChange = Notification.Name("LucidIdentitySettingsDidChange")
    public static func isOn(_ s: IdentitySource) -> Bool {
        let d = UserDefaults.standard
        return d.object(forKey: "identity.\(s.rawValue)") == nil ? true : d.bool(forKey: "identity.\(s.rawValue)")
    }
    public static func set(_ s: IdentitySource, _ on: Bool) {
        UserDefaults.standard.set(on, forKey: "identity.\(s.rawValue)")
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

/// Plain number formats (LucidCore cannot import LucidDesign; same steps as Fmt.bytes).
public enum IdentityFormat {
    public static func bytes(_ b: UInt64) -> String {
        let d = Double(b)
        if d >= 1_073_741_824 { return String(format: d >= 10_737_418_240 ? "%.0f GB" : "%.1f GB", d / 1_073_741_824) }
        if d >= 1_048_576 { return String(format: d >= 104_857_600 ? "%.0f MB" : "%.1f MB", d / 1_048_576) }
        if d >= 1024 { return String(format: "%.0f KB", d / 1024) }
        return "\(b) B"
    }

    /// "45 min", "6 h", "120 h".
    public static func duration(_ s: TimeInterval) -> String {
        let m = Int(s / 60)
        if m < 60 { return "\(max(1, m)) min" }
        return "\(m / 60) h"
    }

    /// A title is one short line: control characters and runs of spaces collapsed, cut at 80 characters.
    public static func cleanTitle(_ raw: String) -> String? {
        let parts = raw.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }.joined()
        let one = parts.split(whereSeparator: { $0 == " " }).joined(separator: " ")
        guard !one.isEmpty else { return nil }
        return one.count > 80 ? String(one.prefix(79)) + "\u{2026}" : one
    }
}

/// Runs a program with a time limit and returns its standard output (nil: could not start, timed out or failed).
/// One implementation for the app: `ProcessRun` (reads both streams as they arrive, kills on timeout).
public enum Subprocess {
    public static func run(_ path: String, _ args: [String], timeout: TimeInterval) -> String? {
        guard let r = ProcessRun.run(path, args, timeout: timeout), !r.timedOut, r.status == 0 else { return nil }
        return r.out
    }
}
