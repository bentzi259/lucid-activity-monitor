import Foundation
import LucidCore

// On-device AI explanation for a process that has no knowledge-base entry.
// Everything in this file is pure (no model, no UI) so the tests can pin it: the prompt, the safety clamp,
// the cache key, the cache and the availability-to-UI mapping. The Apple model sits behind `AIModelClient`.

// MARK: input

/// The local facts the model may see. Nothing else is ever put in the prompt.
public struct AIInput: Sendable, Equatable {
    public var name: String
    public var bundleID: String?
    public var path: String
    public var signer: String?          // "Apple", "Developer ID (Team X)", "ad-hoc", "unsigned"
    public var parentName: String?
    public var launchdLabel: String?
    public var launchdDomain: String?   // "system daemon", "user agent", ...
    public var user: String
    public var uid: UInt32
    public var pid: Int32
    public var cpuCores: Double?
    public var footprintBytes: UInt64?
    public var energyW: Double?
    /// Modification time of the executable (part of the cache key: a new build asks again).
    public var binaryMTime: Date?

    public init(name: String, bundleID: String? = nil, path: String, signer: String? = nil, parentName: String? = nil,
                launchdLabel: String? = nil, launchdDomain: String? = nil, user: String, uid: UInt32, pid: Int32 = 0,
                cpuCores: Double? = nil, footprintBytes: UInt64? = nil, energyW: Double? = nil, binaryMTime: Date? = nil) {
        self.name = name; self.bundleID = bundleID; self.path = path; self.signer = signer; self.parentName = parentName
        self.launchdLabel = launchdLabel; self.launchdDomain = launchdDomain; self.user = user; self.uid = uid; self.pid = pid
        self.cpuCores = cpuCores; self.footprintBytes = footprintBytes; self.energyW = energyW; self.binaryMTime = binaryMTime
    }

    /// Built from what the inspector already gathered for the selected process.
    public static func make(process p: ProcessRecord, facts f: ProcessFacts) -> AIInput {
        var signer: String?
        if let s = f.signer {
            switch s.kind {
            case .apple: signer = "Apple"
            case .appStore: signer = "Mac App Store"
            case .developerID(let team, let name): signer = "Developer ID \(name.isEmpty ? team : name)"
            case .adHoc: signer = "ad-hoc (no developer identity)"
            case .unsigned: signer = "unsigned"
            case .unknown: signer = nil
            }
        }
        let path = f.path.isEmpty ? p.path : f.path
        let mtime = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        return AIInput(name: p.name, bundleID: f.bundleID, path: path, signer: signer, parentName: f.parentChain.first?.name,
                       launchdLabel: f.launchdJob?.label, launchdDomain: f.launchdJob?.domain,
                       user: AIInput.userName(p.uid), uid: p.uid, pid: p.pid, cpuCores: p.cpuCores,
                       footprintBytes: p.footprint, energyW: p.energyW, binaryMTime: mtime)
    }

    static func userName(_ uid: UInt32) -> String {
        if let pw = getpwuid(uid), let n = pw.pointee.pw_name { return String(cString: n) }
        return "uid \(uid)"
    }
}

// MARK: guess

public enum AICategory: String, Sendable, CaseIterable, Codable {
    case systemService = "system service"
    case appHelper = "app helper"
    case backgroundAgent = "background agent"
    case developerTool = "developer tool"
    case browserComponent = "browser component"
    case driverOrExtension = "driver or extension"
    case securitySoftware = "security software"
    case updater = "updater"
    case other = "other"
}

/// What the model said, before the safety clamp.
public struct AIRawGuess: Sendable, Equatable {
    public var explanation: String
    public var category: String
    public var safeToQuit: Bool
    public init(explanation: String, category: String, safeToQuit: Bool) {
        self.explanation = explanation; self.category = category; self.safeToQuit = safeToQuit
    }
}

/// What the app may show. Always labelled "AI guess" in the UI.
public struct AIGuess: Sendable, Equatable, Codable {
    public var explanation: String
    public var category: AICategory
    /// Already clamped: false for every system, root or launchd process whatever the model said.
    public var safeToQuit: Bool
    /// True when the model said "safe to quit" and the clamp overruled it.
    public var clamped: Bool
    public init(explanation: String, category: AICategory, safeToQuit: Bool, clamped: Bool = false) {
        self.explanation = explanation; self.category = category; self.safeToQuit = safeToQuit; self.clamped = clamped
    }
}

// MARK: prompt

