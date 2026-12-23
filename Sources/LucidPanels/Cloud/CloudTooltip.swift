import AppKit
import LucidDesign

/// Small dark glass card shown next to the hovered node. Plain views; changes only on hover.
@MainActor
final class CloudTooltip: NSView {
    private let title = NSTextField(labelWithString: "")
    private let sub = NSTextField(labelWithString: "")
    private let stats = NSTextField(labelWithString: "")
    private let blurb = NSTextField(wrappingLabelWithString: "")
    private let maxW: CGFloat = 250

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.75
        title.font = .systemFont(ofSize: 12.5, weight: .semibold)
        sub.font = .systemFont(ofSize: 11, weight: .regular)
        stats.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        blurb.font = .systemFont(ofSize: 11, weight: .regular)
        blurb.preferredMaxLayoutWidth = maxW - 20
        blurb.maximumNumberOfLines = 4
        for v in [title, sub, stats, blurb] { v.lineBreakMode = .byTruncatingTail; addSubview(v) }
        isHidden = true
        setLight(false)
    }

    /// Dark glass tooltip on the dark cloud, light frosted card on the light cloud.
    func setLight(_ light: Bool) {
        layer?.backgroundColor = light ? NSColor(srgbRed: 0.985, green: 0.98, blue: 1, alpha: 0.95).cgColor : NSColor(srgbRed: 0.06, green: 0.06, blue: 0.13, alpha: 0.92).cgColor
        layer?.borderColor = light ? NSColor(srgbRed: 0.33, green: 0.30, blue: 0.78, alpha: 0.30).cgColor : NSColor(srgbRed: 0.55, green: 0.5, blue: 1, alpha: 0.35).cgColor
        title.textColor = light ? NSColor(srgbRed: 0.08, green: 0.09, blue: 0.29, alpha: 1) : .white
        sub.textColor = light ? NSColor(srgbRed: 0.08, green: 0.09, blue: 0.29, alpha: 0.72) : NSColor(white: 1, alpha: 0.62)
        stats.textColor = light ? NSColor(srgbRed: 0.03, green: 0.38, blue: 0.55, alpha: 1) : NSColor(srgbRed: 0.7, green: 0.9, blue: 1, alpha: 0.95)
        blurb.textColor = light ? NSColor(srgbRed: 0.08, green: 0.09, blue: 0.29, alpha: 0.85) : NSColor(white: 1, alpha: 0.78)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func set(_ n: CloudNode) {
        title.stringValue = n.name
        sub.stringValue = "App: \(n.groupName)"
        let cpu = n.cpuCores.map { Fmt.cores($0) } ?? Fmt.unavailable
        let mem = n.footprintBytes.map { Fmt.bytes($0) } ?? Fmt.unavailable
        stats.stringValue = "CPU \(cpu)   Memory \(mem)"
        var tip = ""
        if n.footprintBytes == nil { tip = Fmt.unavailableTip }
        blurb.stringValue = [n.oneLiner, tip.isEmpty ? nil : "Memory: \(tip)"].compactMap { $0 }.joined(separator: "\n")
        blurb.isHidden = blurb.stringValue.isEmpty
        let w = maxW
        var y: CGFloat = 8
        var items: [(NSView, CGFloat)] = []
        if !blurb.isHidden {
            let h = blurb.sizeThatFits(NSSize(width: w - 20, height: 200)).height
            items.append((blurb, h))
        }
        items += [(stats, 15), (sub, 14), (title, 16)]
        for (v, h) in items { v.frame = NSRect(x: 10, y: y, width: w - 20, height: h); y += h + 3 }
        setFrameSize(NSSize(width: w, height: y + 5))
    }
}
