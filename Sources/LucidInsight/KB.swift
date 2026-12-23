import Foundation
import LucidCore

// The curated knowledge base: hand-written explanations of what a process is and why it uses resources.
// Data lives in Resources/KB/*.json and is embedded into the binary by scripts/gen-kb.sh (KBData.swift).
// Schema, matching rules and sources policy: docs/KB.md. No UI code here.

/// How wide an entry's explanation is.
public enum KBKind: String, Sendable, Codable {
    /// One named program or app (WindowServer, Slack).
    case process
    /// One explanation true for every member of a family (Chromium helpers, widgets). Must be accurate for every match.
    case family
    /// Structural fallback by bundle type only (any XPC service, any app extension). Says what the thing is, not the specific job.
    case generic
}

public enum KBConfidence: String, Sendable, Codable { case high, medium, low }

/// What each of the match keys means. A process matches an entry when ANY key matches.
public struct KBMatch: Sendable, Codable, Equatable {
    /// Exact executable paths.
    public var path: [String] = []
    /// Regular expression searched in the executable path (ICU syntax, unanchored unless it uses ^ or $).
    public var pathRegex: String?
    /// Exact process names (the last path component, or the process title when there is no path).
    public var comm: [String] = []
    public var commRegex: String?
    /// Launchd labels: used when a ProcessFacts is available (the label is not part of ProcessRecord).
    public var launchdLabel: [String] = []
    /// Bundle ids: used when a ProcessFacts is available.
    public var bundleId: [String] = []
    /// Extra condition for pathRegex hits: at least one of these paths must exist. `{1}` is the first capture group.
    public var requiresExists: [String] = []

    enum CodingKeys: String, CodingKey { case path, pathRegex, comm, commRegex, launchdLabel, bundleId, requiresExists }

    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func list(_ k: CodingKeys) throws -> [String] {
            if let s = try? c.decode(String.self, forKey: k) { return [s] }
            return try c.decodeIfPresent([String].self, forKey: k) ?? []
        }
        path = try list(.path); comm = try list(.comm); launchdLabel = try list(.launchdLabel)
        bundleId = try list(.bundleId); requiresExists = try list(.requiresExists)
        pathRegex = try c.decodeIfPresent(String.self, forKey: .pathRegex)
        commRegex = try c.decodeIfPresent(String.self, forKey: .commRegex)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if !path.isEmpty { try c.encode(path, forKey: .path) }
        if !comm.isEmpty { try c.encode(comm, forKey: .comm) }
        if !launchdLabel.isEmpty { try c.encode(launchdLabel, forKey: .launchdLabel) }
        if !bundleId.isEmpty { try c.encode(bundleId, forKey: .bundleId) }
        if !requiresExists.isEmpty { try c.encode(requiresExists, forKey: .requiresExists) }
        try c.encodeIfPresent(pathRegex, forKey: .pathRegex)
        try c.encodeIfPresent(commRegex, forKey: .commRegex)
    }
    var isEmpty: Bool { path.isEmpty && pathRegex == nil && comm.isEmpty && commRegex == nil && launchdLabel.isEmpty && bundleId.isEmpty }
}

public struct KBWhyHigh: Sendable, Codable, Equatable {
    public var cpu: String?
    public var ram: String?
    public var energy: String?
    public var disk: String?
    public var network: String?
}

public struct KBEntry: Sendable, Codable, Identifiable, Equatable {
    public var id: String
    public var match: KBMatch
    public var kind: KBKind
    public var displayName: String
    /// Lowercase slug such as "graphics", "security", "browser".
    public var category: String
    /// One plain sentence: what it is.
    public var oneLiner: String
    public var whatItDoes: String
    /// Only where a real cause is known.
    public var whyHigh: KBWhyHigh?
    public var isNormal: String?
    /// What happens if it stops, only where a source says so. Never advice to quit or kill.
    public var ifStopped: String?
    public var whatToDo: [String]?
    public var related: [String]?
    public var ownerHint: String?
    /// Source ids ("S1"), "man:name(8)", "plist:/path", "info:/path", "path:...", or https URLs.
    public var sources: [String]
    public var evidenceBasis: [String]
    public var confidence: KBConfidence
    public var confidenceNote: String?
    /// macOS version this entry was last checked on (taken from the file when the entry has none).
    public var verifiedMacOS: String?
    public var verifiedDate: String?
}

