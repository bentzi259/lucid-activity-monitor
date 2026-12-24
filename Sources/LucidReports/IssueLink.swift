import Foundation
import LucidCore
import LucidShared

/// Help > Report a Problem…: a pre-filled "new issue" page on GitHub (template bug.yml). Only version, macOS, model, chip and the sensors this Mac does not report: no process names, no paths.
public enum IssueLink {
    public static let repo = "https://github.com/bentzi259/lucid-activity-monitor"
    public static let privacyURL = URL(string: "\(repo)/blob/main/docs/PRIVACY.md")!

    public static func fields(for c: Capabilities, version: String?, build: String?) -> [(String, String)] {
        let missing = MachineContext.missing(c).map(\.rawValue).joined(separator: ", ")
        let v = [version, build.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        let model = [c.modelIdentifier, c.chip].compactMap { $0 }.joined(separator: ", ")
        return [("template", "bug.yml"), ("version", v), ("macos", c.macOS), ("model", model), ("sensors", missing.isEmpty ? "none missing" : missing)]
    }

    public static func url(for c: Capabilities, version: String?, build: String?) -> URL {
        var comps = URLComponents(string: "\(repo)/issues/new")!
        comps.queryItems = fields(for: c, version: version, build: build).map { URLQueryItem(name: $0.0, value: $0.1) }
        return comps.url!
    }

    // MARK: after a crash (template crash.yml)

    /// The longest "new issue" link we build. GitHub and browsers accept more, but a long link is fragile.
    public static let maxCrashURLLength = 6000

    /// The text for the issue form's "log" field: the signature, the exception type and the frames inside Lucid's own binary (image UUID + offset).
    /// Nothing else from the crash file: no paths, no user names, no other apps' frames. `maxFrames` is lowered until the whole link fits.
    public static func crashLog(_ f: CrashFinding, maxFrames: Int) -> String {
        var lines = ["Crash signature: \(f.signature)"]
        if !f.exception.isEmpty { lines.append("Exception: \(f.exception)") }
        let frames = f.frames.prefix(maxFrames)
        if !frames.isEmpty { lines.append("Lucid frames (image UUID + offset):"); lines += frames.map { "\($0.imageUUID) +\($0.offset)" } }
        return lines.joined(separator: "\n")
    }

    public static func crashURL(for f: CrashFinding, capabilities c: Capabilities, version: String?, build: String?) -> URL {
        let v = [f.appVersion ?? version, (f.build.map(String.init) ?? build).map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        let model = [c.modelIdentifier, c.chip].compactMap { $0 }.joined(separator: ", ")
        func make(_ frames: Int) -> URL {
            var comps = URLComponents(string: "\(repo)/issues/new")!
            comps.queryItems = [("template", "crash.yml"), ("title", "Crash: \(f.signature.prefix(8))"), ("version", v), ("macos", c.macOS), ("model", model), ("log", crashLog(f, maxFrames: frames))]
                .map { URLQueryItem(name: $0.0, value: $0.1) }
            return comps.url!
        }
        var n = f.frames.count
        var u = make(n)
        while u.absoluteString.count > maxCrashURLLength && n > 0 { n = n > 8 ? n / 2 : n - 1; u = make(n) }
        return u
    }
}

/// A new crash of Lucid found on launch, reduced to what a report may carry (see CrashReportParser).
public struct CrashFinding: Equatable, Sendable {
    public var signature: String
    public var frames: [ProblemReport.Frame]
    public var appVersion: String?
    public var build: Int?
    public var timestamp: Int
    /// "EXC_BAD_ACCESS/SIGSEGV" style; empty unless it matches that fixed shape.
    public var exception: String
    public init(signature: String, frames: [ProblemReport.Frame], appVersion: String?, build: Int?, timestamp: Int, exception: String) {
        self.signature = signature; self.frames = frames; self.appVersion = appVersion; self.build = build; self.timestamp = timestamp; self.exception = exception
    }
    static func cleanException(_ seed: String) -> String { seed.range(of: "^[A-Z_0-9]{1,30}/[A-Z_0-9]{0,30}$", options: .regularExpression) != nil ? seed : "" }
}

/// "Lucid quit unexpectedly last time. Help fix it?" The question is asked at most once per crash signature, never in diagnostics / test runs.
public enum CrashPrompt {
    public static let shownKey = "CrashPromptShown"
    public static let maxRemembered = 50

    /// The first finding that has not been asked about yet, or nil (always nil in diagnostics, or when `force` is false and nothing is new).
    public static func pick(_ findings: [CrashFinding], defaults: UserDefaults = .standard, diagnostics: Bool = Diagnostics.enabled) -> CrashFinding? {
        guard !diagnostics else { return nil }
        let shown = Set(defaults.stringArray(forKey: shownKey) ?? [])
        return findings.last { !shown.contains($0.signature) }
    }
    public static func markShown(_ f: CrashFinding, defaults: UserDefaults = .standard) {
        var l = defaults.stringArray(forKey: shownKey) ?? []
        if !l.contains(f.signature) { l.append(f.signature) }
        defaults.set(Array(l.suffix(maxRemembered)), forKey: shownKey)
    }
}
