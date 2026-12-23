import AppKit
import LucidDesign

// The frame around the table pages: backdrop, glass header strip with the HUD label and live totals, column header, row view.
// Everything draws with dynamic colours (dark and light) and only repaints when its own value changed.

/// The Overview's field: graphite to indigo with soft glows. Drawn once per size and appearance, not per tick.
@MainActor
final class ListBackdropView: NSView {
    override var isOpaque: Bool { true }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let w = bounds.width, h = bounds.height
        guard w > 0, h > 0 else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let stops = ListTokens.baseStops.map { $0.cgColor }
            if let g = CGGradient(colorsSpace: cs, colors: stops as CFArray, locations: [0, 0.55, 1]) {
                ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: h), end: CGPoint(x: w, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
            func glow(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ c: NSColor) {
                let col = c.cgColor
                let a = col.alpha
                let comps = col.converted(to: cs, intent: .defaultIntent, options: nil)?.components ?? [0, 0, 0, a]
                let rgb = Array(comps.prefix(3))
                func with(_ al: CGFloat) -> CGColor { CGColor(colorSpace: cs, components: rgb + [al])! }
                guard let g = CGGradient(colorsSpace: cs, colors: [with(a), with(a * 0.45), with(0)] as CFArray, locations: [0, 0.45, 1]) else { return }
                ctx.drawRadialGradient(g, startCenter: CGPoint(x: x, y: y), startRadius: 0, endCenter: CGPoint(x: x, y: y), endRadius: r, options: [])
            }
            let u = max(w, h * 1.4)
            glow(0.22 * w, 0.74 * h, 0.39 * u, ListTokens.glowBlue)
            glow(0.82 * w, 0.22 * h, 0.35 * u, ListTokens.glowMagenta)
            glow(0.55 * w, 0.50 * h, 0.24 * u, ListTokens.glowTeal)
        }
    }
}

/// Glass strip above the table: "◆ PROCESSES · 671 · 18 CORES" on the left, live totals as dots and mono values on the right.
/// Labels are touched only when their text changes.
@MainActor
final class ListHeaderStrip: NSView {
    struct Chip: Equatable { var title: String; var value: String; var rgb: UInt32 }
    private let hud = makeLabel(font: ListTokens.hudFont, color: ListTokens.hudText)
    private var chipLabels: [NSTextField] = []
    private var chipKeys: [String] = []
    private var hudKey = ""
    static let height: CGFloat = 38
    /// On a page with a hero the hero's own header says the title and the totals: the strip keeps only the grouping switch.
    var heroMode = false {
        didSet { guard heroMode != oldValue else { return }; hud.isHidden = heroMode; chipLabels.forEach { $0.isHidden = $0.isHidden || heroMode }; needsLayout = true; needsDisplay = true }
    }
    var accessoryWidth: CGFloat { accessory.map { $0.fittingSize.width > 20 ? $0.fittingSize.width : 180 } ?? 0 }
    override var isFlipped: Bool { true }
    /// A control at the right end of the strip (the grouping switch); the live totals sit to its left.
    var accessory: NSView? {
        didSet { oldValue?.removeFromSuperview(); if let a = accessory { addSubview(a) }; needsLayout = true }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(hud)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true; hudKey = ""; chipKeys = Array(repeating: "", count: chipLabels.count) }

    func update(hud text: String, chips: [(title: String, value: String, color: NSColor)]) {
        if text != hudKey {
            hudKey = text
            hud.attributedStringValue = NSAttributedString(string: text, attributes: [
                .font: ListTokens.hudFont, .foregroundColor: ListTokens.hudText, .kern: ListTokens.hudTracking,
            ])
            needsLayout = true
        }
        if heroMode { hud.isHidden = true; chipLabels.forEach { $0.isHidden = true }; return }
        while chipLabels.count < chips.count { let l = makeLabel(font: ListTokens.mono, align: .right); addSubview(l); chipLabels.append(l); chipKeys.append("") }
        for (i, l) in chipLabels.enumerated() {
            if i >= chips.count { l.isHidden = true; continue }
            l.isHidden = false
            let c = chips[i]
            let key = c.title + "|" + c.value
            if chipKeys[i] == key { continue }
            chipKeys[i] = key
            let s = NSMutableAttributedString()
            s.append(NSAttributedString(string: "\u{25CF} ", attributes: [.font: NSFont.systemFont(ofSize: 8), .foregroundColor: c.color, .baselineOffset: 1]))
            s.append(NSAttributedString(string: c.title, attributes: [.font: ListTokens.hudFont, .foregroundColor: ListTokens.hudText, .kern: 1.0]))
            s.append(NSAttributedString(string: "  " + c.value, attributes: [.font: ListTokens.monoStrong, .foregroundColor: NSColor.labelColor]))
            l.attributedStringValue = s
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        let pad: CGFloat = 14, h = bounds.height
        if heroMode, let a = accessory { a.frame = NSRect(x: bounds.width - pad - accessoryWidth, y: (h - 20) / 2, width: accessoryWidth, height: 20); return }
        let hs = hud.attributedStringValue.size()
        hud.frame = NSRect(x: pad, y: (h - 16) / 2, width: ceil(hs.width) + 6, height: 16)
        var x = bounds.width - pad
        if let a = accessory {
            let aw = a.fittingSize.width > 20 ? a.fittingSize.width : 180
            a.frame = NSRect(x: x - aw, y: (h - 20) / 2, width: aw, height: 20)
            x -= aw + 16
        }
        for l in chipLabels.reversed() where !l.isHidden {
            let w = ceil(l.attributedStringValue.size().width) + 6
            x -= w
            l.frame = NSRect(x: x, y: (h - 16) / 2, width: w, height: 16)
            x -= 16
        }
        // a chip that would run into the label is hidden by its width: keep the label first
        for l in chipLabels where !l.isHidden && l.frame.minX < hud.frame.maxX + 12 { l.alphaValue = 0 }
        for l in chipLabels where !l.isHidden && l.frame.minX >= hud.frame.maxX + 12 { l.alphaValue = 1 }
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let p = NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12)
        ListTokens.glassFill.setFill(); p.fill()
        ListTokens.glassStroke.setStroke(); p.lineWidth = 1; p.stroke()
    }
}

