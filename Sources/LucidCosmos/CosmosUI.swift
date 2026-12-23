import SwiftUI
import Observation
import LucidDesign

/// What the glass overlays show. Written by the panel view when a sample arrives or the pointer / focus changes
/// (never per frame); the SwiftUI views read it.
@Observable
@MainActor
public final class CosmosUIModel {
    public struct Chip: Identifiable, Equatable { public let id: String; public let name: String; public let color: Color; public let detail: String }
    public struct ProcRow: Identifiable, Equatable { public let id: String; public let name: String; public let detail: String }
    public struct Focus: Equatable {
        public let id: String; public let name: String; public let color: Color
        public let cpu: String, memory: String, processes: String
        public let rows: [ProcRow]
    }
    public struct Tip: Equatable {
        public let title: String; public let color: Color; public let lines: [String]; public let hint: String?
    }

    public var kicker = "NEURAL COSMOS \u{00B7} THIS MAC"
    public var line1 = "Reading this Mac\u{2026}"
    public var line2 = ""
    public struct Word: Equatable { public let text: String; public let strong: Bool; public var color: Color? = nil
        public init(_ t: String, strong: Bool = false, color: Color? = nil) { text = t; self.strong = strong; self.color = color } }
    public var line1Words: [Word] = []
    public var line2Words: [Word] = []
    public var pressureColor = Color(red: 0.27, green: 0.88, blue: 0.63)
    /// This Mac has fans: the legend explains the cool-blue airflow.
    public var fans = false
    /// The GPU aurora and the storage ellipse are drawn only when those readings exist, so the legend lists them only then.
    public var gpuAurora = false
    public var storageRing = false
    public var chips: [Chip] = []
    public var focus: Focus?
    /// Which app is focused, apart from `focus` (whose rows change every sample): the main overlay reads only this one, so a new
    /// sample or a fly-in never makes it lay out again.
    public var focusedID: String?
    public var tip: Tip?
    public var size = CGSize(width: 800, height: 500)
    /// Closed until the user opens it with the ? button; the choice lasts for the session only (not saved).
    nonisolated(unsafe) static var sessionLegend = false
    public var legendOn = CosmosUIModel.sessionLegend
    public func setLegend(_ on: Bool) { if legendOn != on { legendOn = on }; CosmosUIModel.sessionLegend = on }
    public func toggleLegend() { setLegend(!legendOn) }
    public var hot: [String: CGRect] = [:]
    /// Offscreen shots: flat fills (materials cannot be drawn offscreen).
    public var flat = false

    @ObservationIgnored public var onFocus: (String) -> Void = { _ in }
    @ObservationIgnored public var onUnfocus: () -> Void = {}
    @ObservationIgnored public var onSelectProcess: (String) -> Void = { _ in }
    @ObservationIgnored public var onSelectApp: (String) -> Void = { _ in }
    @ObservationIgnored public var onHoverChip: (String?) -> Void = { _ in }
    @ObservationIgnored public var onTipSize: (CGSize) -> Void = { _ in }
    public init() {}
}

private extension View {
    func cosmosGlass(_ radius: CGFloat, flat: Bool) -> some View {
        let flat = flat || LucidGlassCard.noGlass   // material over an animated picture re-blurs every frame
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return self
            .background {
                if flat { shape.fill(Color(red: 0.10, green: 0.09, blue: 0.22).opacity(0.80)) }
                else { shape.fill(Color(red: 0.05, green: 0.05, blue: 0.13).opacity(0.46)).background(.ultraThinMaterial, in: shape) }
            }
            .overlay { shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.24), .white.opacity(0.05), .white.opacity(0.12)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1) }
            .environment(\.colorScheme, .dark)
    }
    func hotRect(_ id: String, _ model: CosmosUIModel, active: Bool = true) -> some View {
        onGeometryChange(for: CGRect.self) { active ? $0.frame(in: .named("cosmos")) : .null } action: { r in
            if r.isNull { if model.hot[id] != nil { model.hot[id] = nil } } else if model.hot[id] != r { model.hot[id] = r } }
            .onDisappear { model.hot[id] = nil }
    }
}