public enum AIPrompt {
    public static let maxExplanationChars = 220

    public static let instructions = """
    You explain macOS processes to a non-technical Mac owner. You are given only facts read from this Mac. \
    Say what the process most likely is and does, in one or two plain sentences of at most 200 characters. \
    If the facts are not enough to be sure, say "Probably" and keep it general; never invent a vendor, product or feature. \
    Pick the closest category. Say a process is safe to quit only if it is clearly a normal user app or its helper; \
    if it runs as root, belongs to macOS or is a launchd daemon, it is not safe to quit.
    """

    /// The prompt: one line per known fact, unknown facts left out.
    public static func build(_ i: AIInput) -> String {
        var lines = ["Explain this macOS process.", "Executable name: \(i.name)"]
        if let b = i.bundleID, !b.isEmpty { lines.append("Bundle identifier: \(b)") }
        if !i.path.isEmpty { lines.append("Path: \(i.path)") }
        if let s = i.signer { lines.append("Code signature: \(s)") }
        if let p = i.parentName, !p.isEmpty { lines.append("Started by: \(p)") }
        if let l = i.launchdLabel {
            lines.append("launchd job: \(l)" + (i.launchdDomain.map { " (\($0))" } ?? ""))
        }
        lines.append("Runs as user: \(i.user)" + (i.uid == 0 ? " (root)" : ""))
        var use: [String] = []
        if let c = i.cpuCores { use.append(String(format: "CPU %.2f cores", c)) }
        if let m = i.footprintBytes { use.append(String(format: "memory %.0f MB", Double(m) / 1_048_576)) }
        if let e = i.energyW { use.append(String(format: "energy %.2f W", e)) }
        if !use.isEmpty { lines.append("Right now: " + use.joined(separator: ", ")) }
        return lines.joined(separator: "\n")
    }
}

// MARK: safety clamp

public enum AISafety {
    static let systemPrefixes = ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/usr/bin/", "/bin/",
                                 "/Library/Apple/", "/Library/Frameworks/", "/private/var/db/"]

    /// True for what the app must never call safe to quit: root, anything in the system folders,
    /// launchd itself, any launchd daemon, anything from com.apple.* launchd labels or bundles.
    public static func isProtected(_ i: AIInput) -> Bool {
        if i.uid == 0 || i.pid == 1 || i.name == "launchd" { return true }
        if systemPrefixes.contains(where: { i.path.hasPrefix($0) }) { return true }
        if let d = i.launchdDomain?.lowercased(), d.contains("daemon") || d.hasPrefix("system") { return true }
        if let l = i.launchdLabel, l.hasPrefix("com.apple.") { return true }
        if let b = i.bundleID, b.hasPrefix("com.apple.") { return true }
        if i.signer == "Apple" { return true }
        return false
    }

    /// Shortens to the cap at a word end, with an ellipsis; strips line breaks.
    public static func shorten(_ s: String, max: Int = AIPrompt.maxExplanationChars) -> String {
        let one = s.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard one.count > max else { return one }
        let cut = String(one.prefix(max - 1))
        let base = cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? cut
        return base.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:.-")) + "\u{2026}"
    }

    public static func clamp(_ raw: AIRawGuess, for input: AIInput) -> AIGuess {
        let cat = AICategory(rawValue: raw.category.lowercased()) ?? .other
        let prot = isProtected(input)
        let safe = raw.safeToQuit && !prot
        return AIGuess(explanation: shorten(raw.explanation), category: cat, safeToQuit: safe, clamped: raw.safeToQuit && prot)
    }
}

// MARK: availability to UI

public enum AIAvailability: Sendable, Equatable {
    case available
    case deviceNotEligible
    case appleIntelligenceOff
    case modelNotReady
    case unknown

    /// The tooltip text (recorded reason). nil when available.
    public var reason: String? {
        switch self {
        case .available: nil
        case .deviceNotEligible: "On-device AI guess unavailable: this Mac does not support Apple Intelligence."
        case .appleIntelligenceOff: "On-device AI guess unavailable: Apple Intelligence is turned off in System Settings."
        case .modelNotReady: "On-device AI guess unavailable: the Apple Intelligence model is not downloaded yet."
        case .unknown: "On-device AI guess unavailable: the model reported no reason."
        }
    }
}

/// What the inspector draws for the AI part.
public enum AIUIState: Sendable, Equatable {
    /// Nothing new on screen. `tooltip` goes into the existing "NOT RATED" tag, nowhere else.
    case hidden(tooltip: String?)
    case loading
    case guess(AIGuess)
}