/// Column header: HUD-style mono capitals, the sorted column in full strength with an arrow. No dividers, no fill but a quiet bar.
@MainActor
final class ListHeaderCell: NSTableHeaderCell {
    var sortKey = ""
    var rightAligned = false

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        var asc = false, sorted = false
        if let tv = (controlView as? NSTableHeaderView)?.tableView, let d = tv.sortDescriptors.first, d.key == sortKey {
            sorted = true; asc = d.ascending
        }
        let color = sorted ? ListTokens.headerTextSorted : ListTokens.headerText
        let para = NSMutableParagraphStyle()
        para.alignment = rightAligned ? .right : .left
        para.lineBreakMode = .byTruncatingTail
        let title = NSAttributedString(string: stringValue.uppercased(), attributes: [
            .font: ListTokens.headerFont, .foregroundColor: color, .kern: 1.0, .paragraphStyle: para,
        ])
        let sz = title.size()
        let arrowW: CGFloat = sorted ? 12 : 0
        let padL: CGFloat = rightAligned ? 4 : 12, padR: CGFloat = rightAligned ? 10 : 4
        let avail = max(0, cellFrame.width - padL - padR - arrowW)
        let tw = min(ceil(sz.width), avail)
        let x = rightAligned ? cellFrame.maxX - padR - arrowW - tw : cellFrame.minX + padL
        title.draw(in: NSRect(x: x, y: cellFrame.midY - sz.height / 2, width: tw + 1, height: sz.height))
        if sorted {
            let ax = rightAligned ? cellFrame.maxX - padR - 8 : x + tw + 4
            let cy = cellFrame.midY
            let path = NSBezierPath()
            // descending (biggest first) points down; the table's flipped coordinates: y grows downward
            let d: CGFloat = asc ? -1 : 1
            path.move(to: NSPoint(x: ax, y: cy - 1.5 * d)); path.line(to: NSPoint(x: ax + 3.5, y: cy + 2 * d)); path.line(to: NSPoint(x: ax + 7, y: cy - 1.5 * d))
            path.lineWidth = 1.4; path.lineCapStyle = .round; path.lineJoinStyle = .round
            color.setStroke(); path.stroke()
        }
    }
}

@MainActor
final class ListHeaderView: NSTableHeaderView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        ListTokens.columnHeaderFill.setFill(); bounds.fill()
        guard let tv = tableView else { return }
        for i in 0..<tv.numberOfColumns {
            let r = headerRect(ofColumn: i)
            guard r.intersects(dirtyRect) else { continue }
            tv.tableColumns[i].headerCell.draw(withFrame: r, in: self)
        }
        ListTokens.hairline.setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }
}

/// Row background: hover tint, group tint, accent selection. Drawn by hand, rounded, inset from the edges.
@MainActor
final class ListRowView: NSTableRowView {
    var tinted = false { didSet { if tinted != oldValue { needsDisplay = true } } }
    var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    override var isOpaque: Bool { false }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    override func prepareForReuse() {
        super.prepareForReuse()
        hovered = false
    }

    private var plate: NSRect { bounds.insetBy(dx: 8, dy: 1) }

    override func drawBackground(in dirtyRect: NSRect) {
        guard !isSelected else { return }
        if tinted {
            ListTokens.groupFill.setFill()
            NSBezierPath(roundedRect: plate, xRadius: 9, yRadius: 9).fill()
        }
        if hovered {
            ListTokens.rowHover.setFill()
            NSBezierPath(roundedRect: plate, xRadius: 9, yRadius: 9).fill()
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        let p = NSBezierPath(roundedRect: plate, xRadius: 9, yRadius: 9)
        (isEmphasized ? ListTokens.selectionFill : ListTokens.selectionFillInactive).setFill(); p.fill()
        if isEmphasized { ListTokens.selectionStroke.setStroke(); p.lineWidth = 1; p.stroke() }
    }
}
