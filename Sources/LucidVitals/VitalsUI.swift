import SwiftUI
import Observation
import LucidDesign
import LucidCore

/// What the glass overlays show. Written by the panel view when a sample arrives or the pointer / focus changes (never per frame).
@Observable
@MainActor
public final class VitalsUIModel {
    public struct Word: Equatable { public let text: String; public let strong: Bool; public var color: Color? = nil
        public init(_ t: String, strong: Bool = false, color: Color? = nil) { text = t; self.strong = strong; self.color = color } }
    public struct LaneLabel: Equatable, Identifiable {
        public let id: Int
        public let name: String, value: String
        public let color: Color
        public let appID: String?
        public var anchor: CGPoint            // design points: right edge, vertical centre
        public var anchorFocused: CGPoint     // where it sits when a lane is isolated (this lane or another)
    }
    public struct Card: Equatable, Identifiable {
        public let id: Int
        public let title: String, big: String, unit: String, sub: String, range: String, badge: String
        public let color: Color
        public var origin: CGPoint
    }
    /// The cooling strip under the cards (nil on a Mac without fans).
    public struct Strip: Equatable {
        public let big: String, unit: String, sub: String, range: String
        public let color: Color
        public var origin: CGPoint
        public let alpha: Double
    }
    public struct ProcRow: Identifiable, Equatable { public let id: String; public let name: String; public let cores: String; public let memory: String; public let fraction: Double }
    public struct Focus: Equatable { public let lane: Int; public let name: String; public let color: Color; public let sub: String; public let rows: [ProcRow]; public let more: Int }
    public struct Tip: Equatable { public let title: String; public let color: Color; public let big: String; public let lines: [String]; public var x: Double, y: Double }

    public var kicker = "LUCID \u{00B7} THIS MAC \u{00B7} LIVE"
    public var line1: [Word] = [.init("Reading this Mac\u{2026}")]
    public var line2: [Word] = []
    public var pressureColor = Color(red: 0.30, green: 0.92, blue: 0.62)
    public var labels: [LaneLabel] = []
    public var cards: [Card] = []
    public var strip: Strip?
    /// The disk's words under the lanes: free of total, a hairline capacity bar (filled = used) and the read / write rate (nil = not read).
    public struct StorageWords: Equatable { public var free = "", total = "", rates: String? = nil, busy: String? = nil, busyPct = 0.0, used = 0.0 }
    public var storage: StorageWords?
    public var focus: Focus?
    public var tip: Tip?
    public var wd = 1280.0
    public var k = 1.0
    public var ox = 0.0
    public var oy = 0.0
    public var size = CGSize(width: 800, height: 500)
    /// Closed until the user opens it with the ? button; the choice lasts for the session only (not saved).
    nonisolated(unsafe) static var sessionLegend = false
    public var legendOn = VitalsUIModel.sessionLegend
    public func setLegend(_ on: Bool) { if legendOn != on { legendOn = on }; VitalsUIModel.sessionLegend = on }
    public func toggleLegend() { setLegend(!legendOn) }
    public var hot: [String: CGRect] = [:]
    /// Offscreen shots: flat fills (materials cannot be drawn offscreen).
    public var flat = false
    public var answerText = ""

    @ObservationIgnored public var onSelectApp: (String) -> Void = { _ in }
    @ObservationIgnored public var onSelectProcess: (String) -> Void = { _ in }
    @ObservationIgnored public var onUnfocus: () -> Void = {}
    public init() {}
}

private let ink = PictureInk.vitalsInk
private let dim = PictureInk.vitalsDim
private let faint = PictureInk.vitalsFaint
private let sub = Color(red: 0.66, green: 0.73, blue: 0.85)

private extension View {
    /// The web design's glass: a faint blue-white gradient, a 1 px cool border, a soft inner glow.
    func vGlass(_ radius: CGFloat, flat: Bool, blur: Bool = true, solid: Bool = false) -> some View {
        let flat = flat || (blur && LucidGlassCard.noGlass)   // material over an animated picture re-blurs every frame
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return self
            .background {
                ZStack {
                    if flat { shape.fill(Color(red: 0.08, green: 0.14, blue: 0.29).opacity(solid ? 0.86 : 0.62)) }
                    else if blur { shape.fill(Color(red: 0.03, green: 0.06, blue: 0.14).opacity(0.30)).background(.ultraThinMaterial, in: shape) }
                    shape.fill(LinearGradient(colors: [Color(red: 0.75, green: 0.88, blue: 1).opacity(0.085), Color(red: 0.43, green: 0.67, blue: 1).opacity(0.025), .white.opacity(0.035)], startPoint: .topLeading, endPoint: .bottomTrailing))
                }
            }
            .overlay { shape.strokeBorder(Color(red: 0.71, green: 0.88, blue: 1).opacity(0.17), lineWidth: 1) }
            .environment(\.colorScheme, .dark)
    }
    func hotRect(_ id: String, _ model: VitalsUIModel) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named("vitals")) } action: { r in if model.hot[id] != r { model.hot[id] = r } }
            .onDisappear { model.hot[id] = nil }
    }
}

