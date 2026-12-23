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
    private weak var controller: ReportsController?
    private let stack = NSStackView()
    private var example: NSScrollView?
    private let exampleButton = NSButton()
    private var answerButtons: [NSButton] = []

    static let lines = [
        "Sent: your Mac model, chip, macOS and Lucid version, and what failed. Fixed numbers and labels only.",
        "Never sent: process or app names, file paths, your name, or anything you typed.",
        "Reports appear on GitHub only as counts across several Macs. You can change this any time in Settings \u{203A} Privacy.",
    ]

    static func present(on window: NSWindow, controller: ReportsController) {
        let s = ConsentSheet(controller: controller, parent: window)
        current = s
        window.beginSheet(s.panel) { _ in current = nil }
        // A key press meant for another app just as the sheet appears must not count as an answer: the buttons wake up after a moment.
        for b in s.answerButtons { b.isEnabled = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { for b in s.answerButtons { b.isEnabled = true } }
    }

    private init(controller: ReportsController, parent: NSWindow) {
        self.controller = controller
        self.parent = parent
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 260), styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        panel.title = "Problem reports"
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 18, right: 22)
        let head = NSTextField(labelWithString: "Send anonymous problem reports?")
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
        let send = NSButton(title: "Send automatically", target: self, action: #selector(sendAuto))
        send.keyEquivalent = "\r"
        let no = NSButton(title: "Don\u{2019}t send", target: self, action: #selector(dontSend))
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
        if let e = example {
            e.removeFromSuperview(); example = nil; exampleButton.title = "See an example"
        } else {
            exampleButton.title = "Hide example"
            Task { @MainActor in
                let json = await controller?.engine.exampleReport().json() ?? "{}"
                let v = makeJSONView(json)
                stack.insertArrangedSubview(v, at: Self.lines.count + 2)
                example = v
                stack.superview?.layoutSubtreeIfNeeded()
                panel.setContentSize(stack.superview!.fittingSize)
            }
        }
        stack.superview?.layoutSubtreeIfNeeded()
        panel.setContentSize(stack.superview!.fittingSize)
    }

    private func finish(_ c: ReportConsent) {
        controller?.choose(c)
        parent?.endSheet(panel)
        panel.orderOut(nil)
    }
    @objc private func sendAuto() { finish(.on) }
    @objc private func dontSend() { finish(.off) }
}
