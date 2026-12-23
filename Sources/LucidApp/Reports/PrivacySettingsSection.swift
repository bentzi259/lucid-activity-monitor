import AppKit
import LucidReports

/// Settings > Privacy: the on/off switch for automatic problem reports, the last report as sent, and the privacy policy.
@MainActor
final class PrivacySettingsSection: NSObject {
    private let toggle: NSButton
    let view: NSStackView

    override init() {
        toggle = NSButton(checkboxWithTitle: "Send problem reports automatically", target: nil, action: nil)
        view = NSStackView()
        super.init()
        toggle.target = self; toggle.action = #selector(toggled)
        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = 8
        let head = NSTextField(labelWithString: "Privacy")
        head.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        let note = NSTextField(wrappingLabelWithString: "If Lucid crashes or a sensor fails, it can send an anonymous report: Mac model, chip, macOS and Lucid version, and what failed. Never process names, paths or anything you typed. Reports become public GitHub issues only as counts across several Macs.")
        note.font = NSFont.systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 476
        let last = NSButton(title: "View last report\u{2026}", target: self, action: #selector(viewLast))
        let policy = NSButton(title: "Open privacy policy", target: self, action: #selector(openPolicy))
        let buttons = NSStackView(views: [last, policy])
        buttons.spacing = 10
        for v in [head, toggle, note, buttons] { view.addArrangedSubview(v) }
        refresh()
    }

    func refresh() { toggle.state = ReportsController.shared.settings.consent == .on ? .on : .off }

    @objc private func toggled() { ReportsController.shared.choose(toggle.state == .on ? .on : .off) }

    @objc private func openPolicy() { NSWorkspace.shared.open(IssueLink.privacyURL) }

    @objc private func viewLast() {
        Task { @MainActor in
            let c = ReportsController.shared
            let last = await c.engine.lastReportJSON()
            let alert = NSAlert()
            alert.messageText = last == nil ? "No report yet" : "Last report"
            alert.informativeText = last == nil ? "Lucid has not made one. This is what a report looks like:" : "This is exactly what is sent, and all of it."
            let shown: String
            if let last { shown = last } else { shown = await c.engine.exampleReport().json() }
            alert.accessoryView = makeJSONView(shown)
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }
}
