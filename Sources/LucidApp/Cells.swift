import AppKit
import LucidDesign
import LucidCore

/// Label for hand-laid-out cells: changing its text must not invalidate Auto Layout up the view chain
/// (that triggers a layout pass over the whole table every second).
@MainActor
final class FixedLabel: NSTextField {
    override func invalidateIntrinsicContentSize() {}
}

@MainActor
func makeLabel(font: NSFont, color: NSColor = .labelColor, align: NSTextAlignment = .left) -> NSTextField {
    let f = FixedLabel(labelWithString: "")
    f.font = font
    f.textColor = color
    f.alignment = align
    f.lineBreakMode = .byTruncatingTail
    f.usesSingleLineMode = true
    f.isSelectable = false
    f.drawsBackground = false
    return f
}

/// Biggest value on screen per column, for one level of rows (apps, or processes). The micro-bars are relative to it.
struct ListScale {
    var cpu = 0.25, mem = 1.0, energy = 0.05, gpu = 1.0, disk = 1024.0, net = 1024.0
    /// Still the defaults: no real scale was computed yet.
    var isInitial: Bool { cpu == Self().cpu && mem == Self().mem }
}

/// What a cell needs besides its node: the clock, RAM size, the sorted column, and the bar scales.
struct CellContext {
    var now: Int
    var totalRAM: UInt64
    var sortKey: SortKey = .name
    var groups = ListScale()
    var procs = ListScale()
    func scale(for n: Node) -> ListScale { n.isGroup ? groups : procs }
}

/// What a cell paints itself (apart from its labels): the sorted-column tint and the micro-bar. Quantised, so a repaint
/// happens only when a bar moves by a visible step.
struct CellPaint: Equatable {
    var sorted = false
    var barSteps = 0          // 0 = no bar, 1...32
    var barColorKey = 0       // 0 category, 1 heat
}

/// Row cells lay out their subviews by hand: no Auto Layout work on every refresh. The cell draws the sorted-column tint
/// and the micro-bar behind its number; its labels are separate views.
@MainActor
class BaseCell: NSTableCellView {
    private var lastText: [ObjectIdentifier: String] = [:]
    private(set) var paint = CellPaint()
    var columnKey: SortKey = .name
    var barColor: NSColor { .secondaryLabelColor }
    /// Where the bar sits (the cell minus its padding); cells with a sparkline narrow it to the number.
    var barFrame: NSRect { NSRect(x: 10, y: (bounds.height - 17) / 2 - 6, width: max(0, bounds.width - 22), height: 3) }
    override var isOpaque: Bool { false }

    func set(_ field: NSTextField, _ text: String) {
        let key = ObjectIdentifier(field)
        if lastText[key] != text { lastText[key] = text; field.stringValue = text; if Prof.on { Prof.count("label:\(type(of: self))") } }
    }

    func configure(_ node: Node, ctx: CellContext) {}

    /// `fraction` 0...1 of the column's top row; nil = no bar. `heat` tints the bar amber for a real heavy consumer.
    func setPaint(sorted: Bool, fraction: Double?, heat: Bool) {
        var p = CellPaint(sorted: sorted)
        if let f = fraction, f > 0 { p.barSteps = max(1, min(32, Int((f * 32).rounded(.up)))); p.barColorKey = heat ? 1 : 0 }
        if p != paint { paint = p; needsDisplay = true; if Prof.on { Prof.count("paint:\(type(of: self))") } }
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        if paint.sorted { ListTokens.sortedColumn.setFill(); bounds.fill() }
        guard paint.barSteps > 0 else { return }
        let f = CGFloat(paint.barSteps) / 32
        let r = barFrame
        // slim bar under the number: a faint track for scale, the value on top, right-anchored like the numbers
        ListTokens.barTrack.setFill()
        NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
        let w = max(r.height, r.width * f)
        let c = paint.barColorKey == 1 ? ListTokens.heat : barColor
        c.withAlphaComponent(0.55 + 0.4 * f).setFill()
        NSBezierPath(roundedRect: NSRect(x: r.maxX - w, y: r.minY, width: w, height: r.height), xRadius: r.height / 2, yRadius: r.height / 2).fill()
    }
}

@MainActor
final class NameCell: BaseCell {
    private let icon = NSImageView()
    private let title = makeLabel(font: Tokens.font)
    private let sub = makeLabel(font: Tokens.fontSmall, color: .secondaryLabelColor)
    private var iconKey = ""
    private var wasGroup: Bool?

