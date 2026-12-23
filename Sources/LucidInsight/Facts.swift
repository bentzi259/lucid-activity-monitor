import Foundation
import LucidCore
import Security
import Darwin

/// Who signed an executable.
public enum SignerKind: Sendable, Equatable {
    case apple                         // Apple platform binary or Apple-signed
    case appStore
    case developerID(team: String, name: String)
    case adHoc
    case unsigned
    case unknown
}

public struct SignerInfo: Sendable, Equatable {
    public var kind: SignerKind
    public var identifier: String?
    public var teamID: String?
    public init(kind: SignerKind, identifier: String? = nil, teamID: String? = nil) {
        self.kind = kind; self.identifier = identifier; self.teamID = teamID
    }
}

public struct LaunchdJob: Sendable, Equatable {
    public var label: String
    public var plistPath: String
    /// "system daemon", "system agent", "third-party daemon", "third-party agent", "user agent".
    public var domain: String
    public init(label: String, plistPath: String, domain: String) {
        self.label = label; self.plistPath = plistPath; self.domain = domain
    }
}

public struct ParentLink: Sendable, Equatable {
    public var pid: Int32
    public var name: String
    public init(pid: Int32, name: String) { self.pid = pid; self.name = name }
}

/// Local facts about one process: everything the Mac itself can tell, no AI, no network.
/// The inspector shows these for every process, so nothing is a "mystery name".
public struct ProcessFacts: Sendable {
    public var pid: Int32
    public var name: String
    public var path: String
    public var bundleID: String?
    public var bundleName: String?
    public var bundleVersion: String?
    public var signer: SignerInfo?
    public var launchdJob: LaunchdJob?
    /// e.g. "mds(8)" when a man page exists.
    public var manPage: String?
    /// Nearest first: parent, grandparent, ... up to launchd.
    public var parentChain: [ParentLink]
    /// Name of the app macOS holds responsible (group / responsible pid), if not itself.
    public var responsibleApp: String?
    public var cwd: String?
    /// Command line (own processes only; nil for others).
    public var arguments: [String]?
    public var listeningPorts: [UInt16]
    /// One short line built from the facts, e.g. "Apple system daemon · launchd job com.apple.metadata.mds".
    /// The curated explanation (KB), when one exists. Additive: nothing has to show it.
    public var kbEntry: KBEntry?
    public var summary: String

    public init(pid: Int32, name: String, path: String) {
        self.pid = pid; self.name = name; self.path = path
        self.parentChain = []; self.listeningPorts = []; self.summary = ""
    }

    /// True when at least one fact beyond the path is known (signer, launchd job, man page, bundle,
    /// or the app the process belongs to). Used for the coverage number.
    public var hasFactBeyondPath: Bool {
        if let k = signer?.kind, k != .unknown { return true }
        return launchdJob != nil || manPage != nil || bundleID != nil || bundleName != nil || responsibleApp != nil
    }
}

/// Everything that depends only on the executable path (cached once per path).
struct PathFacts: Sendable {
    var bundleID: String?
    var bundleName: String?
    var bundleVersion: String?
    var signer: SignerInfo?
    var launchdJob: LaunchdJob?
    var manPage: String?
}

