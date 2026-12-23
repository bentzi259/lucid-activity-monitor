import AppKit
import LucidCore
import LucidDesign

// Small building blocks shared by the three panels. All internal.

typealias PT = PanelTokens

/// Sets a string only when it changed (a 1 Hz refresh must not touch layout for identical text).
@MainActor
func setText(_ label: NSTextField, _ s: String) {
    if label.stringValue != s { label.stringValue = s }
}

@MainActor
func makeLabel(_ text: String = "", font: NSFont = PT.bodyFont, color: NSColor = .labelColor,
               lines: Int = 1, alignment: NSTextAlignment = .natural) -> NSTextField {
    let l: NSTextField
    if lines == 1 {
        l = NSTextField(labelWithString: text)
        l.lineBreakMode = .byTruncatingTail
    } else {
        l = NSTextField(wrappingLabelWithString: text)
        l.maximumNumberOfLines = lines
        l.lineBreakMode = lines == 0 ? .byWordWrapping : .byTruncatingTail
        l.isSelectable = false
    }
    l.font = font
    l.textColor = color
    l.alignment = alignment
    l.translatesAutoresizingMaskIntoConstraints = false
    l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return l
}

/// Vertical stack whose children always span the full width (minus the side insets).
@MainActor
final class VStack: NSStackView {
    private var side = NSEdgeInsets()
    init(_ views: [NSView], spacing: CGFloat, insets: NSEdgeInsets) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        self.spacing = spacing
        edgeInsets = insets
        side = insets
        translatesAutoresizingMaskIntoConstraints = false
        for v in views { addArrangedSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func addArrangedSubview(_ view: NSView) {
        super.addArrangedSubview(view)
        view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: side.left).isActive = true
        view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -side.right).isActive = true
    }
    func set(_ views: [NSView]) { for v in views { addArrangedSubview(v) } }
}

@MainActor
func vStack(_ views: [NSView], spacing: CGFloat, insets: NSEdgeInsets = NSEdgeInsets()) -> VStack {
    VStack(views, spacing: spacing, insets: insets)
}

@MainActor
func hStack(_ views: [NSView], spacing: CGFloat, alignment: NSLayoutConstraint.Attribute = .centerY) -> NSStackView {
    let s = NSStackView(views: views)
    s.orientation = .horizontal
    s.alignment = alignment
    s.distribution = .fill
    s.spacing = spacing
    s.translatesAutoresizingMaskIntoConstraints = false
    return s
}

/// Flat rounded surface drawn with dynamic colours (re-resolved at every draw, so light/dark switches are exact).
@MainActor
class SurfaceView: NSView {
    var fill: NSColor? = PT.tile { didSet { needsDisplay = true } }
    var stroke: NSColor? = PT.tileStroke { didSet { needsDisplay = true } }
    var radius: CGFloat = PT.radius { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        if let fill { fill.setFill(); path.fill() }
        if let stroke { stroke.setStroke(); path.lineWidth = 1; path.stroke() }
    }
}

/// Clickable text: pointing-hand cursor, underline on hover, link role for VoiceOver.
@MainActor
final class LinkLabel: NSTextField {
    var onClick: (() -> Void)?
    private var baseText = ""
    private var baseFont: NSFont = PT.bodyFont
    private var baseColor: NSColor = .linkColor
    private var hovering = false