private let ink = PictureInk.ink
private let dim = PictureInk.dim
private let faint = PictureInk.faint

/// The glass overlay of the cosmos: the answer line, legend, app chips, focus panel and tooltip. All text is here, never in Metal.
public struct CosmosOverlay: View {
    let model: CosmosUIModel
    public init(model: CosmosUIModel) { self.model = model }

    public var body: some View {
        let compact = model.size.width < 760 || model.size.height < 440
        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 10) {
                answer(compact: compact)
                Spacer(minLength: 0)
                if model.legendOn && model.focusedID == nil && !compact && model.size.height >= 520 { legend.transition(.opacity) }
            }
            .padding(.leading, 16).padding(.top, 16).padding(.bottom, 62)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            // top right: legend switch, or the focus panel
            VStack(alignment: .trailing, spacing: 10) {
                if model.focusedID == nil, !compact { legendButton }
            }
            .padding(.trailing, 16).padding(.top, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)

            chipsRow
                .padding(.horizontal, 16).padding(.bottom, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)

        }
        .coordinateSpace(name: "cosmos")
        .animation(.easeOut(duration: 0.25), value: model.focusedID)
    }

    // MARK: answer line

    private func words(_ w: [CosmosUIModel.Word], size: CGFloat, weight: Font.Weight, base: Color, strong: Color) -> Text {
        var out = AttributedString()
        for e in w {
            var a = AttributedString(e.text)
            a.font = .system(size: size, weight: e.strong ? .semibold : weight)
            a.foregroundColor = e.color ?? (e.strong ? strong : base)
            out += a
        }
        return Text(out)
    }

    /// Text size of the answer card: follows the panel (1.0 at about 790 x 490), never below 1 or above 1.3.
    private var u: CGFloat { min(1.3, max(1, min(model.size.width / 790, model.size.height / 490))) }

    private func answer(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle().fill(model.pressureColor).frame(width: 7, height: 7).shadow(color: model.pressureColor, radius: 5)
                Text(model.kicker).font(.system(size: (11.5 * min(u, 1.15)).rounded(), weight: .semibold, design: .monospaced)).tracking(1.3).foregroundStyle(faint).lineLimit(1)
            }
            words(model.line1Words, size: compact ? 19 : (24 * u).rounded(), weight: .semibold, base: ink, strong: ink)
                .tracking(-0.3).padding(.top, 7).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            if !model.line2Words.isEmpty {
                words(model.line2Words, size: compact ? 13 : max(14, (14.5 * u).rounded()), weight: .regular, base: dim, strong: ink).padding(.top, 4).lineLimit(2)
            }
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 12)
        .frame(maxWidth: min(model.size.width * 0.66, 640), alignment: .leading)
        .fixedSize(horizontal: true, vertical: true)
        .cosmosGlass(18, flat: model.flat)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(model.line1 + ". " + model.line2)
        .hotRect("answer", model)
    }

    // MARK: legend

    private var legendButton: some View {
        Button { withAnimation(.easeOut(duration: 0.2)) { model.toggleLegend() } } label: {
            Image(systemName: model.legendOn ? "questionmark.circle.fill" : "questionmark.circle").font(.system(size: 15)).foregroundStyle(dim)
                .frame(width: 30, height: 30).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .cosmosGlass(15, flat: model.flat)
        .help(model.legendOn ? "Hide how to read it" : "How to read it")
        .accessibilityLabel(model.legendOn ? "Hide how to read the picture" : "Show how to read the picture")
        .hotRect("legendButton", model)
    }

    private struct Glyph: View {
        let kind: Int
        var body: some View {
            Canvas { c, s in
                let w = s.width, h = s.height
                let line = Color(white: 0.75, opacity: 0.6)
                switch kind {
                case 0:
                    c.stroke(Path(ellipseIn: CGRect(x: 1, y: 3, width: w - 2, height: h - 6)), with: .color(line), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                    c.stroke(Path(ellipseIn: CGRect(x: w * 0.27, y: h * 0.32, width: w * 0.46, height: h * 0.36)), with: .color(line), lineWidth: 1)
                    c.fill(Path(ellipseIn: CGRect(x: w * 0.62, y: h * 0.38, width: 5, height: 5)), with: .color(.white))
                case 1:
                    var p = Path(); p.move(to: CGPoint(x: 2, y: h * 0.72)); p.addQuadCurve(to: CGPoint(x: w - 4, y: h * 0.35), control: CGPoint(x: w * 0.5, y: 0))
                    c.stroke(p, with: .linearGradient(Gradient(colors: [Color(red: 0.3, green: 0.88, blue: 1).opacity(0), Color(red: 0.3, green: 0.88, blue: 1)]), startPoint: .zero, endPoint: CGPoint(x: w, y: 0)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    c.fill(Path(ellipseIn: CGRect(x: w - 8, y: h * 0.35 - 3, width: 6, height: 6)), with: .color(.white))
                case 2:
                    var p = Path(); p.move(to: CGPoint(x: 2, y: 3)); p.addLine(to: CGPoint(x: w / 2 - 3, y: h / 2)); p.addLine(to: CGPoint(x: 2, y: h - 3))
                    p.move(to: CGPoint(x: w - 2, y: 3)); p.addLine(to: CGPoint(x: w / 2 + 3, y: h / 2)); p.addLine(to: CGPoint(x: w - 2, y: h - 3))
                    p.move(to: CGPoint(x: 6, y: h / 2)); p.addLine(to: CGPoint(x: w - 6, y: h / 2))
                    c.stroke(p, with: .color(Color(red: 0.6, green: 0.53, blue: 1)), lineWidth: 1.2)
                case 3:
                    var p = Path(); p.move(to: CGPoint(x: 1, y: h / 2)); p.addLine(to: CGPoint(x: w - 1, y: h / 2))
                    c.stroke(p, with: .color(Color(red: 0.6, green: 0.53, blue: 1).opacity(0.5)), lineWidth: 1)
                    c.fill(Path(ellipseIn: CGRect(x: w * 0.55, y: h / 2 - 6, width: 12, height: 12)), with: .color(Color(red: 1, green: 0.69, blue: 0.29).opacity(0.4)))
                    c.fill(Path(ellipseIn: CGRect(x: w * 0.55 + 3.5, y: h / 2 - 2.5, width: 5, height: 5)), with: .color(.white))
                case 5:
                    let blue = Color(red: 0.30, green: 0.72, blue: 1)
                    for k in 0..<3 {
                        var p = Path()
                        p.addArc(center: CGPoint(x: w / 2, y: h / 2), radius: CGFloat(6 + k * 4), startAngle: .degrees(190 + Double(k) * 40), endAngle: .degrees(330 + Double(k) * 40), clockwise: false)
                        c.stroke(p, with: .color(blue.opacity(0.9 - Double(k) * 0.25)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                    }
                case 6:
                    var p = Path(); p.addArc(center: CGPoint(x: w / 2, y: h / 2), radius: min(w, h) * 0.42, startAngle: .degrees(150), endAngle: .degrees(400), clockwise: false)
                    c.stroke(p, with: .color(Color(red: 1, green: 0.38, blue: 0.82)), style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                case 7:
                    let e = Path(ellipseIn: CGRect(x: 1, y: 2, width: w - 2, height: h - 4))
                    c.stroke(e, with: .color(line.opacity(0.5)), lineWidth: 1)
                    c.stroke(e.trimmedPath(from: 0, to: 0.62), with: .color(Color(white: 0.92)), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                default:
                    let r = Path(ellipseIn: CGRect(x: 1, y: h * 0.28, width: w - 2, height: h * 0.44))
                    c.fill(r, with: .color(.black)); c.stroke(r, with: .color(Color(red: 1, green: 0.69, blue: 0.29)), lineWidth: 2)
                }
            }
            .frame(width: 26, height: 20)
        }
    }

    private var legend: some View {
        var rows: [(Int, String, String)] = [
            (0, "Closer to the centre", "= more memory. Dent depth follows memory too."),
            (1, "Faster, longer trail", "= more CPU. Glow brightens when busy."),
            (2, "Violet filaments", "join apps whose CPU rose and fell together this minute."),
            (3, "Light pulse", "= a CPU jump. It runs along the filaments to that app."),
            (4, "Horizon colour", "= memory pressure: cyan normal, amber warning, red critical."),
        ]
        if model.gpuAurora { rows.append((6, "Magenta ring", "= the GPU: a faint hint when idle, brighter and wider as the graphics chip works.")) }
        if model.storageRing { rows.append((7, "Outer ellipse", "= storage: the bright part, from 12 o'clock clockwise, is the share of the disk in use.")) }
        if model.fans { rows.append((5, "Thin streamlines", "= the fans' airflow round the core: a few and slow when idle, denser, brighter and faster as they work, warm-tinted near the core when they work hard.")) }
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
        .frame(width: 310, alignment: .leading)
        .cosmosGlass(16, flat: model.flat)
        .accessibilityElement(children: .combine)
        .hotRect("legend", model)
    }

    // MARK: chips

    private func chipRow(tight: Bool) -> some View {
        HStack(spacing: tight ? 1 : 6) {
            ForEach(model.chips) { c in
                let on = model.focusedID == c.id
                Button { on ? model.onUnfocus() : model.onFocus(c.id) } label: {
                    HStack(spacing: 6) {
                        Circle().fill(c.color).frame(width: 7, height: 7).shadow(color: c.color, radius: 4)
                        Text(c.name).font(.system(size: (tight ? 12.5 : 13.5) * min(u, 1.15), weight: .semibold)).foregroundStyle(on ? ink : Color(white: 1, opacity: 0.82)).lineLimit(1)
                    }
                    .padding(.horizontal, tight ? 7 : 11).padding(.vertical, 7)
                    .background(Capsule().fill(Color.white.opacity(on ? 0.20 : 0.0)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { model.onHoverChip($0 ? c.id : nil) }
                .help("\(c.name): \(c.detail). Click to fly to it.")
                .accessibilityLabel("\(c.name), \(c.detail)")
                .accessibilityHint(on ? "Back to the whole picture" : "Focus this app")
            }
        }
        .padding(4)
    }

    private var chipsRow: some View {
        ViewThatFits(in: .horizontal) {
            chipRow(tight: false)
            chipRow(tight: true)
            ScrollView(.horizontal, showsIndicators: false) { chipRow(tight: true) }
        }
        .frame(maxWidth: max(120, model.size.width - 32))
        .fixedSize(horizontal: false, vertical: true)
        .cosmosGlass(17, flat: model.flat)
        .opacity(model.chips.isEmpty ? 0 : 1)
        .hotRect("chips", model)
    }

}

/// The focus panel of an app (name, numbers, process rows): its own hosting view, so building it or refreshing its rows each
/// sample never lays out the rest of the overlay.
public struct CosmosFocusView: View {
    let model: CosmosUIModel
    public init(model: CosmosUIModel) { self.model = model }
    public var body: some View {
        // The panel is always built (invisible, not hit-testable and not a hot rect while nothing is focused): the first fly-in
        // then only changes its texts and fades it in, instead of building the whole view tree in one frame.
        ZStack(alignment: .topTrailing) {
            focusPanel(model.focus ?? Self.placeholder, shown: model.focus != nil)
                .opacity(model.focus != nil ? 1 : 0)
                .allowsHitTesting(model.focus != nil)
                .offset(x: model.focus != nil ? 0 : 12)
        }
        .padding(.trailing, 16).padding(.top, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .coordinateSpace(name: "cosmos")
        .animation(.easeOut(duration: 0.2), value: model.focus?.id)
    }
    static let placeholder = CosmosUIModel.Focus(id: "", name: " ", color: .clear, cpu: " ", memory: " ", processes: " ",
                                                 rows: (0..<8).map { CosmosUIModel.ProcRow(id: "\($0)", name: " ", detail: " ") })

    private func focusPanel(_ f: CosmosUIModel.Focus, shown: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                Circle().fill(f.color).frame(width: 9, height: 9).shadow(color: f.color, radius: 6)
                Text(f.name).font(.system(size: 20, weight: .semibold)).tracking(-0.3).foregroundStyle(ink).lineLimit(1)
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                stat(f.cpu, "CPU"); stat(f.memory, "MEMORY"); stat(f.processes, "PROCESSES")
            }
            VStack(spacing: 1) {
                ForEach(Array(f.rows.enumerated()), id: \.offset) { _, r in
                    Button { model.onSelectProcess(r.id) } label: {
                        HStack(spacing: 8) {
                            Text(r.name).font(.system(size: 13)).foregroundStyle(ink).lineLimit(1)
                            Spacer(minLength: 6)
                            Text(r.detail).font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(dim).lineLimit(1).fixedSize().layoutPriority(1)
                        }
                        .padding(.horizontal, 7).padding(.vertical, 4).contentShape(Rectangle())
                    }
                    .buttonStyle(CosmosRowStyle())
                    .accessibilityLabel("\(r.name), \(r.detail)").accessibilityHint("Select in the inspector")
                }
            }
            HStack(spacing: 8) {
                Button { model.onUnfocus() } label: { Label("Back", systemImage: "arrow.left").font(.system(size: 12.5, weight: .medium)).fixedSize().padding(.horizontal, 11).padding(.vertical, 5).background(Capsule().fill(.white.opacity(0.12))) }
                    .buttonStyle(.plain).foregroundStyle(ink)
                Button { model.onSelectApp(f.id) } label: { Label("Inspect", systemImage: "sidebar.right").font(.system(size: 12.5, weight: .medium)).fixedSize().padding(.horizontal, 11).padding(.vertical, 5).background(Capsule().fill(.white.opacity(0.12))) }
                    .buttonStyle(.plain).foregroundStyle(ink)
            }
        }
        .padding(14)
        .frame(width: min(300, max(220, model.size.width * 0.34)))
        .cosmosGlass(18, flat: model.flat)
        .hotRect("focus", model, active: shown)
    }

    private func stat(_ v: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(v).font(.system(size: 14, weight: .semibold)).foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.system(size: 11, weight: .medium, design: .monospaced)).tracking(0.3).lineLimit(1).minimumScaleFactor(0.85).foregroundStyle(faint)
        }
        .padding(.horizontal, 8).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.06)))
    }

}

/// The tooltip: its own small hosting view that the panel moves with the pointer (a frame change, never a SwiftUI update).
public struct CosmosTipView: View {
    let model: CosmosUIModel
    public init(model: CosmosUIModel) { self.model = model }
    public var body: some View {
        if let t = model.tip {
            tooltip(t)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { model.onTipSize($0) }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else { Color.clear }
    }
    private func tooltip(_ t: CosmosUIModel.Tip) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                Circle().fill(t.color).frame(width: 7, height: 7).shadow(color: t.color, radius: 5)
                Text(t.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
            }
            ForEach(t.lines, id: \.self) { Text($0).font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(dim) }
            if let h = t.hint { Text(h).font(.system(size: 12)).foregroundStyle(faint).padding(.top, 2) }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .fixedSize()
        .cosmosGlass(13, flat: model.flat)
        .allowsHitTesting(false)
    }
}

private struct CosmosRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.white.opacity(configuration.isPressed ? 0.16 : 0.0)))
    }
}
