import AppKit
import LucidCore
import LucidInsight
import LucidDesign

/// The "Why is my Mac slow?" card. Text is laid out by hand so `fittingHeight(forWidth:)` is exact
/// (the same function measures and places).
@MainActor
public final class DiagnosisCardView: NSView {
    public weak var delegate: PanelsDelegate?

    private static let maxShown = 6
    private let padX: CGFloat = 14
    private let padY: CGFloat = 12
    private let textInset: CGFloat = 18   // dot column

    private struct Item {
        let finding: Finding
        let dotColor: NSColor
        let text: NSTextField
        let advice: [NSTextField]
        let linkHint: NSTextField?
        let links: [LinkLabel]
    }

    private var findings: [Finding] = []
    private var names: [String: String] = [:]
    private let titleLabel = makeLabel("", font: PT.cardTitleFont, lines: 0)
    private var moreLabel: NSTextField?
    private var items: [Item] = []
    private var dotRects: [NSRect] = []
    private var lastHeight: CGFloat = 0

    public override var isFlipped: Bool { true }

    public override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(titleLabel)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Why your Mac is slow")
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Replace the findings. `names` maps group/process ids to display names (the shell knows them);
    /// ids without a name are shown from their path or pid.
    public func update(findings new: [Finding], names newNames: [String: String] = [:]) {
        if new == findings && newNames == names { return }
        findings = new
        names = newNames
        rebuild()
    }