/// The glass overlay of Holographic vitals, laid out in the design's own space (720 pt tall) and scaled to the panel.
/// All text is here, never in Metal.
public struct VitalsOverlay: View {
    let model: VitalsUIModel
    public init(model: VitalsUIModel) { self.model = model }

    /// Text size in the design's 720 pt space. The design is scaled by k (about 0.7 on a small card), so sizes are lifted by up to 20 %
    /// and never fall below `minPt` on screen (11 pt for labels): the text stays readable while the composition keeps its proportions.
    private func fs(_ base: CGFloat, _ minPt: CGFloat = 11) -> CGFloat {
        let k = max(0.3, model.k)
        return max(base * min(1.2, max(1, 0.85 / k)), minPt / k)
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                answer
                legendButton
                ForEach(model.labels) { laneLabel($0) }
                ForEach(model.cards) { card($0) }
                if let st = model.strip { strip(st) }
                if let sw = model.storage, model.focus == nil { storageLine(sw) }
                if model.legendOn && model.focus == nil { legend }
                if let f = model.focus { focusPanel(f); backButton }
            }
            .frame(width: model.wd, height: VitalsLayout.hd, alignment: .topLeading)
            .scaleEffect(model.k, anchor: .topLeading)
            .frame(width: model.wd * model.k, height: VitalsLayout.hd * model.k, alignment: .topLeading)
            .offset(x: model.ox, y: model.oy)
            .animation(.easeInOut(duration: 0.45), value: model.focus?.lane)
            if let t = model.tip { tooltip(t) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .coordinateSpace(name: "vitals")
    }

    // MARK: answer

    private func words(_ w: [VitalsUIModel.Word], size: CGFloat, weight: Font.Weight, base: Color, strong: Color) -> Text {
        var out = AttributedString()
        for e in w {
            var a = AttributedString(e.text)
            a.font = .system(size: size, weight: e.strong ? .semibold : weight)
            a.foregroundColor = e.color ?? (e.strong ? strong : base)
            out += a
        }
        return Text(out)
    }

