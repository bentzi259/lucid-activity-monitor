import AppKit
import LucidDesign
import LucidCore

/// Top strip: system memory bar (app / wired / compressed / cached / free), swap, pressure.
/// Text sits in labels that are touched only when their text changes; only the bar is drawn by hand.
/// (Drawing all the text with NSAttributedString.draw every second was measured at about 0.27% of one core.)
@MainActor
final class MemoryStripView: NSView {
    private let head = makeLabel(font: Tokens.font)
    private let right = makeLabel(font: Tokens.font, align: .right)
    private let bar = SegmentBar()
    private var legend: [NSTextField] = (0..<5).map { _ in makeLabel(font: Tokens.fontSmall) }
    private var lastKeys = [String](repeating: "", count: 7)
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(head); addSubview(right); addSubview(bar)
        for l in legend { addSubview(l) }
    }
    required init?(coder: NSCoder) { fatalError() }

    private func attr(_ s: String, _ font: NSFont, _ color: NSColor) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
    }

    func update(_ m: SystemMemory) {
        guard m.total > 0 else { return }
        let gb = { (b: UInt64) in Fmt.bytes(b) }
        var changed = false

        let headKey = "\(gb(m.used))|\(gb(m.total))"
        if headKey != lastKeys[0] {
            lastKeys[0] = headKey
            let s = NSMutableAttributedString()
            s.append(attr("Memory ", NSFont.systemFont(ofSize: 13, weight: .semibold), .labelColor))
            s.append(attr("\(gb(m.used)) used of \(gb(m.total))", Tokens.font, .secondaryLabelColor))
            head.attributedStringValue = s
            changed = true
        }

        let level: (String, NSColor) = m.pressureLevel >= 4 ? ("Critical", .systemRed) : (m.pressureLevel >= 2 ? ("Warning", .systemOrange) : ("Normal", .systemGreen))
        let rightKey = "\(Fmt.mib(m.swapUsedMiB))|\(Fmt.mib(m.swapTotalMiB))|\(level.0)"
        if rightKey != lastKeys[1] {
            lastKeys[1] = rightKey
            let s = NSMutableAttributedString()
            s.append(attr("Swap: ", Tokens.fontSmall, .secondaryLabelColor))
            s.append(attr(m.swapTotalMiB <= 0 && m.swapUsedMiB <= 0 ? "none" : "\(Fmt.mib(m.swapUsedMiB)) of \(Fmt.mib(m.swapTotalMiB))", Tokens.fontNumber, .labelColor))
            s.append(attr("     Pressure ", Tokens.fontSmall, .secondaryLabelColor))
            s.append(attr("\u{25CF} ", Tokens.fontSmall, level.1))
            s.append(attr(level.0, Tokens.font, .labelColor))
            right.attributedStringValue = s
            changed = true
        }

        let items: [(String, UInt64, NSColor)] = [("App", m.app, Tokens.memory), ("Wired", m.wired, Tokens.wired),
            ("Compressed", m.compressed, Tokens.compressed), ("Cached files", m.cached, Tokens.cached),
            ("Free", m.free, NSColor.tertiaryLabelColor)]
        for (i, (name, v, c)) in items.enumerated() {
            let key = "\(name)|\(gb(v))"
            if key != lastKeys[2 + i] {
                lastKeys[2 + i] = key
                let s = NSMutableAttributedString()
                s.append(attr("\u{25CF} ", Tokens.fontSmall, c))
                s.append(attr(name + " ", Tokens.fontSmall, .secondaryLabelColor))
                s.append(attr(gb(v), NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .labelColor))
                legend[i].attributedStringValue = s
                changed = true
            }
        }
        bar.set(m)
        if changed { needsLayout = true }
    }

    override func layout() {
        super.layout()
        let pad: CGFloat = 16
        let w = bounds.width - pad * 2
        let hs = head.attributedStringValue.size(), rs = right.attributedStringValue.size()
        head.frame = NSRect(x: pad, y: 6, width: ceil(hs.width) + 4, height: 18)
        right.frame = NSRect(x: bounds.width - pad - ceil(rs.width) - 4, y: 6, width: ceil(rs.width) + 4, height: 18)
        bar.frame = NSRect(x: pad, y: 30, width: w, height: 12)
        var lx = pad
        for l in legend {
            let s = l.attributedStringValue.size()
            l.frame = NSRect(x: lx, y: 47, width: ceil(s.width) + 4, height: 16)
            lx += ceil(s.width) + 22
        }
    }
}

/// The stacked bar. Quantised to 1/500 of RAM so small changes do not repaint.
@MainActor
private final class SegmentBar: NSView {
    private var mem: SystemMemory?
    private var key = ""
    override var isFlipped: Bool { true }

