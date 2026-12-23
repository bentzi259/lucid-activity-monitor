import SwiftUI
import AppKit
import QuartzCore
import Observation
import LucidDesign
import LucidCore

/// What the glass overlays show. Written by the panel view when a sample arrives or the pointer changes (never per frame);
/// the SwiftUI views read it. All text of the picture lives here, never in Metal.
@Observable
@MainActor
public final class InstrumentsUIModel {
    public struct DialText: Equatable {
        public var scale: [String] = ["0", "", "", "", ""]
        public var name = ""
        public var readout = ""
        public var unit = ""
    }
    public struct Row: Identifiable, Equatable { public let id: Int; public let color: Color; public let name: String; public let value: String; public let frac: Double? }
    public struct Tip: Equatable {
        public var title: String; public var sub: String?; public var rows: [Row]; public var foot: String?; public var hint: String?
        public var x: Double, y: Double
        public var below: Bool
    }
    public struct DialFrame: Equatable { public var x: Double, y: Double, r: Double }
    /// The fan dial's words (nil readout = this Mac has no fans, nothing is drawn).
    public struct FanText: Equatable { public var readout: String? = nil; public var alpha = 0.5 }

    public var kicker = "GLASS INSTRUMENTS \u{00B7} THIS MAC"
    public var line1Words: [InstrumentsWord] = []
    public var line2Words: [InstrumentsWord] = []
    public var line1 = "Reading this Mac\u{2026}"
    public var line2 = ""
    public var pressureColor = Color(red: 0.27, green: 0.88, blue: 0.63)
    public var event: String?
    public var dials: [DialText] = Array(repeating: DialText(), count: 5)
    public var frames: [DialFrame] = Array(repeating: DialFrame(x: 0, y: 0, r: 100), count: 5)
    /// Assigning the same tip again does not invalidate the overlay (the pointer sets it on every move; @Observable notifies even for an equal value).
    public var tip: Tip? { get { tipStore } set { if newValue != tipStore { tipStore = newValue } } }
    private var tipStore: Tip?
    public var fan = FanText()
    /// The disk's words: free of total, a thin capacity bar and the read / write rate (nil = not read: nothing drawn).
    public struct StorageWords: Equatable { public var free = "", total = "", rates: String? = nil, arrows: String? = nil, busy: String? = nil, busyPct = 0.0, used = 0.0 }
    public var storage: StorageWords?
    public var fanFrame = DialFrame(x: 0, y: 0, r: 40)
    public var diskFrame = DialFrame(x: 0, y: 0, r: 70)
    /// The disk label block in screen points: fonts, top (below the pressure ring, from the platter centre) and a generous height.
    public static func diskLabelMetrics(r R: Double, compact: Bool) -> (nf: Double, rf: Double, uf: Double, top: Double, height: Double) {
        let nf = max(10.5, R * 0.14), rf = max(13, R * 0.27), uf = max(10.5, R * 0.14)
        return (nf, rf, uf, R * 1.0, (rf + (compact ? uf : nf) + uf * 0.95 * 2) * 1.25 + R * 0.09)
    }
    public var size = CGSize(width: 800, height: 500)
    /// Closed until the user opens it with the ? button; the choice lasts for the session only (not saved).
    nonisolated(unsafe) static var sessionLegend = false
    public var legendOn = InstrumentsUIModel.sessionLegend
    public func setLegend(_ on: Bool) { if legendOn != on { legendOn = on }; InstrumentsUIModel.sessionLegend = on }
    public func toggleLegend() { setLegend(!legendOn) }
    public var hot: [String: CGRect] = [:]
    public var flat = false
    public var coreCount = 0
    @ObservationIgnored public var onHoverChange: () -> Void = {}
    public init() {}
}

private let ink = PictureInk.ink
private let dim = PictureInk.dim
private let faint = PictureInk.faint

extension View {
    func instrGlass(_ radius: CGFloat, flat: Bool) -> some View {
        let flat = flat || LucidGlassCard.noGlass   // material over an animated picture re-blurs every frame
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return self
            .background {
                if flat { shape.fill(Color(red: 0.10, green: 0.115, blue: 0.17).opacity(0.90)) }
                else { shape.fill(Color(red: 0.06, green: 0.07, blue: 0.11).opacity(0.50)).background(.ultraThinMaterial, in: shape) }
            }
            .overlay { shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.20), .white.opacity(0.05), .white.opacity(0.10)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1) }
            .environment(\.colorScheme, .dark)
    }
    func instrHot(_ id: String, _ model: InstrumentsUIModel) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named("instruments")) } action: { r in if model.hot[id] != r { model.hot[id] = r } }
            .onDisappear { model.hot[id] = nil }
    }
}

