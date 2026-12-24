import AppKit
import LucidReports

/// Settings > Privacy > Problem reports: the on/off switch for automatic problem reports, the last report as sent, and the privacy policy.
@MainActor
final class PrivacySettingsSection: NSObject {
    let toggle: NSButton
    let note: NSTextField
    let buttons: NSStackView

    override init() {
        toggle = NSButton(checkboxWithTitle: "Send problem reports automatically", target: nil, action: nil)
        note = SettingsForm.note("If Lucid crashes or a sensor fails, it can send an anonymous report: Mac model, chip, macOS and Lucid version, and what failed. Never process names, paths or anything you typed. Made public only as counts across several Macs.")
        let last = NSButton(title: "View last report\u{2026}", target: nil, action: nil)
        let policy = NSButton(title: "Privacy policy", target: nil, action: nil)
        buttons = NSStackView(views: [last, policy])
        super.init()
        toggle.target = self; toggle.action = #selector(toggled)
        last.target = self; last.action = #selector(viewLast)
        policy.target = self; policy.action = #selector(openPolicy)
        buttons.spacing = 10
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