public enum AIUI {
    public static func state(hasKBEntry: Bool, availability: AIAvailability, cached: AIGuess?, inFlight: Bool) -> AIUIState {
        if hasKBEntry { return .hidden(tooltip: nil) }
        if let c = cached { return .guess(c) }
        guard availability == .available else { return .hidden(tooltip: availability.reason) }
        return inFlight ? .loading : .hidden(tooltip: nil)
    }
}

// MARK: cache

public enum AICacheKey {
    /// Bundle id when there is one, else the path; plus the binary's modification time (whole seconds).
    public static func make(_ i: AIInput) -> String {
        let base: String
        if let b = i.bundleID, !b.isEmpty { base = "bid:" + b } else { base = "path:" + i.path }
        let t = i.binaryMTime.map { String(Int($0.timeIntervalSince1970)) } ?? "0"
        return base + "|" + t
    }
}

public struct AICache: Sendable {
    public struct Entry: Sendable, Codable, Equatable {
        public var key: String
        public var guess: AIGuess
        public var used: Double      // seconds since 1970 of the last use
    }
    public let capacity: Int
    public private(set) var entries: [String: Entry] = [:]

    public init(capacity: Int = 500) { self.capacity = max(1, capacity) }

    public mutating func get(_ key: String, now: Date = Date()) -> AIGuess? {
        guard var e = entries[key] else { return nil }
        e.used = now.timeIntervalSince1970
        entries[key] = e
        return e.guess
    }

    public mutating func put(_ key: String, _ g: AIGuess, now: Date = Date()) {
        entries[key] = Entry(key: key, guess: g, used: now.timeIntervalSince1970)
        while entries.count > capacity, let oldest = entries.values.min(by: { $0.used < $1.used }) {
            entries[oldest.key] = nil
        }
    }

    public func encoded() -> Data? { try? JSONEncoder().encode(entries.values.sorted { $0.used < $1.used }) }

    public static func decode(_ d: Data, capacity: Int = 500) -> AICache {
        var c = AICache(capacity: capacity)
        for e in ((try? JSONDecoder().decode([Entry].self, from: d)) ?? []) { c.entries[e.key] = e }
        while c.entries.count > capacity, let o = c.entries.values.min(by: { $0.used < $1.used }) { c.entries[o.key] = nil }
        return c
    }
}

// MARK: explainer

public protocol AIModelClient: Sendable {
    var availability: AIAvailability { get }
    func generate(instructions: String, prompt: String) async throws -> AIRawGuess
}

public struct AIResult: Sendable, Equatable {
    public var guess: AIGuess
    public var fromCache: Bool
    public var seconds: Double
}

/// Cache + model. One request per unknown process, ever (until the binary changes); no ticking, no retries.
public actor AIExplainer {
    private let client: AIModelClient
    private let file: URL?
    private var cache: AICache
    private var loaded = false

    public init(client: AIModelClient, cacheFile: URL? = AIExplainer.defaultCacheFile, capacity: Int = 500) {
        self.client = client; self.file = cacheFile; self.cache = AICache(capacity: capacity)
    }

    public static var defaultCacheFile: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Lucid/ai-cache.json")
    }

    public nonisolated var availability: AIAvailability { client.availability }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let f = file, let d = try? Data(contentsOf: f) { cache = AICache.decode(d, capacity: cache.capacity) }
    }

    /// Cache only; never calls the model.
    public func cached(_ i: AIInput) -> AIGuess? { load(); return cache.get(AICacheKey.make(i)) }

    /// nil when unavailable, cancelled, or the model failed (then nothing new is shown).
    public func explain(_ i: AIInput) async -> AIResult? {
        load()
        let key = AICacheKey.make(i)
        if let g = cache.get(key) { return AIResult(guess: g, fromCache: true, seconds: 0) }
        guard client.availability == .available else { return nil }
        let t0 = ContinuousClock.now
        do {
            let raw = try await client.generate(instructions: AIPrompt.instructions, prompt: AIPrompt.build(i))
            try Task.checkCancellation()
            let g = AISafety.clamp(raw, for: i)
            cache.put(key, g)
            save()
            let d = ContinuousClock.now - t0
            return AIResult(guess: g, fromCache: false, seconds: Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18)
        } catch { return nil }
    }

    private func save() {
        guard let f = file, let d = cache.encoded() else { return }
        try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: f, options: .atomic)
    }
}
