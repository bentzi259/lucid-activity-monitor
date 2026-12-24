import AppKit

/// Settings > Speed test: the switch for the automatic daily test and what it does.
@MainActor
final class SpeedSettingsSection: NSObject {
    private let toggle: NSButton
    let view: NSStackView

    override init() {
        toggle = NSButton(checkboxWithTitle: "Test speed automatically", target: nil, action: nil)
        view = NSStackView()
        super.init()
        toggle.target = self; toggle.action = #selector(toggled)
        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = 8
        let head = NSTextField(labelWithString: "Speed test")
        head.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        let note = NSTextField(wrappingLabelWithString: Self.explanation)
        note.font = NSFont.systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 476
        for v in [head, toggle, note] { view.addArrangedSubview(v) }
        refresh()
    }

    static let explanation = "When you open Network and the last test is over an hour old, and once a day in the background. Never on a hotspot or in Low Data Mode. A test downloads as fast as your line allows for up to 10 seconds, from Apple\u{2019}s servers."

    func refresh() { toggle.state = SpeedTestController.shared.settings.autoEnabled ? .on : .off }
    @objc private func toggled() { SpeedTestController.shared.settings.autoEnabled = toggle.state == .on }
}