/// Builds ProcessFacts on demand (for the selected row). Slow parts (code signature, launchd plist
/// index, man lookups) are cached per executable path. Never call it for all rows each tick.
public actor FactsProvider {
    private var pathCache: [String: PathFacts] = [:]
    private var launchdIndex: LaunchdIndex?
    private var manCache: [String: String?] = [:]
    private let manDirs: [String]

    public init() {
        var dirs: [String] = []
        if let env = ProcessInfo.processInfo.environment["MANPATH"] {
            dirs += env.split(separator: ":").map(String.init)
        }
        dirs += [NSHomeDirectory() + "/.local/share/man", "/usr/local/share/man", "/opt/homebrew/share/man",
                 "/System/Cryptexes/App/usr/share/man", "/usr/share/man",
                 "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk/usr/share/man",
                 "/Library/Developer/CommandLineTools/usr/share/man"]
        var seen = Set<String>()
        manDirs = dirs.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Builds the launchd plist index now so the first selection does not pay for it.
    public func prewarm() {
        if launchdIndex == nil { launchdIndex = LaunchdIndex.build() }
    }

    /// Number of distinct program paths in the launchd index (builds it when needed).
    public func launchdProgramCount() -> Int {
        prewarm()
        return launchdIndex?.byPath.count ?? 0
    }

    public func facts(for process: ProcessRecord, in snapshot: Snapshot) async -> ProcessFacts {
        var f = ProcessFacts(pid: process.pid, name: process.name, path: process.path)
        f.cwd = process.cwd
        f.listeningPorts = process.listeningPorts

        let pf = pathFacts(path: process.path, name: process.name)
        f.bundleID = pf.bundleID; f.bundleName = pf.bundleName; f.bundleVersion = pf.bundleVersion
        f.signer = pf.signer; f.launchdJob = pf.launchdJob; f.manPage = pf.manPage

        // Parent chain and responsible app come from the snapshot (no system calls).
        var byPid: [Int32: ProcessRecord] = [:]
        var groupOf: [String: GroupRecord] = [:]
        for g in snapshot.groups {
            groupOf[g.id] = g
            for p in g.processes { byPid[p.pid] = p }
        }
        f.parentChain = Self.parentChain(of: process, byPid: byPid)
        f.responsibleApp = Self.responsibleApp(of: process, byPid: byPid, groupOf: groupOf)

        if process.uid == getuid() { f.arguments = Self.arguments(pid: process.pid) }
        f.summary = Self.summary(f)
        f.kbEntry = KB.entry(for: f)
        return f
    }

    // MARK: per-path facts

    func pathFacts(path: String, name: String) -> PathFacts {
        let key = path.isEmpty ? "name:" + name : path
        if let c = pathCache[key] { return c }
        var pf = PathFacts()
        if !path.isEmpty {
            if let b = Self.bundleInfo(path: path) {
                pf.bundleID = b.id; pf.bundleName = b.name; pf.bundleVersion = b.version
            }
            pf.signer = Self.signer(path: path)
            if launchdIndex == nil { launchdIndex = LaunchdIndex.build() }
            pf.launchdJob = launchdIndex?.job(forPath: path)
        }
        let base = (path as NSString).lastPathComponent
        pf.manPage = manPage(for: base.isEmpty ? name : base)
        pathCache[key] = pf
        return pf
    }

    // MARK: bundle

    static func bundleInfo(path: String) -> (id: String?, name: String?, version: String?)? {
        let exts: Set<String> = ["app", "xpc", "appex", "framework", "bundle", "plugin", "kext", "dext", "systemextension"]
        var url = URL(fileURLWithPath: path)
        while url.pathComponents.count > 1 {
            url.deleteLastPathComponent()
            guard exts.contains(url.pathExtension.lowercased()) else { continue }
            guard let b = Bundle(url: url), let info = b.infoDictionary else { continue }
            let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String)
                ?? url.deletingPathExtension().lastPathComponent
            let ver = (info["CFBundleShortVersionString"] as? String) ?? (info["CFBundleVersion"] as? String)
            return (info["CFBundleIdentifier"] as? String, name, ver)
        }
        return nil
    }

    // MARK: signature

    static func signer(path: String) -> SignerInfo {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let sc = code else {
            return SignerInfo(kind: .unknown)
        }
        var cf: CFDictionary?
        let st = SecCodeCopySigningInformation(sc, SecCSFlags(rawValue: kSecCSSigningInformation), &cf)
        if st == errSecCSUnsigned { return SignerInfo(kind: .unsigned) }
        guard st == errSecSuccess, let d = cf as? [String: Any] else { return SignerInfo(kind: .unknown) }
        let ident = d[kSecCodeInfoIdentifier as String] as? String
        // An unsigned file answers "success" with only its main-executable entry and no identifier.
        if ident == nil { return SignerInfo(kind: .unsigned) }
        let team = d[kSecCodeInfoTeamIdentifier as String] as? String
        let flags = (d[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let platform = (d[kSecCodeInfoPlatformIdentifier as String] as? NSNumber)?.intValue ?? 0
        let certs = d[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
        var leaf = ""
        if let c = certs.first { var cn: CFString?; SecCertificateCopyCommonName(c, &cn); leaf = (cn as String?) ?? "" }
        return classify(identifier: ident, team: team, flags: flags, platformID: platform, certCount: certs.count, leafCN: leaf,
                        appleAnchored: { appleAnchored(sc) })
    }

    /// True when the signature chains to Apple's root ("anchor apple" requirement, signature check only: the binary's
    /// pages are not hashed). A platform identifier or a certificate name alone is a claim in the file, not a proof.
    static func appleAnchored(_ code: SecStaticCode) -> Bool {
        var req: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple" as CFString, [], &req) == errSecSuccess, let req else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSBasicValidateOnly), req) == errSecSuccess
    }

    /// The decision on what the signature fields say. `appleAnchored` is asked only when a field claims Apple.
    static func classify(identifier ident: String?, team: String?, flags: UInt32, platformID platform: Int, certCount: Int,
                         leafCN leaf: String, appleAnchored: () -> Bool) -> SignerInfo {
        func info(_ k: SignerKind) -> SignerInfo { SignerInfo(kind: k, identifier: ident, teamID: team) }
        let adhoc = flags & SecCodeSignatureFlags.adhoc.rawValue != 0 || certCount == 0
        // Ad-hoc code carries no certificate: whatever platform identifier it names, Apple did not sign it.
        if adhoc { return info(.adHoc) }
        if platform != 0 || leaf == "Software Signing" {
            if appleAnchored() { return info(.apple) }
            // Claims Apple (platform identifier or Apple's leaf name) without an Apple anchor: not shown as Apple.
            if leaf == "Software Signing" || leaf.isEmpty { return info(.unknown) }
        }
        if leaf.hasPrefix("Apple Mac OS Application Signing") || leaf.hasPrefix("3rd Party Mac Developer Application") {
            return info(.appStore)
        }
        // "Developer ID Application: Docker Inc (9BNSXJN65R)"; also "Apple Development: Name (ID)".
        var name = leaf
        if let colon = leaf.firstIndex(of: ":") {
            name = String(leaf[leaf.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }
        if let open = name.lastIndex(of: "("), name.hasSuffix(")") {
            name = String(name[..<open]).trimmingCharacters(in: .whitespaces)
        }
        return info(.developerID(team: team ?? "", name: name))
    }

    // MARK: man page

    func manPage(for name: String) -> String? {
        if let c = manCache[name] { return c }
        var found: String?
        outer: for sec in ["8", "1"] {
            for dir in manDirs {
                for ext in ["", ".gz"] where FileManager.default.fileExists(atPath: "\(dir)/man\(sec)/\(name).\(sec)\(ext)") {
                    found = "\(name)(\(sec))"; break outer
                }
            }
        }
        manCache[name] = .some(found)
        return found
    }

    // MARK: snapshot-derived

    static func parentChain(of p: ProcessRecord, byPid: [Int32: ProcessRecord]) -> [ParentLink] {
        var out: [ParentLink] = []
        var seen: Set<Int32> = [p.pid]
        var cur = p.ppid
        while cur > 0, !seen.contains(cur), out.count < 16, let parent = byPid[cur] {
            out.append(ParentLink(pid: parent.pid, name: parent.name))
            seen.insert(cur)
            cur = parent.ppid
        }
        return out
    }

    static func responsibleApp(of p: ProcessRecord, byPid: [Int32: ProcessRecord], groupOf: [String: GroupRecord]) -> String? {
        if let g = groupOf[p.groupID], g.kind == .app, g.name != p.name { return g.name }
        if p.responsiblePid > 0, p.responsiblePid != p.pid, let r = byPid[p.responsiblePid] {
            if let g = groupOf[r.groupID], g.kind == .app, g.name != p.name { return g.name }
            if r.name != p.name { return r.name }
        }
        return nil
    }

    // MARK: arguments (KERN_PROCARGS2, own uid only)

    static func arguments(pid: Int32) -> [String]? { ProcessArguments.read(pid: pid) }

    // MARK: summary

    static func summary(_ f: ProcessFacts) -> String {
        let signerWord: String
        switch f.signer?.kind {
        case .apple: signerWord = "Apple"
        case .appStore: signerWord = "Mac App Store"
        case .developerID: signerWord = "Developer ID"
        case .adHoc: signerWord = "Ad-hoc signed"
        case .unsigned: signerWord = "Unsigned"
        case .unknown, nil: signerWord = ""
        }
        let p = f.path
        let appCount = p.components(separatedBy: ".app/").count - 1
        let role: String
        if let j = f.launchdJob {
            // domain is "system daemon", "third-party daemon", "user agent" ...: only macOS's own daemons are "system daemon".
            role = j.domain.hasSuffix("daemon") ? (j.domain.hasPrefix("third-party") ? "third-party daemon" : "system daemon") : "background agent"
        } else if appCount >= 2 { role = "app helper" }
        else if appCount == 1, p.contains(".app/Contents/MacOS/") { role = "app" }
        else if p.contains(".xpc/") { role = "app service" }
        else if ["/bin/", "/usr/bin/", "/usr/local/bin/", "/opt/homebrew/", "/sbin/", "/usr/sbin/"].contains(where: { p.hasPrefix($0) }) {
            role = "command-line tool"
        } else if p.isEmpty { role = "kernel task" }
        else { role = "process" }
        let head = signerWord.isEmpty ? role.prefix(1).uppercased() + role.dropFirst() : "\(signerWord) \(role)"
        var parts = [String(head)]
        if let j = f.launchdJob { parts.append("launchd job \(j.label)") }
        if case .developerID(_, let n)? = f.signer?.kind, !n.isEmpty { parts.append(n) }
        if f.launchdJob == nil, let bn = f.bundleName, bn != f.name { parts.append("part of \(bn)") }
        if let m = f.manPage, parts.count < 3 { parts.append("man \(m)") }
        if parts.count == 1, let r = f.responsibleApp { parts.append("run by \(r)") }
        return parts.joined(separator: " \u{00B7} ")
    }
}

// MARK: - launchd plist index

struct LaunchdIndex: Sendable {
    var byPath: [String: LaunchdJob] = [:]
    /// BundleProgram values are relative to an app bundle; matched by suffix.
    var bySuffix: [(suffix: String, job: LaunchdJob)] = []

    static func build() -> LaunchdIndex {
        let home = NSHomeDirectory()
        let dirs: [(String, String)] = [
            ("/System/Library/LaunchDaemons", "system daemon"),
            ("/System/Library/LaunchAgents", "system agent"),
            ("/Library/LaunchDaemons", "third-party daemon"),
            ("/Library/LaunchAgents", "third-party agent"),
            (home + "/Library/LaunchAgents", "user agent"),
        ]
        var idx = LaunchdIndex()
        let fm = FileManager.default
        for (dir, domain) in dirs {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for n in names where n.hasSuffix(".plist") {
                let full = dir + "/" + n
                guard let data = fm.contents(atPath: full),
                      let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
                      let d = obj as? [String: Any] else { continue }
                let label = (d["Label"] as? String) ?? String(n.dropLast(6))
                let job = LaunchdJob(label: label, plistPath: full, domain: domain)
                var progs: [String] = []
                if let p = d["Program"] as? String { progs.append(p) }
                if let a = d["ProgramArguments"] as? [String], let first = a.first { progs.append(first) }
                for p in progs {
                    if idx.byPath[p] == nil { idx.byPath[p] = job }
                    // proc_pidpath returns the symlink-free path, so index that form too.
                    let real = (p as NSString).resolvingSymlinksInPath
                    if real != p, idx.byPath[real] == nil { idx.byPath[real] = job }
                }
                if let bp = d["BundleProgram"] as? String { idx.bySuffix.append(("/" + bp, job)) }
            }
        }
        return idx
    }

    func job(forPath path: String) -> LaunchdJob? {
        if let j = byPath[path] { return j }
        let resolved = (path as NSString).resolvingSymlinksInPath
        if resolved != path, let j = byPath[resolved] { return j }
        for (s, j) in bySuffix where path.hasSuffix(s) { return j }
        return nil
    }
}