    init(_ text: String, font: NSFont = PT.bodyFont, color: NSColor = .linkColor, lines: Int = 1, charWrap: Bool = false) {
        super.init(frame: .zero)
        isEditable = false; isSelectable = false; isBordered = false; drawsBackground = false
        translatesAutoresizingMaskIntoConstraints = false
        cell?.wraps = lines != 1
        cell?.isScrollable = false
        maximumNumberOfLines = lines
        lineBreakMode = lines == 1 ? .byTruncatingMiddle : (charWrap ? .byCharWrapping : .byWordWrapping)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setAccessibilityRole(.link)
        set(text, font: font, color: color)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func set(_ text: String, font: NSFont? = nil, color: NSColor? = nil) {
        baseText = text
        if let font { baseFont = font }
        if let color { baseColor = color }
        render()
    }
    private func render() {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = lineBreakMode
        var a: [NSAttributedString.Key: Any] = [.font: baseFont, .foregroundColor: baseColor, .paragraphStyle: p]
        if hovering { a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        let s = NSAttributedString(string: baseText, attributes: a)
        if attributedStringValue != s { attributedStringValue = s }
        setAccessibilityLabel(baseText)
    }
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { onClick?(); return onClick != nil }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; render() }
    override func mouseExited(with event: NSEvent) { hovering = false; render() }
}

/// Small rounded label: "Facts", "Yes", "No".
@MainActor
final class Pill: SurfaceView {
    let label = makeLabel("", font: NSFont.systemFont(ofSize: 11, weight: .semibold))
    override init(frame: NSRect) {
        super.init(frame: frame)
        stroke = nil
        radius = 9
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    func set(_ text: String, fill: NSColor, color: NSColor) {
        setText(label, text)
        label.textColor = color
        self.fill = fill
        setAccessibilityLabel(text)
    }
}

/// Number formats the panels need that LucidDesign.Fmt does not have.
enum PanelFmt {
    static let dash = Fmt.unavailable
    /// Stat tile: "idle" below 0.005 cores, like the table.
    static func coresTile(_ c: Double) -> String { c < 0.005 ? "idle" : coresNumber(c) }
    /// A path that wraps only after a "/" (zero-width spaces after each slash), never inside a name.
    static func breakablePath(_ p: String) -> String { p.replacingOccurrences(of: "/", with: "/\u{200B}") }
    static func coresNumber(_ c: Double) -> String { c < 0.005 ? "0" : (c < 1 ? String(format: "%.2f", c) : String(format: "%.1f", c)) }
    static func sum(_ a: Double?, _ b: Double?) -> Double? {
        if a == nil && b == nil { return nil }
        return (a ?? 0) + (b ?? 0)
    }
    static func userName(_ uid: UInt32) -> String {
        if uid == getuid() { return "you" }
        if let pw = getpwuid(uid) { return String(cString: pw.pointee.pw_name) }
        return "user \(uid)"
    }
    static func nameFromID(_ id: String) -> String {
        if id == "group:system" { return "System" }
        if id == "group:other" { return "Other" }
        if id.hasPrefix("/") { return ((id as NSString).lastPathComponent as NSString).deletingPathExtension }
        if let dash = id.firstIndex(of: "-"), Int(id[..<dash]) != nil { return "process \(id[..<dash])" }
        return id
    }
}

/// A view whose rows react to a click.
@MainActor
class ClickableRow: NSView {
    var onClick: (() -> Void)?
    private var hover = false { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        if hover {
            let p = NSBezierPath(roundedRect: bounds.insetBy(dx: -4, dy: 0), xRadius: 6, yRadius: 6)
            PT.rowHover.setFill(); p.fill()
        }
    }
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hover = true }
    override func mouseExited(with event: NSEvent) { hover = false }
    override func accessibilityPerformPress() -> Bool { onClick?(); return onClick != nil }
}

/// Document view that grows with its content and starts at the top.
@MainActor
final class FlippedView: NSView { override var isFlipped: Bool { true } }

@MainActor
func makeScroll(content: NSView, in host: NSView) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = false
    scroll.scrollerStyle = .overlay
    let doc = FlippedView()
    doc.translatesAutoresizingMaskIntoConstraints = false
    scroll.documentView = doc
    host.addSubview(scroll)
    doc.addSubview(content)
    let clip = scroll.contentView
    NSLayoutConstraint.activate([
        scroll.leadingAnchor.constraint(equalTo: host.leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        scroll.topAnchor.constraint(equalTo: host.topAnchor),
        scroll.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        doc.topAnchor.constraint(equalTo: clip.topAnchor),
        doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
        doc.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
        content.topAnchor.constraint(equalTo: doc.topAnchor),
        content.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
        content.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
        content.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
    ])
    return scroll
}