    override init(frame: NSRect) {
        super.init(frame: frame)
        icon.imageScaling = .scaleProportionallyUpOrDown
        addSubview(icon); addSubview(title); addSubview(sub)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let h = bounds.height, w = bounds.width
        let s: CGFloat = (wasGroup ?? true) ? 22 : 18
        icon.frame = NSRect(x: 2, y: (h - s) / 2, width: s, height: s)
        let x = 2 + s + 8
        title.frame = NSRect(x: x, y: h / 2 + 1, width: max(0, w - x - 4), height: 17)
        sub.frame = NSRect(x: x, y: h / 2 - 16, width: max(0, w - x - 4), height: 14)
    }

    override func configure(_ node: Node, ctx: CellContext) {
        if wasGroup != node.isGroup {
            wasGroup = node.isGroup
            title.font = node.isGroup ? Tokens.fontMedium : Tokens.font
            needsLayout = true
        }
        let key = "\(node.bundlePath ?? "-")|\(node.kind)|\(node.isGroup)"
        if key != iconKey {
            iconKey = key
            icon.image = IconCache.shared.icon(bundlePath: node.bundlePath, kind: node.kind, isGroup: node.isGroup)
        }
        set(title, node.displayName)
        set(sub, node.subtitle)
        toolTip = node.tooltip
    }
}

enum MetricKind { case cpu, energy, gpu, disk, netIn, netOut, threads, procs, running, pid }

/// Text, colour state and tooltip for one numeric cell. Zero is a faint value; a value that could not be read is a quiet
/// dot with the reason on hover (never a guess).
struct MetricText {
    var text: String
    var faint: Bool
    var tip: String?
    /// The reading as a number for the micro-bar, in the unit of `ListScale`; nil = no bar.
    var value: Double? = nil
    /// True when the value is large in absolute terms (a heavy consumer), whatever the other rows do.
    var heavy = false
    static let unread = "\u{00B7}"

    @MainActor
    static func make(_ kind: MetricKind, _ n: Node, now: Int) -> MetricText {
        func missing(_ helper: Bool) -> MetricText {
            MetricText(text: unread, faint: true, tip: "Not measured: " + (helper ? Fmt.unavailableTip : Fmt.unavailableTipGeneric))
        }
        func partial(_ t: MetricText) -> MetricText {
            var t = t
            if n.isGroup, n.unavailable > 0, t.tip == nil {
                t.tip = "\(n.unavailable) of \(n.procCount) processes need the root helper and are not included"
            }
            return t
        }
        switch kind {
        case .cpu:
            guard let v = n.cpu else { return missing(true) }
            var t = v < 0.005 ? MetricText(text: "idle", faint: true) : MetricText(text: Fmt.cores(v), faint: false)
            t.value = v; t.heavy = v >= 1
            return partial(t)
        case .energy:
            guard let v = n.energy else { return missing(true) }
            var t = v < 0.005 ? MetricText(text: "0 W", faint: true) : MetricText(text: Fmt.watts(v), faint: false)
            t.value = v; t.heavy = v >= 1.5
            return partial(t)
        case .gpu:
            guard let v = n.gpu else { return missing(false) }
            var t = v < 0.05 ? MetricText(text: "0%", faint: true) : MetricText(text: Fmt.percent(v), faint: false)
            t.value = v; t.heavy = v >= 30
            return t
        case .disk:
            guard let v = n.disk else { return missing(true) }
            var t = v < 1 ? MetricText(text: "0 B/s", faint: true) : MetricText(text: Fmt.rate(v), faint: false)
            t.value = v; t.heavy = v >= 20_000_000
            return partial(t)
        case .netIn, .netOut:
            guard let v = kind == .netIn ? n.netIn : n.netOut else { return missing(false) }
            var t = v < 1 ? MetricText(text: "0 B/s", faint: true) : MetricText(text: Fmt.rate(v), faint: false)
            t.value = v; t.heavy = v >= 5_000_000
            return t
        case .threads:
            guard let v = n.threads else { return missing(false) }
            return MetricText(text: "\(v)", faint: false)
        case .procs:
            return MetricText(text: n.isGroup ? "\(n.procCount)" : "", faint: false)
        case .running:
            let a = Fmt.age(since: n.startSec, now: now)
            return a == Fmt.unavailable ? missing(false) : MetricText(text: a, faint: false)
        case .pid:
            return MetricText(text: "\(n.pid)", faint: false)
        }
    }

    /// Bar fraction against the top row of the same level, and whether the bar turns amber.
    func bar(_ kind: MetricKind, scale s: ListScale) -> (Double?, Bool) {
        guard let v = value else { return (nil, false) }
        let top: Double
        switch kind {
        case .cpu: top = s.cpu
        case .energy: top = s.energy
        case .gpu: top = s.gpu
        case .disk: top = s.disk
        case .netIn, .netOut: top = s.net
        default: return (nil, false)
        }
        let f = min(1, v / max(top, 1e-9))
        return (f, heavy && f >= 0.5)
    }
}

