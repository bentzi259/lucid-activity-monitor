import AppKit
import LucidCore

/// Settings > "Identity sources": one switch per source of process labels. Everything is read on this Mac and
/// nothing is sent anywhere or written to the history or to exports.
@MainActor
final class IdentitySettingsWindow: NSObject {
    private let window: NSWindow
    private var boxes: [IdentitySource: NSButton] = [:]
    private let motion = MotionSettingsSection()
    private let speed = SpeedSettingsSection()
    private let privacy = PrivacySettingsSection()

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 360), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 20, right: 22)
        let head = NSTextField(labelWithString: "Identity sources")
        head.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        stack.addArrangedSubview(head)
        let intro = NSTextField(wrappingLabelWithString: "These turn a process name like \u{201C}claude\u{201D} or \u{201C}Code Helper\u{201D} into what it is doing. Everything is read on this Mac. Nothing is sent anywhere, and the labels are never written to the history or to exports.")
        intro.font = NSFont.systemFont(ofSize: 12)
        intro.textColor = .secondaryLabelColor
        intro.preferredMaxLayoutWidth = 476
        stack.addArrangedSubview(intro)
        for s in IdentitySource.allCases {
            let b = NSButton(checkboxWithTitle: s.title, target: self, action: #selector(toggled(_:)))
            b.state = IdentitySettings.isOn(s) ? .on : .off
            b.identifier = NSUserInterfaceItemIdentifier(s.rawValue)
            boxes[s] = b
            let d = NSTextField(wrappingLabelWithString: s.detail)
            d.font = NSFont.systemFont(ofSize: 11)
            d.textColor = .secondaryLabelColor
            d.preferredMaxLayoutWidth = 450
            let row = NSStackView(views: [b, d])
            row.orientation = .vertical
            row.alignment = .leading
            row.spacing = 2
            d.setContentHuggingPriority(.defaultLow, for: .horizontal)
            stack.addArrangedSubview(row)
        }
        let rule = NSBox(); rule.boxType = .separator
        stack.addArrangedSubview(rule)
        rule.widthAnchor.constraint(equalToConstant: 476).isActive = true
        stack.addArrangedSubview(motion.view)
        stack.addArrangedSubview(speed.view)
        stack.addArrangedSubview(privacy.view)
        let holder = NSView()
        holder.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: holder.leadingAnchor), stack.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            stack.topAnchor.constraint(equalTo: holder.topAnchor), stack.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
            holder.widthAnchor.constraint(equalToConstant: 520),
        ])
        window.contentView = holder
        holder.layoutSubtreeIfNeeded()
        window.setContentSize(holder.fittingSize)
    }

    func show() {
        for (s, b) in boxes { b.state = IdentitySettings.isOn(s) ? .on : .off }
        motion.refresh()
        speed.refresh()
        privacy.refresh()
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func toggled(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let s = IdentitySource(rawValue: id) else { return }
        IdentitySettings.set(s, sender.state == .on)
    }
}
