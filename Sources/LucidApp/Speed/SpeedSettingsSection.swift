import AppKit

/// Settings > Network: the switch for the automatic daily test and what it does.
@MainActor
final class SpeedSettingsSection: NSObject {
    let toggle: NSButton

    override init() {
        toggle = NSButton(checkboxWithTitle: "Test speed automatically", target: nil, action: nil)
        super.init()
        toggle.target = self; toggle.action = #selector(toggled)
        refresh()
    }

    static let explanation = "When you open Network and the last test is over an hour old, and once a day in the background. Never on a hotspot or in Low Data Mode. A test downloads as fast as your line allows for up to 10 seconds, from Apple\u{2019}s servers."

    func refresh() { toggle.state = SpeedTestController.shared.settings.autoEnabled ? .on : .off }
    @objc private func toggled() { SpeedTestController.shared.settings.autoEnabled = toggle.state == .on }
}