/// One app chip, drawn with Core Animation layers (no SwiftUI): the panel moves it every drawn frame by position and opacity only,
/// and its text is set once per sample, so a moving chip never makes SwiftUI lay anything out.
@MainActor
public final class InstrumentsChipLayerView: NSView {
    private let dot = CALayer(), nameL = CATextLayer(), detailL = CATextLayer()
    private var name = "", detail = "", color = NSColor.white
    private var scale = 0.0, size = CGSize.zero
    public var flat = false { didSet { if flat != oldValue { restyle() } } }
    public var selectable = true
    public var onSelect: () -> Void = {}

    public override var isFlipped: Bool { true }
    public override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.borderWidth = 1
        for t in [nameL, detailL] { t.truncationMode = t === nameL ? .middle : .end; t.alignmentMode = .left; t.isWrapped = false; t.allowsFontSubpixelQuantization = true }
        dot.shadowOffset = .zero; dot.shadowOpacity = 0.9
        layer?.addSublayer(dot); layer?.addSublayer(nameL); layer?.addSublayer(detailL)
        setAccessibilityElement(true); setAccessibilityRole(.button)
        restyle()
    }
    public required init?(coder: NSCoder) { fatalError() }
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }
    public override func accessibilityPerformPress() -> Bool { if selectable { onSelect() }; return selectable }

    private func restyle() {
        layer?.backgroundColor = (flat ? NSColor(srgbRed: 0.10, green: 0.115, blue: 0.17, alpha: 0.92) : NSColor(srgbRed: 0.05, green: 0.06, blue: 0.10, alpha: 0.66)).cgColor
        layer?.borderColor = NSColor(white: 1, alpha: flat ? 0.16 : 0.13).cgColor
    }

    public func set(name n: String, detail d: String, color c: NSColor, selectable sel: Bool) {
        selectable = sel
        if n == name && d == detail && c == color { return }
        name = n; detail = d; color = c
        setAccessibilityLabel(d.isEmpty ? n : "\(n), \(d)")
        relayout(force: true)
    }
    /// Size and text size for the panel's scale (changes only when the panel is resized).
    public func setScale(_ s: Double, size sz: CGSize) {
        if s == scale && sz == size { return }
        scale = s; size = sz
        relayout(force: true)
    }

    private func relayout(force: Bool) {
        guard size.width > 0 else { return }
        let k = backingScale
        let s = scale
        let nameSize = max(12.5, 13.5 * s), detailSize = max(11, 10.5 * s + 0.5)
        let pad = 9 * s, dotD = 9 * s
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer?.cornerRadius = 15 * s
        // Row 1: dot and name. Row 2: the numbers, from the left edge, so they have the whole chip width.
        let nx = pad + dotD + 6 * s, nw = max(10, size.width - nx - 8 * s), dw = max(10, size.width - 2 * pad)
        let nameH = ceil(nameSize * 1.25), detailH = ceil(detailSize * 1.25)
        let hasDetail = !detail.isEmpty
        let total = hasDetail ? nameH + 1 + detailH : nameH
        let top = (size.height - total) / 2
        dot.frame = CGRect(x: pad, y: top + nameH / 2 - dotD / 2, width: dotD, height: dotD)
        dot.cornerRadius = dotD / 2
        dot.backgroundColor = color.cgColor; dot.shadowColor = color.cgColor; dot.shadowRadius = 4 * s
        nameL.contentsScale = k; detailL.contentsScale = k
        nameL.font = NSFont.systemFont(ofSize: nameSize, weight: .semibold); nameL.fontSize = nameSize
        nameL.foregroundColor = NSColor(white: 0.96, alpha: 1).cgColor; nameL.string = name
        nameL.frame = CGRect(x: nx, y: top, width: nw, height: nameH)
        detailL.font = NSFont.monospacedDigitSystemFont(ofSize: detailSize, weight: .regular); detailL.fontSize = detailSize
        detailL.foregroundColor = NSColor(white: 1, alpha: 0.66).cgColor; detailL.string = detail
        detailL.frame = CGRect(x: pad, y: top + nameH + 1, width: dw, height: detailH)
        detailL.isHidden = !hasDetail
        CATransaction.commit()
    }
    private var backingScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }
    public override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); relayout(force: true) }
}

