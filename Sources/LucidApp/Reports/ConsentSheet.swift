import AppKit
import LucidReports

/// A scrollable, selectable, monospaced JSON view used by the consent sheet ("See an example") and Settings ("View last report").
@MainActor
func makeJSONView(_ text: String, width: CGFloat = 440, height: CGFloat = 200) -> NSScrollView {
    let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: height))
    tv.isEditable = false
    tv.isSelectable = true
    tv.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    tv.textContainerInset = NSSize(width: 6, height: 6)
    tv.string = text
    tv.backgroundColor = .textBackgroundColor
    let sv = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: height))
    sv.documentView = tv
    sv.hasVerticalScroller = true
    sv.borderType = .lineBorder
    sv.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([sv.widthAnchor.constraint(equalToConstant: width), sv.heightAnchor.constraint(equalToConstant: height)])
    return sv
}

/// First-launch question, shown as a sheet after the window appears (never blocks start-up). Nothing is sent before a button is pressed.
@MainActor
final class ConsentSheet: NSObject {
    private static var current: ConsentSheet?
    private let panel: NSPanel
    private weak var parent: NSWindow?
    private let onAnswer: (Bool) -> Void
    private let example: @MainActor () async -> String
    private let stack = NSStackView()
    private var exampleView: NSScrollView?
    private let exampleButton = NSButton()
    private var answerButtons: [NSButton] = []

    static let title = "Share anonymous usage statistics and problem reports?"
    static let lines = [
        "Usage statistics: your Mac model, chip, macOS and Lucid version, which pages and features are used, and a random install ID that counts each Mac once. Counts and labels only.",
        "Problem reports: what failed, if Lucid crashes or a sensor stops answering. They appear on GitHub only as counts across several Macs.",
        "Never sent: process or app names, file paths, your name, speed-test results or anything you typed. No account, and no IP address is stored.",
        "Turn each one off any time in Settings \u{203A} Privacy, where you can also see exactly what is sent.",
    ]
    /// The two answers. The first is the default button (Return); the second is Escape.
    static let shareTitle = "Share anonymously"
    static let dontShareTitle = "Don\u{2019}t share"

    static func present(on window: NSWindow, controller: ReportsController) {
        let s = ConsentSheet(parent: window, onAnswer: { controller.choose(share: $0) }, example: {
            let usage = TelemetryController.shared.engine.exampleJSON()
            let report = await controller.engine.exampleReport().json()
            return "// Usage statistics (one request)\n" + usage + "\n\n// Problem report (only if something fails)\n" + report
        })
        current = s
        window.beginSheet(s.panel) { _ in current = nil }
        // A key press meant for another app just as the sheet appears must not count as an answer: the buttons wake up after a moment.
        for b in s.answerButtons { b.isEnabled = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { for b in s.answerButtons { b.isEnabled = true } }
    }

    /// `onAnswer(true)` = Share anonymously. The sheet never answers by itself: nothing is shared before a button is pressed.
    init(parent: NSWindow?, onAnswer: @escaping (Bool) -> Void, example: @escaping @MainActor () async -> String) {
        self.onAnswer = onAnswer
        self.example = example
        self.parent = parent
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 260), styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        panel.title = "Privacy"
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 18, right: 22)
        let head = NSTextField(wrappingLabelWithString: Self.title)
        head.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        stack.addArrangedSubview(head)
        for l in Self.lines {
            let t = NSTextField(wrappingLabelWithString: l)
            t.font = NSFont.systemFont(ofSize: 12.5)
            t.preferredMaxLayoutWidth = 436
            stack.addArrangedSubview(t)
        }
        exampleButton.title = "See an example"
        exampleButton.bezelStyle = .inline
        exampleButton.target = self; exampleButton.action = #selector(toggleExample)
        stack.addArrangedSubview(exampleButton)
        let send = NSButton(title: Self.shareTitle, target: self, action: #selector(sendAuto))
        send.keyEquivalent = "\r"
        let no = NSButton(title: Self.dontShareTitle, target: self, action: #selector(dontSend))
        no.keyEquivalent = "\u{1b}"
        answerButtons = [send, no]
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [spacer, no, send])
        row.spacing = 10
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalToConstant: 436).isActive = true
        let holder = NSView()
        holder.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: holder.leadingAnchor), stack.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            stack.topAnchor.constraint(equalTo: holder.topAnchor), stack.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
            holder.widthAnchor.constraint(equalToConstant: 480),
        ])
        panel.contentView = holder
        holder.layoutSubtreeIfNeeded()
        panel.setContentSize(holder.fittingSize)
    }

    @objc private func toggleExample() {
        if let e = exampleView {
            e.removeFromSuperview(); exampleView = nil; exampleButton.title = "See an example"
        } else {
            exampleButton.title = "Hide example"
            Task { @MainActor in
                let json = await example()
                let v = makeJSONView(json, height: 260)
                stack.insertArrangedSubview(v, at: Self.lines.count + 2)
                exampleView = v
                stack.superview?.layoutSubtreeIfNeeded()
                panel.setContentSize(stack.superview!.fittingSize)
            }
        }
        stack.superview?.layoutSubtreeIfNeeded()
        panel.setContentSize(stack.superview!.fittingSize)
    }

    /// For tests: the answer buttons in order (Don't share, Share anonymously) and which one answers on Return.
    var answerButtonInfo: [(title: String, isDefault: Bool, enabled: Bool)] { answerButtons.reversed().map { ($0.title, $0.keyEquivalent == "\r", $0.isEnabled) } }
    func press(_ share: Bool) { finish(share) }

    private func finish(_ share: Bool) {
        onAnswer(share)
        parent?.endSheet(panel)
        panel.orderOut(nil)
    }
    @objc private func sendAuto() { finish(true) }
    @objc private func dontSend() { finish(false) }
}
