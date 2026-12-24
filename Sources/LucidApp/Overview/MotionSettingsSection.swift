import AppKit

/// Settings > General > Motion: the same choice as View > Motion (Full, Calm, Still), with what each one does.
@MainActor
final class MotionSettingsSection: NSObject {
    let picker: NSSegmentedControl
    let note: NSTextField
    private var token: NSObjectProtocol?

    override init() {
        picker = NSSegmentedControl(labels: MotionSetting.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
        note = NSTextField(wrappingLabelWithString: "")
        super.init()
        picker.target = self; picker.action = #selector(picked)
        picker.setAccessibilityLabel("Motion")
        note.font = NSFont.systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = SettingsForm.controlWidth
        note.isSelectable = false
        note.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true   // three lines: the note never changes the tab's height
        token = NotificationCenter.default.addObserver(forName: MotionSetting.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    isolated deinit { if let token { NotificationCenter.default.removeObserver(token) } }

    func refresh() {
        let current = MotionSetting.current
        picker.selectedSegment = MotionSetting.allCases.firstIndex(of: current) ?? 0
        note.stringValue = Self.explanation(current, reduceMotion: MotionSetting.reduceMotion)
    }

    @objc private func picked() {
        let all = MotionSetting.allCases
        guard all.indices.contains(picker.selectedSegment) else { return }
        MotionSetting.current = all[picker.selectedSegment]
    }

    static func explanation(_ m: MotionSetting, reduceMotion: Bool) -> String {
        let what: String
        switch m {
        case .full: what = "Full: the pictures move smoothly all the time. On battery, in Low Power Mode or when the Mac is hot, Lucid switches to Calm by itself."
        case .calm: what = "Calm: slower, lighter motion that settles between updates. Uses the least energy while still moving."
        case .still: what = "Still: no animation at all; the pictures redraw only when the numbers change."
        }
        return reduceMotion ? what + " Reduce Motion is on in System Settings, so Lucid stays Still." : what
    }
}