/// Right-aligned mono number over a micro-bar in the category colour; faint when zero; a quiet dot with a tooltip when unread.
@MainActor
final class MetricCell: BaseCell {
    let kind: MetricKind
    private let label: NSTextField
    private let color: NSColor
    private var wasFaint: Bool?
    private var wasUnread = false

    init(kind: MetricKind, key: SortKey) {
        self.kind = kind
        switch kind {
        case .cpu: color = Tokens.cpu
        case .energy: color = Tokens.energy
        case .gpu: color = Tokens.gpu
        case .disk: color = Tokens.disk
        case .netIn, .netOut: color = Tokens.network
        case .threads, .procs, .running, .pid: color = .secondaryLabelColor
        }
        label = makeLabel(font: ListTokens.mono, color: .labelColor, align: .right)
        super.init(frame: .zero)
        columnKey = key
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var barColor: NSColor { color }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 4, y: (bounds.height - 17) / 2, width: max(0, bounds.width - 16), height: 17)
    }

    override func configure(_ node: Node, ctx: CellContext) {
        let m = MetricText.make(kind, node, now: ctx.now)
        set(label, m.text)
        let unread = m.text == MetricText.unread
        if unread != wasUnread { wasUnread = unread; label.setAccessibilityLabel(unread ? "Not measured" : nil) }   // VoiceOver would read the dot as a symbol
        if wasFaint != m.faint {
            wasFaint = m.faint
            label.textColor = m.faint ? .tertiaryLabelColor : (color == .secondaryLabelColor ? .secondaryLabelColor : .labelColor)
        }
        let (f, hot) = m.bar(kind, scale: ctx.scale(for: node))
        setPaint(sorted: columnKey == ctx.sortKey, fraction: f, heat: hot)
        if toolTip != m.tip { toolTip = m.tip }
    }
}

/// CPU: a sparkline of the last minute, then the number over its micro-bar. The line is drawn with one stroked path.
@MainActor
final class SparklineView: NSView {
    // A CAShapeLayer: a new sample swaps the layer's path (the render server strokes it); no draw(_:) pass, no backing-store repaint.
    private let line = CAShapeLayer()
    private var key = 0
    private var peak: Float = 0
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        line.fillColor = nil; line.lineWidth = 1.25; line.lineJoin = .round; line.lineCap = .round
        line.actions = ["path": NSNull(), "strokeColor": NSNull(), "position": NSNull(), "bounds": NSNull()]
        layer?.addSublayer(line)
        setAccessibilityElement(true); setAccessibilityRole(.image); setAccessibilityLabel("CPU history, last minute")
    }
    required init?(coder: NSCoder) { fatalError() }
    private var values: [Float] = []

    func set(_ v: [Float]) {
        // The whole window is hashed: a spike in the middle moves neither end of a full, flat window.
        var h = Hasher()
        h.combine(v)
        let k = h.finalize()
        guard k != key else { return }
        key = k; values = v
        setAccessibilityValue(v.last.map { String(format: "%.1f cores now", $0) })
        rebuild()
        Prof.count("sparkline")
    }
    override func layout() { super.layout(); rebuild() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColor() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); line.contentsScale = window?.backingScaleFactor ?? 2 }

    private func applyColor() {
        let c = Tokens.cpu.withAlphaComponent(peak < 0.005 ? 0.25 : 0.9)
        effectiveAppearance.performAsCurrentDrawingAppearance { line.strokeColor = c.cgColor }
    }

    private func rebuild() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        line.frame = bounds
        guard values.count >= 2 else { line.path = nil; return }
        let r = bounds.insetBy(dx: 0, dy: 1.5)
        let flipped = layer?.isGeometryFlipped ?? false   // AppKit flips the backing layer of a flipped view; a layer outside a window may not be
        peak = values.max() ?? 0
        // The scale never drops below 0.25 cores, so an idle app is a flat line, not amplified noise.
        let scale = CGFloat(max(peak, 0.25))
        let step = r.width / CGFloat(max(59, values.count - 1))
        let x0 = r.maxX - step * CGFloat(values.count - 1)
        let path = CGMutablePath()
        for (i, v) in values.enumerated() {
            let y = r.maxY - r.height * min(1, CGFloat(v) / scale)      // top-down
            let p = CGPoint(x: x0 + step * CGFloat(i), y: flipped ? y : bounds.height - y)
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        line.path = path
        applyColor()
    }
}