struct KBFile: Codable {
    struct Verified: Codable { var macos: String; var date: String }
    var schemaVersion: Int
    var verifiedOn: Verified
    var sources: [String: KBSource]?
    var entries: [KBEntry]
}

public struct KBSource: Sendable, Codable, Equatable {
    public var title: String
    public var publisher: String
    public var url: String
    public var license: String
}

/// All entries plus lookup indexes. Immutable after init, so safe to share.
public final class KBIndex: @unchecked Sendable {
    public let entries: [KBEntry]
    public let sourceTable: [String: KBSource]
    public let loadErrors: [String]
    private var byPath: [String: Int] = [:]
    private var byComm: [String: Int] = [:]
    private var byLabel: [String: Int] = [:]
    private var byBundle: [String: Int] = [:]
    private struct Rx { let regex: NSRegularExpression; let entry: Int; let requires: [String] }
    private var pathRx: [Rx] = []
    private var commRx: [(NSRegularExpression, Int)] = []
    private let lock = NSLock()
    private var cache: [String: Int?] = [:]
    private var existsCache: [String: Bool] = [:]

    /// Builds from JSON documents (name, text). Decode or regex problems are collected in loadErrors.
    public init(files: [(name: String, json: String)]) {
        var all: [KBEntry] = []
        var table: [String: KBSource] = [:]
        var errors: [String] = []
        let dec = JSONDecoder()
        dec.keyDecodingStrategy = .convertFromSnakeCase  // the JSON files use snake_case keys
        for f in files {
            do {
                let doc = try dec.decode(KBFile.self, from: Data(f.json.utf8))
                for var e in doc.entries {
                    if e.verifiedMacOS == nil { e.verifiedMacOS = doc.verifiedOn.macos; e.verifiedDate = doc.verifiedOn.date }
                    all.append(e)
                }
                for (k, v) in doc.sources ?? [:] { table[k] = v }
            } catch { errors.append("\(f.name): \(error)") }
        }
        entries = all; sourceTable = table
        // Most specific first: process, then family, then generic; file order inside a rank.
        let rank: (KBKind) -> Int = { $0 == .process ? 0 : ($0 == .family ? 1 : 2) }
        let order = all.indices.sorted { (rank(all[$0].kind), $0) < (rank(all[$1].kind), $1) }
        for i in order {
            let m = all[i].match
            for p in m.path where byPath[Self.exactKey(p)] == nil { byPath[Self.exactKey(p)] = i }
            for c in m.comm where byComm[c] == nil { byComm[c] = i }
            for l in m.launchdLabel where byLabel[l] == nil { byLabel[l] = i }
            for b in m.bundleId where byBundle[b] == nil { byBundle[b] = i }
            if let r = m.pathRegex {
                do { pathRx.append(Rx(regex: try NSRegularExpression(pattern: r), entry: i, requires: m.requiresExists)) }
                catch { errors.append("\(all[i].id): bad path_regex: \(error)") }
            }
            if let r = m.commRegex {
                do { commRx.append((try NSRegularExpression(pattern: r), i)) }
                catch { errors.append("\(all[i].id): bad comm_regex: \(error)") }
            }
        }
        loadErrors = errors
    }

    /// Entry for a process: exact path, exact name, then path and name patterns. Results are cached per (path, name).
    public func entry(path rawPath: String, name: String) -> KBEntry? {
        let path = Self.normalized(rawPath)
        let key = path + "\u{0}" + name
        lock.lock()
        if let hit = cache[key] { lock.unlock(); return hit.map { entries[$0] } }
        lock.unlock()
        let idx = find(path: path, name: name)
        lock.lock(); cache[key] = .some(idx); lock.unlock()
        return idx.map { entries[$0] }
    }

    /// Apple's cryptex volumes mount system parts under /System/Volumes/Preboot/Cryptexes/(OS|App); entries are written for the plain path.
    static func normalized(_ path: String) -> String {
        for prefix in ["/System/Volumes/Preboot/Cryptexes/OS", "/System/Volumes/Preboot/Cryptexes/App", "/System/Cryptexes/OS", "/System/Cryptexes/App", "/Library/Apple"] where path.hasPrefix(prefix + "/") {
            return String(path.dropFirst(prefix.count))
        }
        return path
    }

