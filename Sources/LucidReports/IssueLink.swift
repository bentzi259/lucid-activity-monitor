import Foundation
import LucidCore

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
}