@MainActor
final class CPUCell: BaseCell {
    static let skipSpark = (ProcessInfo.processInfo.environment["LUCID_SKIP"] ?? "").contains("spark")
    private let label = makeLabel(font: ListTokens.mono, color: .labelColor, align: .right)
    private let spark = SparklineView()
    private var wasFaint: Bool?
    private let labelWidth: CGFloat = 84

    init(key: SortKey) {
        super.init(frame: .zero)
        columnKey = key
        addSubview(spark); addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var barColor: NSColor { Tokens.cpu }
    override var barFrame: NSRect {
        NSRect(x: bounds.width - labelWidth - 10, y: (bounds.height - 17) / 2 - 6, width: labelWidth - 2, height: 3)
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        label.frame = NSRect(x: w - labelWidth - 10, y: (h - 17) / 2, width: labelWidth, height: 17)
        spark.frame = NSRect(x: 10, y: (h - 20) / 2, width: max(0, w - labelWidth - 34), height: 20)
    }

    override func configure(_ node: Node, ctx: CellContext) {
        let m = MetricText.make(.cpu, node, now: ctx.now)
        set(label, m.text)
        if wasFaint != m.faint {
            wasFaint = m.faint
            label.textColor = m.faint ? .tertiaryLabelColor : .labelColor
        }
        let (f, hot) = m.bar(.cpu, scale: ctx.scale(for: node))
        setPaint(sorted: columnKey == ctx.sortKey, fraction: f, heat: hot)
        if !CPUCell.skipSpark { spark.set(node.cpuHistory) }
        spark.isHidden = node.cpu == nil || node.cpuHistory.count < 2
        if toolTip != m.tip { toolTip = m.tip }
    }
}

/// Memory: the footprint in mono over a micro-bar relative to the biggest row (the tooltip gives the share of all RAM).
@MainActor
final class MemoryCell: BaseCell {
    private let label = makeLabel(font: ListTokens.mono, color: .labelColor, align: .right)
    private var wasFaint: Bool?

    init(key: SortKey) {
        super.init(frame: .zero)
        columnKey = key
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var barColor: NSColor { Tokens.memory }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 4, y: (bounds.height - 17) / 2, width: max(0, bounds.width - 16), height: 17)
    }

    override func configure(_ node: Node, ctx: CellContext) {
        let sorted = columnKey == ctx.sortKey
        if let fp = node.footprint {
            set(label, Fmt.bytes(fp))
            if wasFaint != false { wasFaint = false; label.textColor = .labelColor; label.setAccessibilityLabel(nil) }
            let top = ctx.scale(for: node).mem
            let f = min(1, Double(fp) / max(top, 1))
            let share = ctx.totalRAM > 0 ? Double(fp) / Double(ctx.totalRAM) : 0
            setPaint(sorted: sorted, fraction: f, heat: share >= 0.08 && f >= 0.5)
            let partial = (node.isGroup && node.unavailable > 0)
                ? "\(node.unavailable) of \(node.procCount) processes need the root helper and are not included" : nil
            let tip = partial ?? (ctx.totalRAM > 0 ? String(format: "%.1f%% of all memory", share * 100) : nil)
            if toolTip != tip { toolTip = tip }
        } else {
            set(label, MetricText.unread)
            if wasFaint != true { wasFaint = true; label.textColor = .tertiaryLabelColor; label.setAccessibilityLabel("Not measured") }
            setPaint(sorted: sorted, fraction: nil, heat: false)
            let tip = "Not measured: " + Fmt.unavailableTip
            if toolTip != tip { toolTip = tip }
        }
    }
}

/// Builds the cell of a column (used by the table and by the offscreen bench).
@MainActor
func makeListCell(_ spec: ColumnSpec) -> BaseCell {
    switch spec.cell {
    case .name: return NameCell(frame: .zero)
    case .cpu: return CPUCell(key: spec.key)
    case .memory: return MemoryCell(key: spec.key)
    case .metric(let m): return MetricCell(kind: m, key: spec.key)
    }
}

/// Icons are loaded lazily for visible rows only and cached for the life of the app.
@MainActor
final class IconCache {
    static let shared = IconCache()
    private var byKey: [String: NSImage] = [:]

    func icon(bundlePath: String?, kind: GroupKind, isGroup: Bool) -> NSImage {
        let key: String
        if let b = bundlePath { key = b } else { key = "kind:\(kind)" }
        if let i = byKey[key] { return i }
        let img: NSImage
        if let b = bundlePath {
            img = NSWorkspace.shared.icon(forFile: b)
        } else {
            let name = kind == .system ? "gearshape.fill" : "terminal.fill"
            let cfg = NSImage.SymbolConfiguration(paletteColors: [.secondaryLabelColor])
            img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) ?? NSImage()
        }
        img.size = NSSize(width: 32, height: 32)
        byKey[key] = img
        return img
    }
}