/// The glass overlay: answer line, legend, dial scales and readouts, tooltip. (Chips are separate views the panel moves.)
public struct InstrumentsOverlay: View {
    let model: InstrumentsUIModel
    public init(model: InstrumentsUIModel) { self.model = model }

    public var body: some View {
        let compact = model.size.width < 760 || model.size.height < 440
        ZStack(alignment: .topLeading) {
            dialLabels
            VStack(alignment: .leading, spacing: 10) { answer(compact: compact); Spacer(minLength: 0) }
                .padding(.leading, 16).padding(.top, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            VStack(alignment: .trailing, spacing: 10) {
                if model.legendOn && !compact { legend.transition(.opacity) } else if !compact { Spacer().frame(height: 0) }
            }
            .padding(.trailing, 16).padding(.top, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            if !compact { legendButton.padding(.trailing, 16).padding(.bottom, 12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing) }
            footer
            if let t = model.tip { tooltip(t) }
        }
        .coordinateSpace(name: "instruments")
        .animation(.easeOut(duration: 0.25), value: model.legendOn)
    }

    // MARK: storage

    /// The disk's words under its platter, like the dials': "STORAGE", the free space big, then "of 2.00 TB" and the read / write rate.
    @ViewBuilder private var diskLabel: some View {
        if let st = model.storage {
            let f = model.diskFrame, R = f.r
            let compact = model.size.width < 1000
            let m = InstrumentsUIModel.diskLabelMetrics(r: R, compact: compact)
            let nf = m.nf, rf = m.rf, uf = m.uf
            VStack(spacing: R * 0.03) {
                Text(st.free).font(.system(size: rf, weight: .medium)).foregroundStyle(ink)
                Text("STORAGE \u{00B7} of \(st.total)").font(.system(size: compact ? uf : nf, weight: .medium, design: compact ? .default : .monospaced)).foregroundStyle(Color(white: 0.75, opacity: 0.8))
                if let a = st.arrows { Text(a).font(.system(size: uf * (compact ? 0.78 : 0.95), weight: .medium, design: .monospaced)).foregroundStyle(Color(white: 1, opacity: 0.72)) }
                if let b = st.busy {
                    let c = DiskBusy.rgb(st.busyPct)
                    Text(compact ? String(b.split(separator: "\u{00B7}")[0]).trimmingCharacters(in: .whitespaces) : b).font(.system(size: uf * (compact ? 0.82 : 0.95), weight: .semibold, design: .monospaced)).foregroundStyle(Color(red: c.r, green: c.g, blue: c.b).opacity(0.95))
                }
            }
            .lineLimit(1).minimumScaleFactor(0.5).fixedSize()
            .position(x: f.x, y: f.y + m.top + m.height / 2)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Storage, \(st.free) of \(st.total)\(st.rates.map { ". " + $0 } ?? "")\(st.busy.map { ". Disk " + $0 } ?? "")")
        }
    }

    // MARK: dial labels

    private var dialLabels: some View {
        let A0 = Double.pi * 0.75, SWP = Double.pi * 1.5
        return ZStack(alignment: .topLeading) {
            ForEach(0..<5, id: \.self) { i in
                let f = model.frames[i], t = model.dials[i]
                let R = f.r
                let big = i == 0 || i == 1
                let nf = max(11, R * (big ? 0.085 : 0.095)), rf = max(13, R * (big ? 0.172 : 0.17)), uf = max(11, R * (big ? 0.085 : 0.095))
                // Small dials (swap, net) show no scale numerals: the line under the readout already gives the max
                // ("90% of 14.0 GB"), and 0/max numerals collided with the readout on small panels.
                let lr = big ? 0.67 : 0.57
                let ticks = big ? [0, 1, 2, 3, 4] : []
                ForEach(ticks, id: \.self) { k in
                    let a = A0 + SWP * Double(k) / 4
                    Text(t.scale[k]).font(.system(size: nf, weight: .medium, design: .monospaced)).foregroundStyle(Color(white: 0.72, opacity: 0.8))
                        .lineLimit(1).fixedSize()
                        .position(x: f.x + cos(a) * R * lr, y: f.y + sin(a) * R * lr)
                }
                // The readout sits in the bottom gap between the "0" and the max numeral and shrinks to fit it, never over them.
                let cornerX = R * lr * 0.7071, cornerY = R * lr * 0.7071
                let hw = CGFloat(max(t.scale[0].count, t.scale[4].count)) * nf * 0.31 + 0.03 * R
                let gap = big ? max(R * 0.3, 2 * (cornerX - hw - 0.07 * R)) : R * 1.05
                Text(i == 3 && R < 130 ? "NET" : t.name).font(.system(size: max(11, R * 0.07), weight: .medium, design: .monospaced)).tracking(R * 0.018).foregroundStyle(Color(white: 0.7, opacity: 0.85))
                    .lineLimit(1).minimumScaleFactor(min(1, 11 / max(11, R * 0.07))).frame(width: R * 0.9)
                    .position(x: f.x, y: f.y + R * 0.2)
                Text(t.readout).font(.system(size: rf, weight: .medium)).foregroundStyle(ink).lineLimit(1).minimumScaleFactor(min(1, 11 / rf))
                    .frame(width: gap).position(x: f.x, y: f.y + cornerY)
                // Small dials show one value (the readout); the second line is only for the two big dials.
                if big {
                    Text(t.unit).font(.system(size: uf, weight: .regular)).foregroundStyle(Color(white: 1, opacity: 0.55)).lineLimit(1).minimumScaleFactor(min(1, 11 / uf))
                        .frame(width: R * 1.1).position(x: f.x, y: f.y + cornerY + rf * 0.5 + uf * 0.85)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .overlay(alignment: .topLeading) { fanLabel }
        .overlay(alignment: .topLeading) { diskLabel }
    }

    /// "FANS \u{00B7} RPM" over the rpm of each fan, below the fan module; faint while the fans idle, like the module.
    @ViewBuilder private var fanLabel: some View {
        if let t = model.fan.readout {
            let f = model.fanFrame
            // Two short lines no wider than the gap between the CPU and memory dials, so the label never runs across them.
            let w = f.r * 2.6, fs = max(11, f.r * 0.24)
            Text(t).font(.system(size: fs, weight: .medium, design: .monospaced))
                .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.9)
                .foregroundStyle(Color(white: 0.80, opacity: model.fan.alpha))
                .frame(width: w).position(x: f.x, y: f.y + f.r + fs * 1.45)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    // MARK: answer line

    private func words(_ w: [InstrumentsWord], size: CGFloat, weight: Font.Weight, base: Color, strong: Color) -> Text {
        var out = AttributedString()
        for e in w {
            var a = AttributedString(e.text)
            a.font = .system(size: size, weight: e.strong ? .semibold : weight)
            a.foregroundColor = e.strong ? strong : base
            out += a
        }
        return Text(out)
    }

    /// Text size of the answer card: follows the panel (1.0 at the 1280 x 720 composition), never below 0.85 or above 1.2.
    private var u: CGFloat { min(1.2, max(0.85, min(model.size.width / 1280, model.size.height / 720))) }

    private func answer(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle().fill(model.pressureColor).frame(width: 7, height: 7).shadow(color: model.pressureColor, radius: 5)
                Text(model.kicker).font(.system(size: 11.5, weight: .semibold, design: .monospaced)).tracking(1.3).foregroundStyle(faint).lineLimit(1)
            }
            words(model.line1Words, size: compact ? 18 : (24 * u).rounded(), weight: .semibold, base: ink, strong: ink)
                .tracking(-0.3).padding(.top, 7).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            if !model.line2Words.isEmpty {
                words(model.line2Words, size: compact ? 12.5 : max(12.5, (14 * u).rounded()), weight: .regular, base: dim, strong: ink).padding(.top, 4).lineLimit(2)
            }
            if let ev = model.event {
                HStack(spacing: 7) {
                    Circle().fill(Color(red: 0.45, green: 0.85, blue: 1)).frame(width: 6, height: 6)
                    Text(ev).font(.system(size: 12, design: .monospaced)).foregroundStyle(faint).lineLimit(1)
                }.padding(.top, 7)
            }
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 12)
        .frame(maxWidth: min(model.size.width - 32 - (model.legendOn && !compact ? 336 : 0), 720), alignment: .leading)
        .fixedSize(horizontal: true, vertical: true)
        .instrGlass(18, flat: model.flat)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(model.line1 + ". " + model.line2)
        .instrHot("answer", model)
    }

    // MARK: legend

    private var legendButton: some View {
        Button { withAnimation(.easeOut(duration: 0.2)) { model.toggleLegend() } } label: {
            Image(systemName: model.legendOn ? "questionmark.circle.fill" : "questionmark.circle").font(.system(size: 15)).foregroundStyle(dim)
                .frame(width: 30, height: 30).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .instrGlass(15, flat: model.flat)
        .help(model.legendOn ? "Hide how to read it" : "How to read it")
        .accessibilityLabel(model.legendOn ? "Hide how to read the picture" : "Show how to read the picture")
        .instrHot("legendButton", model)
    }

    private struct Glyph: View {
        let kind: Int
        var body: some View {
            Canvas { c, s in
                let w = s.width, h = s.height
                let line = Color(white: 0.75, opacity: 0.7)
                switch kind {
                case 0:
                    var p = Path(); p.addArc(center: CGPoint(x: w / 2, y: h * 0.62), radius: w * 0.38, startAngle: .degrees(200), endAngle: .degrees(340), clockwise: false)
                    c.stroke(p, with: .color(Color(red: 0.3, green: 0.86, blue: 1)), style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                    var n = Path(); n.move(to: CGPoint(x: w / 2, y: h * 0.62)); n.addLine(to: CGPoint(x: w * 0.78, y: h * 0.28))
                    c.stroke(n, with: .color(.white), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                case 1:
                    var p = Path(); p.move(to: CGPoint(x: 2, y: h * 0.8)); p.addCurve(to: CGPoint(x: w - 2, y: h * 0.25), control1: CGPoint(x: w * 0.5, y: h * 0.8), control2: CGPoint(x: w * 0.5, y: h * 0.25))
                    c.stroke(p, with: .color(Color(red: 1, green: 0.62, blue: 0.37)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                case 2:
                    for i in 0..<6 { let a = Double(i) / 5 * .pi; c.fill(Path(ellipseIn: CGRect(x: w / 2 + cos(.pi + a) * w * 0.38 - 1.4, y: h * 0.8 + sin(.pi + a) * h * 0.62 - 1.4, width: 2.8, height: 2.8)), with: .color(Color(red: 0.3, green: 0.86, blue: 1))) }
                case 3:
                    c.stroke(Path(ellipseIn: CGRect(x: 2, y: 1, width: w - 4, height: h - 2)), with: .color(line), lineWidth: 1)
                    var n = Path(); n.move(to: CGPoint(x: w / 2, y: h / 2)); n.addLine(to: CGPoint(x: w * 0.72, y: h * 0.3))
                    c.stroke(n, with: .color(.white), lineWidth: 1.3)
                case 5:
                    let ctr = CGPoint(x: w / 2, y: h / 2)
                    c.stroke(Path(ellipseIn: CGRect(x: 2, y: 1, width: w - 4, height: h - 2)), with: .color(line), lineWidth: 1)
                    for k in 0..<3 {
                        let a = Double(k) * 2.0944 + 0.4
                        var b = Path(); b.move(to: ctr); b.addQuadCurve(to: CGPoint(x: ctr.x + cos(a + 0.7) * w * 0.34, y: ctr.y + sin(a + 0.7) * h * 0.34), control: CGPoint(x: ctr.x + cos(a) * w * 0.3, y: ctr.y + sin(a) * h * 0.3))
                        c.stroke(b, with: .color(Color(red: 0.43, green: 0.78, blue: 1)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    }
                default:
                    var p = Path(); p.move(to: CGPoint(x: 2, y: h - 3)); p.addLine(to: CGPoint(x: w * 0.4, y: 3)); p.addLine(to: CGPoint(x: w * 0.65, y: h * 0.7)); p.addLine(to: CGPoint(x: w - 2, y: h * 0.25))
                    c.stroke(p, with: .color(Color(red: 0.45, green: 0.55, blue: 1).opacity(0.8)), lineWidth: 1)
                    for pt in [CGPoint(x: 2, y: h - 3), CGPoint(x: w * 0.4, y: 3), CGPoint(x: w * 0.65, y: h * 0.7), CGPoint(x: w - 2, y: h * 0.25)] { c.fill(Path(ellipseIn: CGRect(x: pt.x - 2, y: pt.y - 2, width: 4, height: 4)), with: .color(Color(red: 0.5, green: 0.6, blue: 1))) }
                }
            }
            .frame(width: 26, height: 22)
        }
    }

    private var legend: some View {
        var rows: [(Int, String, String)] = [
            (0, "Needle", "now; the coloured track is split by app."),
            (1, "Fibre width", "= that app's share of the dial."),
            (2, "\(model.coreCount > 0 ? "\(min(model.coreCount, InstrumentsScene.ringTicks))" : "Rim") rim ticks", model.coreCount > InstrumentsScene.ringTicks ? "= the \(model.coreCount) CPU cores in groups, lit by the busiest." : "= the CPU cores, lit by load."),
            (3, "Sub-dial", "hottest core \u{00B7} cached files \u{00B7} compressed \u{00B7} upload."),
            (4, "Faint web behind", "is decoration. It fires more often as total CPU busy rises."),
        ]
        if model.fan.readout != nil { rows.append((5, "Twin fan rotors", "= one per fan, between CPU and memory. They turn slower than real (the real speed would flicker); the blur is the real speed: separate blades when slow, a soft disc near the top. Ring = idle-to-top range, notch = target, streamlines = airflow, denser with effort.")) }
        return VStack(alignment: .leading, spacing: 8) {
            Text("HOW TO READ IT").font(.system(size: 11.5, weight: .semibold, design: .monospaced)).tracking(1.3).foregroundStyle(faint)
            ForEach(rows, id: \.0) { r in
                HStack(alignment: .center, spacing: 10) {
                    Glyph(kind: r.0)
                    Text("\(Text(r.1).fontWeight(.semibold).foregroundColor(ink)) \(Text(r.2).foregroundColor(dim))").font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(width: 320, alignment: .leading)
        .instrGlass(16, flat: model.flat)
        .accessibilityElement(children: .combine)
        .instrHot("legend", model)
    }

    private var footer: some View {
        Text("HOVER A DIAL OR AN APP \u{00B7} CLICK AN APP TO INSPECT IT")
            .font(.system(size: 11, design: .monospaced)).tracking(1.4).foregroundStyle(Color(white: 1, opacity: 0.34))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom).padding(.bottom, 8)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    // MARK: tooltip

    private func tooltip(_ t: InstrumentsUIModel.Tip) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(t.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
            if let s = t.sub { Text(s).font(.system(size: 11.5, weight: .medium, design: .monospaced)).foregroundStyle(faint) }
            VStack(spacing: 5) {
                ForEach(t.rows) { r in
                    VStack(spacing: 3) {
                        HStack(spacing: 7) {
                            Circle().fill(r.color).frame(width: 7, height: 7)
                            Text(r.name).font(.system(size: 12.5)).foregroundStyle(ink).lineLimit(1)
                            Spacer(minLength: 10)
                            Text(r.value).font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(dim).lineLimit(1)
                        }
                        if let f = r.frac {
                            Capsule().fill(Color.white.opacity(0.08)).frame(height: 3)
                                .overlay(alignment: .leading) { GeometryReader { g in Capsule().fill(r.color).frame(width: max(2, g.size.width * min(1, max(0, f)))) } }
                        }
                    }
                }
            }.padding(.top, 3)
            if let f = t.foot { Text(f).font(.system(size: 11.5)).foregroundStyle(faint).fixedSize(horizontal: false, vertical: true).padding(.top, 3) }
            if let h = t.hint { Text(h).font(.system(size: 11.5)).foregroundStyle(faint).padding(.top, 1) }
        }
        .padding(.horizontal, 13).padding(.vertical, 10)
          .frame(width: 290, alignment: .leading)
        .instrGlass(13, flat: model.flat)
        .modifier(InstrumentsTipPlacement(x: t.x, y: t.y, below: t.below, bounds: model.size))
        .allowsHitTesting(false)
    }
}

private struct InstrumentsTipPlacement: ViewModifier {
    let x: Double, y: Double, below: Bool, bounds: CGSize
    @State private var size = CGSize(width: 290, height: 160)
    func body(content: Content) -> some View {
        let px = min(max(10, x - size.width / 2), bounds.width - size.width - 10)
        var py = below ? min(y, bounds.height - size.height - 8) : y - size.height
        py = max(8, py)
        return content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .offset(x: px, y: py)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