    func set(_ m: SystemMemory) {
        let q = { (v: UInt64) in Int(Double(v) / Double(max(m.total, 1)) * 500) }
        let k = "\(q(m.app)),\(q(m.wired)),\(q(m.compressed)),\(q(m.cached))"
        mem = m
        if k != key { key = k; needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let m = mem, m.total > 0 else { return }
        let r = bounds
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).addClip()
        NSColor.tertiaryLabelColor.withAlphaComponent(0.2).setFill()
        r.fill()
        let parts: [(UInt64, NSColor)] = [(m.app, Tokens.memory), (m.wired, Tokens.wired), (m.compressed, Tokens.compressed), (m.cached, Tokens.cached)]
        var x = r.minX
        for (v, c) in parts {
            let seg = r.width * CGFloat(Double(v) / Double(m.total))
            c.setFill()
            NSRect(x: x, y: r.minY, width: seg, height: r.height).fill()
            x += seg + 1
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}


/// Under the memory bar on the Memory page: "Idle but heavy", "Growing" and the Docker breakdown. A column is
/// there only when it has something to say; the whole row is hidden when none has. Plain labels that are set
/// only when their text changes (no animation, no Auto Layout).
@MainActor
final class IdentityCardsView: NSView {
    @MainActor private final class Column {
        let head = makeLabel(font: NSFont.systemFont(ofSize: 10.5, weight: .semibold), color: .secondaryLabelColor)
        let value = makeLabel(font: NSFont.systemFont(ofSize: 15, weight: .semibold))
        let detail = makeLabel(font: Tokens.fontSmall, color: .secondaryLabelColor)
        var weight: CGFloat = 1
        var tip = ""
        var shown = false
    }
    private let columns = [Column(), Column(), Column()]
    private var keys = ["", "", ""]
    private(set) var currentHeight: CGFloat = 0
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        for c in columns { addSubview(c.head); addSubview(c.value); addSubview(c.detail) }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Returns true when the height changed (the page needs a layout pass).
    func update(_ v: IdentityView) -> Bool {
        let ins = v.insights
        var content: [(head: String, value: String, detail: String, tip: String, weight: CGFloat)?] = [nil, nil, nil]
        if !ins.idle.isEmpty {
            let n = ins.idle.count
            content[0] = ("IDLE BUT HEAVY", "\(n) \(n == 1 ? "item" : "items") \u{00B7} \(Fmt.bytes(ins.idleBytes))",
                          ins.idle.prefix(2).map { "\($0.title) \(Fmt.bytes($0.bytes))" }.joined(separator: ", ") + (n > 2 ? " and \(n - 2) more" : ""),
                          "Quiet for a long time and holding more than 150 MB. Quitting frees about this much.\n" + ins.idle.prefix(12).map { "\($0.title): \(Fmt.bytes($0.bytes)), \($0.text)" }.joined(separator: "\n"), 1)
        }
        if !ins.growing.isEmpty {
            let n = ins.growing.count
            content[1] = ("GROWING", "\(n) \(n == 1 ? "item" : "items")",
                          ins.growing.prefix(2).map { "\($0.title) \($0.text.replacingOccurrences(of: "growing about ", with: ""))" }.joined(separator: ", "),
                          "Memory that kept going up over the last 30 minutes. This can be normal for a while.\n" + ins.growing.prefix(12).map { "\($0.title): \($0.text)" }.joined(separator: "\n"), 1)
        }
        if let d = v.docker {
            content[2] = ("DOCKER", "VM \(Fmt.bytes(d.vmBytes))", d.breakdown(), d.headline + "\nDocker usually keeps this memory until it restarts or its memory limit is lowered.", 2)
        }
        var any = false
        for i in 0..<3 {
            let c = content[i]
            let key = c.map { "\($0.head)|\($0.value)|\($0.detail)" } ?? ""
            columns[i].shown = c != nil
            columns[i].weight = c?.weight ?? 1
            if c != nil { any = true }
            if key != keys[i] {
                keys[i] = key
                columns[i].head.stringValue = c?.head ?? ""
                columns[i].value.stringValue = c?.value ?? ""
                columns[i].detail.stringValue = c?.detail ?? ""
                columns[i].tip = c?.tip ?? ""
                for l in [columns[i].head, columns[i].value, columns[i].detail] { l.toolTip = c?.tip; l.isHidden = c == nil }
                needsLayout = true
            }
        }
        let h: CGFloat = any ? 62 : 0
        if h != currentHeight { currentHeight = h; return true }
        return false
    }

    override func layout() {
        super.layout()
        let pad: CGFloat = 16, gap: CGFloat = 14
        let shown = columns.indices.filter { columns[$0].shown }
        guard !shown.isEmpty else { return }
        let total = shown.reduce(CGFloat(0)) { $0 + columns[$1].weight }
        let usable = max(0, bounds.width - pad * 2 - gap * CGFloat(shown.count - 1))
        var x = pad
        for i in shown {
            let w = usable * columns[i].weight / total
            columns[i].head.frame = NSRect(x: x, y: 6, width: w, height: 14)
            columns[i].value.frame = NSRect(x: x, y: 21, width: w, height: 20)
            columns[i].detail.frame = NSRect(x: x, y: 42, width: w, height: 15)
            x += w + gap
        }
    }
}