    /// Key for exact-path lookups: the kernel reports resolved paths (".../SkyLight.framework/Versions/A/Resources/WindowServer")
    /// while launchd plists and ps show the symlinked form, so version folders are dropped on both sides.
    static func exactKey(_ path: String) -> String {
        let p = normalized(path)
        guard p.contains("/Versions/") else { return p }
        var parts = p.split(separator: "/", omittingEmptySubsequences: false)
        var i = 0
        while i < parts.count - 1 {
            if parts[i] == "Versions" { parts.removeSubrange(i...(i + 1)) } else { i += 1 }
        }
        return parts.joined(separator: "/")
    }

    func entry(label: String?, bundleID: String?) -> KBEntry? {
        if let l = label, let i = byLabel[l] { return entries[i] }
        if let b = bundleID, let i = byBundle[b] { return entries[i] }
        return nil
    }

    private func find(path: String, name: String) -> Int? {
        if !path.isEmpty, let i = byPath[Self.exactKey(path)] { return i }
        // A name alone is trusted only for entries that list it; paths of system tools are matched exactly above.
        if let i = byComm[name] { return i }
        // Pattern hits compete by rank (process < family < generic): collect the best rank and take the first.
        var best: Int? = nil
        func consider(_ i: Int) {
            if let b = best {
                let rb = rank(entries[b].kind), ri = rank(entries[i].kind)
                if (ri, i) < (rb, b) { best = i }
            } else { best = i }
        }
        if !path.isEmpty {
            let ns = path as NSString
            let full = NSRange(location: 0, length: ns.length)
            for rx in pathRx {
                guard let m = rx.regex.firstMatch(in: path, range: full) else { continue }
                if !rx.requires.isEmpty {
                    var ok = false
                    for t in rx.requires {
                        var p = t
                        if m.numberOfRanges > 1, m.range(at: 1).location != NSNotFound { p = p.replacingOccurrences(of: "{1}", with: ns.substring(with: m.range(at: 1))) }
                        if exists(p) { ok = true; break }
                    }
                    if !ok { continue }
                }
                consider(rx.entry)
                if rank(entries[rx.entry].kind) == 0 { break }
            }
        }
        if best == nil || rank(entries[best!].kind) > 0 {
            let ns = name as NSString
            let full = NSRange(location: 0, length: ns.length)
            for (rx, i) in commRx where rx.firstMatch(in: name, range: full) != nil { consider(i) }
        }
        return best
    }

    private func rank(_ k: KBKind) -> Int { k == .process ? 0 : (k == .family ? 1 : 2) }

    private func exists(_ p: String) -> Bool {
        lock.lock(); if let c = existsCache[p] { lock.unlock(); return c }; lock.unlock()
        let r = FileManager.default.fileExists(atPath: p)
        lock.lock(); existsCache[p] = r; lock.unlock()
        return r
    }

    /// Direct lookup by id (tests, "related" links).
    public func entry(id: String) -> KBEntry? { entries.first { $0.id == id } }
}

/// The curated knowledge base. Loaded once from the data embedded in the binary.
public enum KB {
    public static let index = KBIndex(files: KBData.files)

    public static var entryCount: Int { index.entries.count }

    /// Explanation for a process, or nil when none is curated. Dictionary lookups plus a few cached regexes.
    public static func entry(for process: ProcessRecord) -> KBEntry? {
        index.entry(path: process.path, name: process.name)
    }

    /// Explanation for an app group: the entry of its main executable (app groups only).
    public static func entry(for group: GroupRecord) -> KBEntry? {
        guard group.kind == .app, let bundle = group.bundlePath else { return nil }
        // The app's own executable: under the bundle, or under a temporary copy of it (AppPaths).
        let prefix = bundle + "/Contents/MacOS/"
        let main = group.processes.filter { $0.path.hasPrefix(prefix) || AppPaths.isMainExecutable($0.path, ofAppLike: bundle) }
            .min { $0.path.count < $1.path.count }
        return main.flatMap { entry(for: $0) }
    }

    /// Same as entry(for:) but can also use the launchd label and bundle id the facts provider found.
    public static func entry(for facts: ProcessFacts) -> KBEntry? {
        index.entry(path: facts.path, name: facts.name) ?? index.entry(label: facts.launchdJob?.label, bundleID: facts.bundleID)
    }
}
