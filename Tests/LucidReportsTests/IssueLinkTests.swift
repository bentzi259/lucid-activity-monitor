import Testing
import Foundation
import LucidCore
@testable import LucidReports

@Suite struct IssueLinkTests {
    @Test func prefillsOnlyTemplateFields() throws {
        var c = Capabilities.current(profile: nil)
        c.modelIdentifier = "Mac16,1"; c.chip = "Apple M4 Pro"; c.macOS = "26.2.0"; c.fanCount = 0
        let url = IssueLink.url(for: c, version: "0.9.0", build: "12")
        #expect(url.absoluteString.hasPrefix("https://github.com/bentzi259/lucid-activity-monitor/issues/new?"))
        let q = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
        #expect(Set(q.keys) == ["template", "version", "macos", "model", "sensors"])
        #expect(q["template"] == "bug.yml" && q["version"] == "0.9.0 (12)" && q["macos"] == "26.2.0" && q["model"] == "Mac16,1, Apple M4 Pro")
        #expect(q["sensors"]!.contains("fans"))
        // every key is a field id of the issue form
        let form = try String(contentsOf: repoRoot.appendingPathComponent(".github/ISSUE_TEMPLATE/bug.yml"), encoding: .utf8)
        for k in ["version", "macos", "model", "sensors"] { #expect(form.contains("id: \(k)\n")) }
        #expect(!url.absoluteString.contains(NSHomeDirectory()) && !url.absoluteString.contains("/Users"))
    }
    @Test func privacyPolicyLink() { #expect(IssueLink.privacyURL.absoluteString == "https://github.com/bentzi259/lucid-activity-monitor/blob/main/docs/PRIVACY.md") }
}
