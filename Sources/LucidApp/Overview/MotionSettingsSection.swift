import AppKit

/// Settings > Motion: the same choice as View > Motion (Full, Calm, Still), with what each one does.
@MainActor
final class MotionSettingsSection: NSObject {
    private let picker: NSSegmentedControl
    private let note: NSTextField
    let view: NSStackView
    private var token: NSObjectProtocol?

    override init() {
        picker = NSSegmentedControl(labels: MotionSetting.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
        note = NSTextField(wrappingLabelWithString: "")
        view = NSStackView()
        super.init()
        picker.target = self; picker.action = #selector(picked)
        picker.setAccessibilityLabel("Motion")
        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = 8
        let head = NSTextField(labelWithString: "Motion")
        head.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        note.font = NSFont.systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 476
        for v in [head, picker, note] { view.addArrangedSubview(v) }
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