    /// Height the card needs for the current findings at the given width (0 = hide).
    public func fittingHeight(forWidth width: CGFloat) -> CGFloat {
        guard !findings.isEmpty, width > 40 else { return 0 }
        return place(width: width, apply: false)
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: fittingHeight(forWidth: bounds.width > 40 ? bounds.width : 640))
    }

    // MARK: build

    private func resourceColor(_ f: Finding) -> NSColor {
        let key = f.id.lowercased()
        let table: [(String, NSColor)] = [
            ("memory", Tokens.memory), ("swap", Tokens.memory), ("cpu", Tokens.cpu), ("build", Tokens.cpu),
            ("energy", Tokens.energy), ("battery", Tokens.energy), ("gpu", Tokens.gpu), ("disk", Tokens.disk),
            ("network", Tokens.network), ("thermal", Tokens.energy),
        ]
        for (k, c) in table where key.hasPrefix(k) || key.contains(k) { return c }
        switch f.severity {
        case .critical: return PT.bad
        case .warning: return PT.caution
        case .info: return PT.info
        }
    }

    private func displayName(_ id: String) -> String { names[id] ?? PanelFmt.nameFromID(id) }

    private static let numberRegex = try? NSRegularExpression(
        pattern: #"\d[\d.,]*(?:\s?(?:TB|GB|MB|KB|%|cores?|W|ms|min|h|d|s)\b)?"#)

    /// Detail text with the numbers (and their units) in semibold.
    static func emphasised(_ s: String, font: NSFont, color: NSColor) -> NSAttributedString {
        let out = NSMutableAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
        let bold = NSFont.systemFont(ofSize: font.pointSize, weight: .semibold)
        let ns = s as NSString
        for m in numberRegex?.matches(in: s, range: NSRange(location: 0, length: ns.length)) ?? [] {
            out.addAttribute(.font, value: bold, range: m.range)
            out.addAttribute(.foregroundColor, value: NSColor.labelColor, range: m.range)
        }
        return out
    }

    private func rebuild() {
        for v in subviews where v !== titleLabel { v.removeFromSuperview() }
        items = []; moreLabel = nil
        let shown = Array(findings.prefix(Self.maxShown))

        // title: states the main cause
        let causes = shown.prefix(2).map { f -> String in
            let t = f.title.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            return t.prefix(1).lowercased() + t.dropFirst()
        }
        let t = NSMutableAttributedString(string: "Why it is slow right now", attributes: [.font: PT.cardTitleFont, .foregroundColor: NSColor.labelColor])
        if !causes.isEmpty {
            t.append(NSAttributedString(string: ": " + causes.joined(separator: " and "),
                                        attributes: [.font: PT.cardTitleFont, .foregroundColor: NSColor.labelColor]))
        }
        titleLabel.attributedStringValue = t

        for f in shown {
            let text = makeLabel("", lines: 0)
            text.attributedStringValue = Self.emphasised(f.detail, font: PT.bodyFont, color: NSColor.labelColor)
            addSubview(text)
            var adv: [NSTextField] = []
            for a in f.advice.prefix(2) {
                let l = makeLabel("", lines: 0)
                let s = NSMutableAttributedString(string: "\u{2192}  ", attributes: [.font: PT.captionFont, .foregroundColor: NSColor.tertiaryLabelColor])
                s.append(NSAttributedString(string: a, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]))
                l.attributedStringValue = s
                addSubview(l); adv.append(l)
            }
            var hint: NSTextField?
            var links: [LinkLabel] = []
            if !f.relatedIDs.isEmpty {
                let h = makeLabel("Show", font: PT.captionFont, color: .secondaryLabelColor)
                addSubview(h); hint = h
                for id in f.relatedIDs.prefix(5) {
                    let name = displayName(id)
                    let l = LinkLabel(name, font: NSFont.systemFont(ofSize: 12, weight: .medium), color: .linkColor)
                    l.onClick = { [weak self] in self?.delegate?.panels(select: id) }
                    l.toolTip = "Select \(name) in the list"
                    addSubview(l); links.append(l)
                }
            }
            items.append(Item(finding: f, dotColor: resourceColor(f), text: text, advice: adv, linkHint: hint, links: links))
        }
        if findings.count > shown.count {
            let m = makeLabel("and \(findings.count - shown.count) more", font: PT.captionFont, color: .secondaryLabelColor)
            addSubview(m); moreLabel = m
        }
        setAccessibilityLabel(titleLabel.stringValue)
        needsLayout = true
        needsDisplay = true
        invalidateIntrinsicContentSize()
    }

    // MARK: layout

    private func height(of label: NSTextField, width: CGFloat) -> CGFloat {
        guard let cell = label.cell else { return 16 }
        return ceil(cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000)).height)
    }

    /// Measures and, when `apply`, positions everything. Returns the card height.
    @discardableResult
    private func place(width: CGFloat, apply: Bool) -> CGFloat {
        let innerW = width - padX * 2
        var y = padY
        let th = height(of: titleLabel, width: innerW)
        if apply { titleLabel.frame = NSRect(x: padX, y: y, width: innerW, height: th) }
        y += th + 8
        var dots: [NSRect] = []
        let textW = innerW - textInset
        for (i, it) in items.enumerated() {
            let h = height(of: it.text, width: textW)
            if apply { it.text.frame = NSRect(x: padX + textInset, y: y, width: textW, height: h) }
            dots.append(NSRect(x: padX + 1, y: y + 5, width: 8, height: 8))
            y += h
            for a in it.advice {
                let ah = height(of: a, width: textW)
                if apply { a.frame = NSRect(x: padX + textInset, y: y + 2, width: textW, height: ah) }
                y += ah + 2
            }
            if let hint = it.linkHint {
                // flow the links; wrap to a new line when the row is full
                var x: CGFloat = 0
                var lineY = y + 4
                let lineH: CGFloat = 16
                let hs = ceil(hint.cell?.cellSize.width ?? 30)
                if apply { hint.frame = NSRect(x: padX + textInset, y: lineY, width: hs, height: lineH) }
                x = hs + 8
                for l in it.links {
                    let w = min(ceil(l.cell?.cellSize.width ?? 60) + 2, textW)
                    if x + w > textW, x > 0 { x = 0; lineY += lineH + 2 }
                    if apply { l.frame = NSRect(x: padX + textInset + x, y: lineY, width: w, height: lineH) }
                    x += w + 12
                }
                y = lineY + lineH
            }
            y += i == items.count - 1 ? 0 : 9
        }
        if let m = moreLabel {
            y += 8
            if apply { m.frame = NSRect(x: padX + textInset, y: y, width: textW, height: 15) }
            y += 15
        }
        if apply { dotRects = dots }
        return ceil(y + padY)
    }

    public override func layout() {
        super.layout()
        guard !findings.isEmpty else { return }
        let h = place(width: bounds.width, apply: true)
        needsDisplay = true
        if abs(h - lastHeight) > 0.5 { lastHeight = h; invalidateIntrinsicContentSize() }
    }

    // MARK: draw

    private var topSeverity: Severity { findings.map(\.severity).max() ?? .info }

    public override func draw(_ dirtyRect: NSRect) {
        guard !findings.isEmpty else { return }
        let (fill, stroke): (NSColor, NSColor)
        switch topSeverity {
        case .critical: (fill, stroke) = (PT.diagCriticalFill, PT.diagCriticalStroke)
        case .warning: (fill, stroke) = (PT.diagWarningFill, PT.diagWarningStroke)
        case .info: (fill, stroke) = (PT.diagInfoFill, PT.diagInfoStroke)
        }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        fill.setFill(); path.fill()
        stroke.setStroke(); path.lineWidth = 1; path.stroke()
        for (i, r) in dotRects.enumerated() where i < items.count {
            items[i].dotColor.setFill()
            NSBezierPath(ovalIn: r).fill()
        }
    }
}
