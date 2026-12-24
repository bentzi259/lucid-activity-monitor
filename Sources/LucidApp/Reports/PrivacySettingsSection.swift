import AppKit
import LucidReports

/// Settings > Privacy: the two switches (usage statistics, problem reports), what is sent, reset of the install ID, last report and policy.
@MainActor
final class PrivacySettingsSection: NSObject {
    let usageToggle = NSButton(checkboxWithTitle: "Usage statistics", target: nil, action: nil)
    let usageNote: NSTextField
    let reportsToggle = NSButton(checkboxWithTitle: "Problem reports", target: nil, action: nil)
    let reportsNote: NSTextField
    let showSent = NSButton(title: "Show what is sent\u{2026}", target: nil, action: nil)
    let resetID = NSButton(title: "Reset ID", target: nil, action: nil)
    let buttons: NSStackView
    /// Kept for callers that read the problem-reports switch.
    var toggle: NSButton { reportsToggle }

    override init() {
        usageNote = SettingsForm.note("Which pages and features you use, as counts, with your Mac model and macOS version.")
        reportsNote = SettingsForm.note("If Lucid crashes or a sensor fails, an anonymous report of what failed. Made public only as counts.")
        let last = NSButton(title: "View last report\u{2026}", target: nil, action: nil)
        let policy = NSButton(title: "Privacy policy", target: nil, action: nil)
        let row1 = NSStackView(views: [showSent, resetID]); row1.spacing = 10
        let row2 = NSStackView(views: [last, policy]); row2.spacing = 10
        buttons = NSStackView(views: [row1, row2])
        buttons.orientation = .vertical; buttons.alignment = .leading; buttons.spacing = 8
        super.init()
        usageToggle.target = self; usageToggle.action = #selector(usageToggled)
        reportsToggle.target = self; reportsToggle.action = #selector(reportsToggled)
        showSent.target = self; showSent.action = #selector(showWhatIsSent)
        resetID.target = self; resetID.action = #selector(resetInstallID)
        last.target = self; last.action = #selector(viewLast)
        policy.target = self; policy.action = #selector(openPolicy)
        refresh()
    }

    func refresh() {
        usageToggle.state = TelemetrySettings.current.usageEnabled ? .on : .off
        reportsToggle.state = TelemetrySettings.current.problemReportsEnabled ? .on : .off
    }

    @objc private func usageToggled() {
        TelemetrySettings.current.usageEnabled = usageToggle.state == .on
        if usageToggle.state == .on { Task.detached { [e = TelemetryController.shared.engine] in await e.flush() } }
    }
    @objc private func reportsToggled() {
        TelemetrySettings.current.problemReportsEnabled = reportsToggle.state == .on
        if reportsToggle.state == .on { Task { [e = ReportsController.shared.engine] in await e.flush() } }
    }
    @objc private func resetInstallID() { TelemetrySettings.current.resetInstallID() }
    @objc private func openPolicy() { NSWorkspace.shared.open(IssueLink.privacyURL) }

    @objc private func showWhatIsSent() {
        let alert = NSAlert()
        alert.messageText = "What is sent"
        alert.informativeText = "Exactly what waits to be sent and the last request that was sent, and all of it."
        alert.accessoryView = makeJSONView(TelemetryPreview.currentPayloadJSON())
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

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