    private var answer: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Circle().fill(Color(red: 0.31, green: 0.84, blue: 1)).frame(width: 6, height: 6).shadow(color: Color(red: 0.31, green: 0.84, blue: 1), radius: 5)
                Text(model.kicker).font(.system(size: fs(10.5), weight: .semibold, design: .monospaced)).tracking(1.7).foregroundStyle(faint).lineLimit(1)
                Spacer(minLength: 8)
                if model.focus == nil { Text("hover a lane \u{00B7} click to isolate \u{00B7} esc").font(.system(size: fs(11), weight: .medium)).foregroundStyle(Color(red: 0.44, green: 0.52, blue: 0.66)).lineLimit(1) }
            }
            words(model.line1, size: fs(27), weight: .semibold, base: ink, strong: ink).tracking(-0.45).padding(.top, 6).lineLimit(1)
            if !model.line2.isEmpty { words(model.line2, size: fs(14.5), weight: .medium, base: sub, strong: ink).padding(.top, 3).lineLimit(1) }
        }
        .padding(.horizontal, 22).padding(.vertical, 15)
        .frame(width: 800, alignment: .leading)
        .vGlass(16, flat: model.flat)
        .offset(x: 40, y: 26)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(model.answerText)
    }

    // MARK: lane labels

    private func laneLabel(_ l: VitalsUIModel.LaneLabel) -> some View {
        let focused = model.focus != nil
        let isFocus = model.focus?.lane == l.id
        let p = focused ? l.anchorFocused : l.anchor
        var alpha = focused ? (isFocus ? 1.0 : 0.25) : 1.0
        // an isolated lane moves up into the first row: a label it would sit on top of is hidden
        if focused, !isFocus, let f = model.focus?.lane, let fl = model.labels.first(where: { $0.id == f }), abs(fl.anchorFocused.y - l.anchorFocused.y) < 34 { alpha = 0 }
        return VStack(alignment: .trailing, spacing: 2) {
            Button { if let a = l.appID { model.onSelectApp(a) } } label: {
                HStack(spacing: 7) {
                    Text(l.name).font(.system(size: fs(13.5, 12.5), weight: .semibold)).foregroundStyle(ink).lineLimit(1)
                    Circle().fill(l.color).frame(width: 7, height: 7).shadow(color: l.color, radius: 5)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(l.appID != nil ? "Select \(l.name) in the inspector" : l.name)
            .hotRect("lane\(l.id)", model)
            Text(l.value).font(.system(size: fs(11.5), weight: .medium, design: .monospaced)).foregroundStyle(Color(red: 0.62, green: 0.70, blue: 0.83)).padding(.trailing, 14)
        }
        .shadow(color: Color(red: 0.01, green: 0.02, blue: 0.07).opacity(0.95), radius: 5)
        .fixedSize()
        .frame(width: 170, alignment: .trailing)
        .position(x: p.x - 85, y: p.y - 17 + 17)
        .opacity(alpha)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(l.name), \(l.value)")
        .accessibilityHint(l.appID != nil ? "Select \(l.name) in the inspector" : "")
        .accessibilityAddTraits(l.appID != nil ? .isButton : [])
    }

    // MARK: vital cards

    private func card(_ c: VitalsUIModel.Card) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.75, green: 0.88, blue: 1).opacity(model.flat ? 0.16 : 0.10), Color(red: 0.35, green: 0.55, blue: 1).opacity(0.035), .white.opacity(0.045)], startPoint: .topLeading, endPoint: .bottomTrailing))
            RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color(red: 0.71, green: 0.88, blue: 1).opacity(0.17), lineWidth: 1)
            Text(c.title.uppercased()).font(.system(size: fs(10.5), weight: .semibold, design: .monospaced)).tracking(1.7).foregroundStyle(faint).offset(x: 112, y: 10)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(c.big).font(.system(size: fs(34), weight: .semibold)).tracking(-0.9).monospacedDigit().foregroundStyle(ink)
                if !c.unit.isEmpty { Text(c.unit).font(.system(size: fs(16), weight: .medium)).foregroundStyle(Color(red: 0.71, green: 0.78, blue: 0.90)) }
            }
            .lineLimit(1).fixedSize().offset(x: 112, y: 18)
            .shadow(color: c.color.opacity(0.18), radius: 6)
            Text(c.sub).font(.system(size: fs(12), weight: .medium)).foregroundStyle(Color(red: 0.62, green: 0.69, blue: 0.82)).lineLimit(1).offset(x: 112, y: 62)
            // The 60 s range shares the title's row; on a small card (text lifted to stay readable) there is no room for both.
            if model.k >= 0.95 {
                Text(c.range).font(.system(size: fs(10), weight: .medium, design: .monospaced)).foregroundStyle(faint).lineLimit(1).fixedSize()
                    .frame(width: 180, alignment: .trailing).offset(x: 304 - 16 - 180, y: 10)
            }
            if !c.badge.isEmpty {
                HStack(spacing: 4) { Circle().fill(c.color).frame(width: 5, height: 5); Text(c.badge.uppercased()).font(.system(size: fs(9.5), weight: .semibold, design: .monospaced)).tracking(1.1).foregroundStyle(c.color) }
                    .frame(width: 84).offset(x: 13, y: 86)
            }
        }
        .frame(width: VitalsLayout.cardW, height: VitalsLayout.cardH, alignment: .topLeading)
        .opacity(model.focus != nil ? 0.55 : 1)
        .offset(x: c.origin.x, y: c.origin.y)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(c.title) \(c.big)\(c.unit). \(c.sub)")
    }

    /// The Cooling card: the fifth card, same size and glass as the other four. The twin-rotor gauge is drawn in Metal at its left, the busiest fan's rpm
    /// is the big number, and the 60 s trace (with its idle-to-top band and target marker) is drawn in Metal under the words.
    private func strip(_ st: VitalsUIModel.Strip) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.75, green: 0.88, blue: 1).opacity(model.flat ? 0.16 : 0.10), Color(red: 0.35, green: 0.55, blue: 1).opacity(0.035), .white.opacity(0.045)], startPoint: .topLeading, endPoint: .bottomTrailing))
            RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color(red: 0.71, green: 0.88, blue: 1).opacity(0.17), lineWidth: 1)
            Text("COOLING").font(.system(size: fs(10.5), weight: .semibold, design: .monospaced)).tracking(1.7).foregroundStyle(faint).offset(x: 128, y: 10)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(st.big).font(.system(size: fs(34), weight: .semibold)).tracking(-0.9).monospacedDigit().foregroundStyle(ink)
                Text(st.unit).font(.system(size: fs(16), weight: .medium)).foregroundStyle(Color(red: 0.71, green: 0.78, blue: 0.90))
            }.lineLimit(1).fixedSize().offset(x: 128, y: 18).shadow(color: st.color.opacity(0.18), radius: 6)
            Text(st.sub).font(.system(size: fs(12), weight: .medium)).foregroundStyle(Color(red: 0.62, green: 0.69, blue: 0.82)).lineLimit(1).minimumScaleFactor(0.7)
                .frame(width: 172, alignment: .leading).offset(x: 128, y: 62)
            if model.k >= 0.95 && !st.range.isEmpty {
                Text(st.range).font(.system(size: fs(10), weight: .medium, design: .monospaced)).foregroundStyle(faint).lineLimit(1).fixedSize()
                    .frame(width: 140, alignment: .trailing).offset(x: 304 - 14 - 140, y: 10)
            }
        }
        .frame(width: VitalsLayout.cardW, height: VitalsLayout.cardH, alignment: .topLeading)
        .opacity(st.alpha * (model.focus != nil ? 0.55 : 1))
        .offset(x: st.origin.x, y: st.origin.y)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Cooling, \(st.big)\(st.unit). \(st.sub)")
        .help("Cooling \u{00B7} \(st.sub). One rotor per fan: the ring is the fan's range from its idle to its top speed, the notch its target. Rotors turn slower than real (it would flicker); the blur is the real speed. The line is the last minute; the band is the idle-to-top range.")
        .hotRect("fanCard", model)
    }

    // MARK: storage

    /// One quiet line under the lanes (left of the cards, so it never meets the Cooling card): STORAGE, free of total, a hairline bar, rates.
    private func storageLine(_ st: VitalsUIModel.StorageWords) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text("STORAGE").font(.system(size: fs(10.5), weight: .semibold, design: .monospaced)).tracking(1.7).foregroundStyle(faint)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(st.free).font(.system(size: fs(14), weight: .semibold)).foregroundStyle(ink)
                Text("of \(st.total)").font(.system(size: fs(12), weight: .medium)).foregroundStyle(sub)
            }
            Capsule().fill(Color(white: 1, opacity: 0.12)).frame(width: 96, height: 3)
                .overlay(alignment: .leading) { Capsule().fill(Color(red: 0.55, green: 0.78, blue: 1).opacity(0.85)).frame(width: 96 * min(1, max(0, st.used)), height: 3) }
            if let r = st.rates { Text(r).font(.system(size: fs(10), weight: .medium, design: .monospaced)).foregroundStyle(faint) }
            if let b = st.busy { let c = DiskBusy.rgb(st.busyPct); Text(b).font(.system(size: fs(10), weight: .medium, design: .monospaced)).foregroundStyle(Color(red: c.r, green: c.g, blue: c.b).opacity(0.8)) }
        }
        .lineLimit(1).fixedSize()
        .frame(width: VitalsLayout.laneX0 + 700 - 196, alignment: .leading)
        .offset(x: VitalsLayout.laneX0, y: 648)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Storage, \(st.free) of \(st.total)\(st.rates.map { ". " + $0 } ?? "")")
    }

    // MARK: legend

    private struct Glyph: View {
        let kind: Int
        var body: some View {
            Canvas { c, s in
                switch kind {
                case 0:
                    var p = Path(); p.move(to: CGPoint(x: 1, y: 14)); p.addLine(to: CGPoint(x: 7, y: 14)); p.addLine(to: CGPoint(x: 9, y: 11)); p.addLine(to: CGPoint(x: 11, y: 14)); p.addLine(to: CGPoint(x: 13, y: 14))
                    p.addLine(to: CGPoint(x: 15, y: 3)); p.addLine(to: CGPoint(x: 18, y: 20)); p.addLine(to: CGPoint(x: 20, y: 14)); p.addLine(to: CGPoint(x: 29, y: 14))
                    c.stroke(p, with: .color(Color(red: 0.31, green: 0.84, blue: 1)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                case 1:
                    var p = Path(); p.move(to: CGPoint(x: 5, y: 18)); p.addLine(to: CGPoint(x: 13, y: 7)); p.addLine(to: CGPoint(x: 23, y: 12)); p.move(to: CGPoint(x: 13, y: 7)); p.addLine(to: CGPoint(x: 16, y: 20))
                    c.stroke(p, with: .color(Color(red: 0.55, green: 0.62, blue: 1).opacity(0.7)), lineWidth: 1)
                    for (x, y, r) in [(5.0, 18.0, 2.0), (13, 7, 3), (23, 12, 2), (16, 20, 1.6)] { c.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: .color(Color(red: 0.78, green: 0.82, blue: 1))) }
                case 2:
                    var p = Path(); p.move(to: CGPoint(x: 2, y: 20)); p.addCurve(to: CGPoint(x: 17, y: 6), control1: CGPoint(x: 10, y: 20), control2: CGPoint(x: 8, y: 4)); p.addCurve(to: CGPoint(x: 26, y: 8), control1: CGPoint(x: 22, y: 8), control2: CGPoint(x: 22, y: 12))
                    c.stroke(p, with: .color(Color(red: 1, green: 0.62, blue: 0.85)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, dash: [1, 3]))
                    c.fill(Path(ellipseIn: CGRect(x: 23.4, y: 5.4, width: 5.2, height: 5.2)), with: .color(.white))
                case 4:
                    let blue = Color(red: 0.36, green: 0.80, blue: 1)
                    var p = Path(); p.addArc(center: CGPoint(x: 14, y: 12), radius: 9, startAngle: .degrees(135), endAngle: .degrees(405), clockwise: false)
                    c.stroke(p, with: .color(blue.opacity(0.35)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                    var q = Path(); q.addArc(center: CGPoint(x: 14, y: 12), radius: 9, startAngle: .degrees(135), endAngle: .degrees(300), clockwise: false)
                    c.stroke(q, with: .color(blue), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                    for k in 0..<4 {
                        let a = Double(k) * .pi / 2 + 0.3
                        var b = Path(); b.move(to: CGPoint(x: 14, y: 12)); b.addQuadCurve(to: CGPoint(x: 14 + cos(a + 0.8) * 5.5, y: 12 + sin(a + 0.8) * 5.5), control: CGPoint(x: 14 + cos(a) * 5, y: 12 + sin(a) * 5))
                        c.stroke(b, with: .color(blue), lineWidth: 1.3)
                    }
                default:
                    c.fill(Path(CGRect(x: 2, y: 3, width: 1.6, height: 18)), with: .color(.white.opacity(0.85)))
                    var p = Path(); p.move(to: CGPoint(x: 4, y: 12)); p.addLine(to: CGPoint(x: 26, y: 12))
                    c.stroke(p, with: .color(Color(red: 0.31, green: 0.84, blue: 1).opacity(0.4)), lineWidth: 1.4)
                    c.fill(Path(ellipseIn: CGRect(x: 0, y: 9, width: 6, height: 6)), with: .color(.white.opacity(0.6)))
                }
            }
            .frame(width: 28, height: 24)
        }
    }

    private var legend: some View {
        var items: [(Int, String, String)] = [(0, "Beat height", "= that app's CPU"), (1, "Neuron glow", "fires as fast as it works"),
                                               (2, "Cascade", "a CPU spike reaches the vitals"), (3, "Bright head", "= newest \u{00B7} 8 s per sweep")]
        if model.strip != nil { items.append((4, "Cooling card", "= one rotor per fan; ring = idle-to-top range, notch = target, blur = real speed, trace = last minute")) }
        return HStack(alignment: .top, spacing: 14) {
            ForEach(items, id: \.0) { it in
                HStack(alignment: .top, spacing: 9) {
                    Glyph(kind: it.0).padding(.top, 1)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(it.1).font(.system(size: fs(11.5), weight: .semibold)).foregroundStyle(Color(red: 0.89, green: 0.94, blue: 1))
                        Text(it.2).font(.system(size: fs(11.5))).foregroundStyle(Color(red: 0.62, green: 0.70, blue: 0.83)).fixedSize(horizontal: false, vertical: true)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 11)
        .frame(width: model.strip != nil ? 720 : 650, height: 64, alignment: .topLeading)
        .vGlass(16, flat: model.flat)
        .offset(x: 40, y: 634)
        .accessibilityElement(children: .combine)
    }

    private var legendButton: some View {
        Button { withAnimation(.easeOut(duration: 0.2)) { model.toggleLegend() } } label: {
            Image(systemName: model.legendOn ? "questionmark.circle.fill" : "questionmark.circle").font(.system(size: fs(15))).foregroundStyle(dim)
                .frame(width: 30, height: 30).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .vGlass(15, flat: model.flat)
        .help(model.legendOn ? "Hide how to read it" : "How to read it")
        .accessibilityLabel(model.legendOn ? "Hide how to read the picture" : "Show how to read the picture")
        .hotRect("legendButton", model)
        .offset(x: model.wd - 40 - 30, y: 26)
    }

    // MARK: isolated lane

    private func focusPanel(_ f: VitalsUIModel.Focus) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 9) { Circle().fill(f.color).frame(width: 8, height: 8).shadow(color: f.color, radius: 5); Text(f.name).font(.system(size: fs(15), weight: .semibold)).foregroundStyle(ink) }
                Spacer(minLength: 8)
                Text(f.sub).font(.system(size: fs(11.5))).foregroundStyle(dim).lineLimit(1)
            }.padding(.bottom, 8)
            ForEach(f.rows) { r in
                Button { model.onSelectProcess(r.id) } label: {
                    HStack(spacing: 10) {
                        Text(r.name).font(.system(size: fs(12.5), weight: .medium)).foregroundStyle(ink).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color(red: 0.59, green: 0.75, blue: 1).opacity(0.10))
                            GeometryReader { g in Capsule().fill(f.color).frame(width: max(2, g.size.width * r.fraction)).shadow(color: f.color.opacity(0.6), radius: 4) }
                        }.frame(width: 70, height: 5)
                        VStack(alignment: .trailing, spacing: 0) {
                            Text(r.cores).foregroundStyle(Color(red: 0.81, green: 0.88, blue: 0.98))
                            Text(r.memory).foregroundStyle(Color(red: 0.50, green: 0.58, blue: 0.72))
                        }.font(.system(size: fs(10.5), weight: .medium, design: .monospaced)).frame(width: 78, alignment: .trailing)
                    }
                    .frame(height: 29).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .overlay(alignment: .top) { Rectangle().fill(Color(red: 0.63, green: 0.78, blue: 1).opacity(0.07)).frame(height: 1) }
                .accessibilityLabel("\(r.name), \(r.cores), \(r.memory)").accessibilityHint("Select in the inspector")
            }
            if f.more > 0 { Text("+ \(f.more) more processes").font(.system(size: fs(12))).foregroundStyle(Color(red: 0.50, green: 0.58, blue: 0.72)).frame(height: 29, alignment: .leading) }
        }
        .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 10)
        .frame(width: 704, alignment: .leading)
        .vGlass(16, flat: model.flat, solid: true)
        .hotRect("focus", model)
        .offset(x: 196, y: 322)
        .transition(.opacity)
    }

    private var backButton: some View {
        Button { model.onUnfocus() } label: {
            Text("\u{2190} ALL LANES").font(.system(size: fs(11), weight: .semibold, design: .monospaced)).tracking(0.7).foregroundStyle(ink).padding(.horizontal, 12).padding(.vertical, 6)
        }
        .buttonStyle(.plain)
        .vGlass(14, flat: model.flat)
        .hotRect("back", model)
        .offset(x: 40, y: 186)
        .accessibilityLabel("Back to all lanes")
    }

    // MARK: tooltip

    private func tooltip(_ t: VitalsUIModel.Tip) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) { Circle().fill(t.color).frame(width: 8, height: 8).shadow(color: t.color, radius: 5); Text(t.title).font(.system(size: fs(14), weight: .semibold)).foregroundStyle(.white) }
            Text(t.big).font(.system(size: fs(20), weight: .semibold)).tracking(-0.4).foregroundStyle(ink).padding(.top, 2)
            ForEach(t.lines, id: \.self) { Text($0).font(.system(size: fs(11.5), weight: .medium, design: .monospaced)).foregroundStyle(dim) }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .fixedSize()
        .vGlass(14, flat: model.flat)
        .modifier(VTipPlacement(x: t.x, y: t.y, bounds: model.size))
        .allowsHitTesting(false)
    }
}

private struct VTipPlacement: ViewModifier {
    let x: Double, y: Double, bounds: CGSize
    @State private var size = CGSize(width: 240, height: 110)
    func body(content: Content) -> some View {
        let px = x + 18 + size.width > bounds.width - 8 ? x - 18 - size.width : x + 18
        let py = min(max(8, y + 14), bounds.height - size.height - 8)
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .offset(x: max(8, px), y: py)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
