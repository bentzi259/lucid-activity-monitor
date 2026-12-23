import SwiftUI
import AppKit
import LucidCore
import LucidInsight
import LucidDesign

// The top of the inspector in the glass + HUD language: header, tags (F2), what it is, why this much (F3),
// family (F4), the numbers and the 60 s charts. Everything shown here is measured or read from the KB;
// a value that is not known shows a dash with a reason on hover.

struct HeroTag: Equatable {
    enum Tone { case violet, cyan, amber, dim, ai }
    var text: String
    var tone: Tone
    var tip: String
}

struct HeroWhyRow: Equatable {
    var id: String
    var label: String
    var fraction: Double?
    var percent: String
    var detail: String
    var tone: Int            // 0 memory, 1 memory (app), 2 cpu strip, 3 energy
    var strip: Int           // > 0: draw this many cells (CPU cores)
    var tip: String
}

struct HeroMetric: Equatable {
    var value: String = PanelFmt.dash
    var tip: String? = nil
}

@MainActor @Observable
final class InspectorHeroModel {
    var key = ""
    var animated = true
    var isGroup = false
    var name = ""
    var subtitle = ""
    var detailLine = ""
    var pidText: String? = nil
    var iconPath: String? = nil
    var iconSymbol = "gearshape"
    var tags: [HeroTag] = []
    var oneLiner: String? = nil
    /// On-device AI guess for a process with no KB entry (never shown for KB entries).
    var aiLoading = false
    var aiText: String? = nil
    var aiNote: String? = nil
    var whySentence = ""
    var whyRows: [HeroWhyRow] = []
    var whyReasons: [(title: String, text: String)] = []
    var family: [FamilyNode] = []
    var mem = HeroMetric()
    var cpu = HeroMetric()
    var energy = HeroMetric()
    var gpu = HeroMetric()
    var net = HeroMetric()
    var running = HeroMetric()
    var cpuSeries: [Float] = []
    var memSeries: [Float] = []
    var cpuNow = PanelFmt.dash
    var memNow = PanelFmt.dash
    var onSelect: (String) -> Void = { _ in }
}

// MARK: palette

@MainActor private enum HUD {
    static let violet = Color(nsColor: Palette.violet)
    static let cyan = Color(nsColor: Palette.cyan)
    static let amber = Color(nsColor: Palette.amber)
    static let ai = Color(red: 1.0, green: 0.45, blue: 0.78)   // AI guess: its own colour, never the KB cyan/violet
    static func tone(_ t: HeroTag.Tone) -> Color {
        switch t { case .violet: violet; case .cyan: cyan; case .amber: amber; case .dim: Color.secondary.opacity(0.7); case .ai: ai }
    }
    static func label(_ s: String, size: CGFloat = 9.5) -> some View {
        Text(s).font(.system(size: size, weight: .semibold, design: .monospaced)).tracking(1.0).foregroundStyle(.secondary)
    }
    static let cardShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
}

private struct Card<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.04), in: HUD.cardShape)
            .glassEffect(.regular, in: HUD.cardShape)
            .overlay(HUD.cardShape.strokeBorder(Color.primary.opacity(0.07), lineWidth: 1))
    }
}

private struct HudTitle: View {
    let text: String
    var body: some View {
        HStack(spacing: 5) {
            Text("\u{25C6}").font(.system(size: 7)).foregroundStyle(HUD.violet)
            HUD.label(text)
        }
    }
}

private struct FlowLayout: Layout {
    var hSpacing: CGFloat = 6
    var vSpacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let r = arrange(proposal.width ?? 320, subviews)
        return CGSize(width: proposal.width ?? r.width, height: r.height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let r = arrange(bounds.width, subviews)
        for (i, p) in r.points.enumerated() {
            subviews[i].place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified)
        }
    }
    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], width: CGFloat, height: CGFloat) {
        var pts: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxW: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0, x + sz.width > width { x = 0; y += rowH + vSpacing; rowH = 0 }
            pts.append(CGPoint(x: x, y: y))
            x += sz.width + hSpacing
            rowH = max(rowH, sz.height)
            maxW = max(maxW, x - hSpacing)
        }
        return (pts, maxW, y + rowH)
    }
}

// MARK: view

struct InspectorHeroView: View {
    let model: InspectorHeroModel
    private var swap: Animation? { model.animated ? .easeInOut(duration: 0.22) : nil }
    private var roll: Animation? { model.animated ? .smooth(duration: 0.4) : nil }

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            SwiftUI.VStack(spacing: 12) {
                ZStack(alignment: .top) {
                    identity.id(model.key).transition(.opacity)
                }
                metrics
                charts
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
        }
        .animation(swap, value: model.key)
    }

    // header, tags, what it is, why, family: these cross-fade when the selection changes
    private var identity: some View {
        SwiftUI.VStack(spacing: 12) {
            header
            if (model.oneLiner ?? "").isEmpty == false || model.aiText != nil || model.aiLoading { whatItIs(model.oneLiner ?? "") }
            why
            if model.family.count > 1 { familyCard }
        }
    }

    private var header: some View {
        Card {
            SwiftUI.VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    icon
                    SwiftUI.VStack(alignment: .leading, spacing: 3) {
                        Text(model.name).font(.system(size: 19, weight: .semibold)).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(model.subtitle).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        if let pid = model.pidText {
                            Text(pid).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                FlowLayout { ForEach(Array(model.tags.enumerated()), id: \.offset) { chip($0.element) } }
            }
        }
    }

    @ViewBuilder private var icon: some View {
        Group {
            if let p = model.iconPath {
                Image(nsImage: NSWorkspace.shared.icon(forFile: p)).resizable().interpolation(.high)
            } else {
                Image(systemName: model.iconSymbol).font(.system(size: 22, weight: .light)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
        }
        .frame(width: 46, height: 46)
        .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
    }

    private func chip(_ t: HeroTag) -> some View {
        HStack(spacing: 6) {
            Circle().fill(HUD.tone(t.tone)).frame(width: 5, height: 5).shadow(color: HUD.tone(t.tone).opacity(0.8), radius: 3)
            Text(t.text).font(.system(size: 9.5, weight: .semibold, design: .monospaced)).tracking(0.8)
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(Color.primary.opacity(0.06), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
        .help(t.tip)
        .accessibilityElement(children: .combine)
        .accessibilityHint(t.tip)
    }

    private func whatItIs(_ line: String) -> some View {
        Card {
            SwiftUI.VStack(alignment: .leading, spacing: 8) {
                HudTitle(text: "WHAT IT IS")
                if !line.isEmpty { Text(line).font(.system(size: 14)).lineSpacing(2).fixedSize(horizontal: false, vertical: true) }
                if model.aiLoading {
                    Text("AI guess \u{00B7} on-device: thinking\u{2026}").font(.system(size: 12)).foregroundStyle(HUD.ai.opacity(0.8))
                } else if let t = model.aiText {
                    SwiftUI.VStack(alignment: .leading, spacing: 4) {
                        Text("AI GUESS \u{00B7} ON-DEVICE").font(.system(size: 9.5, weight: .semibold, design: .monospaced)).tracking(1.0).foregroundStyle(HUD.ai)
                        Text(t).font(.system(size: 13.5)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                        if let n = model.aiNote { Text(n).font(.system(size: 11.5)).foregroundStyle(.secondary) }
                    }
                    .help("Written by Apple's on-device model from facts read on this Mac. Nothing leaves this Mac. It can be wrong.")
                }
            }
        }
    }

    private var why: some View {
        Card {
            SwiftUI.VStack(alignment: .leading, spacing: 11) {
                HudTitle(text: "WHY THIS MUCH")
                if !model.whySentence.isEmpty {
                    Text(model.whySentence).font(.system(size: 12.5)).foregroundStyle(.primary.opacity(0.85)).lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                SwiftUI.VStack(spacing: 11) { ForEach(model.whyRows, id: \.id) { whyRow($0) } }
                ForEach(Array(model.whyReasons.enumerated()), id: \.offset) { _, r in
                    SwiftUI.VStack(alignment: .leading, spacing: 3) {
                        HUD.label(r.title, size: 9)
                        Text(r.text).font(.system(size: 12.5)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 2)
                }
            }
        }
    }

    private func barColor(_ tone: Int) -> LinearGradient {
        let c: Color = switch tone {
        case 0: Color(nsColor: Tokens.memory)
        case 1: HUD.violet
        case 2: Color(nsColor: Tokens.cpu)
        default: Color(nsColor: Tokens.energy)
        }
        return LinearGradient(colors: [c.opacity(0.55), c], startPoint: .leading, endPoint: .trailing)
    }

    private func whyRow(_ r: HeroWhyRow) -> some View {
        SwiftUI.VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                HUD.label(r.label, size: 9)
                Spacer(minLength: 6)
                Text(r.percent).font(.system(size: 12, weight: .medium, design: .monospaced))
                    .contentTransition(.numericText()).animation(roll, value: r.percent)
            }
            bar(r)
            Text(r.detail).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary).lineLimit(1)
                .contentTransition(.numericText()).animation(roll, value: r.detail)
        }
        .help(r.tip)
    }

    @ViewBuilder private func bar(_ r: HeroWhyRow) -> some View {
        GeometryReader { geo in
            let f = r.fraction ?? 0
            if r.strip > 0 {
                let n = r.strip, gap: CGFloat = 2
                let w = (geo.size.width - gap * CGFloat(n - 1)) / CGFloat(n)
                HStack(spacing: gap) {
                    ForEach(0..<n, id: \.self) { i in
                        let fill = min(max(f * Double(n) - Double(i), 0), 1)
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.10))
                            if fill > 0 { Capsule().fill(barColor(r.tone)).frame(width: max(w * fill, 2)) }
                        }
                        .frame(width: w)
                    }
                }
            } else {
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.10))
                    if f > 0 { Capsule().fill(barColor(r.tone)).frame(width: max(geo.size.width * f, 4)) }
                }
            }
        }
        .frame(height: 6)
        .animation(roll, value: r.fraction)
    }

    private var familyCard: some View {
        Card {
            SwiftUI.VStack(alignment: .leading, spacing: 10) {
                HudTitle(text: "FAMILY")
                SwiftUI.VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.family.enumerated()), id: \.offset) { i, n in
                        familyRow(n, first: i == 0, last: i == model.family.count - 1)
                    }
                }
                HUD.label("LAUNCHD \u{2192} PARENT \u{2192} THIS PROCESS", size: 8.5).opacity(0.6)
            }
        }
    }

    /// One step of the family: a node on a thin line, name, pid. Clicking an ancestor selects it.
    @ViewBuilder private func familyRow(_ n: FamilyNode, first: Bool, last: Bool) -> some View {
        switch n {
        case .folded(let k):
            HStack(spacing: 10) {
                Rectangle().fill(Color.primary.opacity(0.18)).frame(width: 1, height: 22).frame(width: 9)
                Text("+\(k) more in between").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary)
            }
        case .step(let s):
            let me = s.kind == .me
            Button { if !me { model.onSelect(s.id) } } label: {
                HStack(spacing: 10) {
                    ZStack {
                        Rectangle().fill(Color.primary.opacity(0.18)).frame(width: 1)
                            .padding(.top, first ? 14 : 0).padding(.bottom, last ? 14 : 0)
                        Circle().fill(me ? HUD.violet : Color.primary.opacity(0.45)).frame(width: me ? 9 : 6, height: me ? 9 : 6)
                            .shadow(color: me ? HUD.violet.opacity(0.9) : .clear, radius: 4)
                    }
                    .frame(width: 9, height: 28)
                    Text(s.name).font(.system(size: 12.5, weight: me ? .semibold : .regular)).lineLimit(1)
                        .foregroundStyle(me ? Color.primary : Color.primary.opacity(0.8))
                    Spacer(minLength: 6)
                    Text("pid \(s.pid)").font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(me ? "this process, pid \(s.pid)" : "pid \(s.pid): click to select it")
        }
    }

    // numbers
    private var metrics: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow { tile("MEMORY", model.mem, Tokens.memory); tile("CPU", model.cpu, Tokens.cpu); tile("ENERGY", model.energy, Tokens.energy) }
            GridRow { tile("GPU", model.gpu, Tokens.gpu); tile("NETWORK", model.net, Tokens.network); tile("RUNNING", model.running, nil) }
        }
    }

    private func tile(_ cap: String, _ m: HeroMetric, _ c: NSColor?) -> some View {
        SwiftUI.VStack(alignment: .leading, spacing: 4) {
            Text(m.value).font(.system(size: 19, weight: .light, design: .rounded).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.7)
                .contentTransition(.numericText()).animation(roll, value: m.value)
            HStack(spacing: 5) {
                if let c { Circle().fill(Color(nsColor: c)).frame(width: 4, height: 4) }
                HUD.label(cap, size: 8.5)
            }
        }
        .padding(.horizontal, 11).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 1))
        .help(m.tip ?? "")
    }

    private var charts: some View {
        Card {
            SwiftUI.VStack(alignment: .leading, spacing: 14) {
                chart("CPU \u{00B7} LAST 60 S", model.cpuNow, model.cpuSeries, Color(nsColor: Tokens.cpu), zero: true)
                chart("MEMORY \u{00B7} LAST 60 S", model.memNow, model.memSeries, Color(nsColor: Tokens.memory), zero: false)
            }
        }
    }

    private func chart(_ title: String, _ now: String, _ v: [Float], _ c: Color, zero: Bool) -> some View {
        SwiftUI.VStack(alignment: .leading, spacing: 6) {
            HStack {
                HUD.label(title, size: 9)
                Spacer()
                Text(now).font(.system(size: 11.5, weight: .medium, design: .monospaced)).contentTransition(.numericText())
                    .animation(roll, value: now)
            }
            Sparkline(values: v, color: c, zeroBased: zero).frame(height: 44)
        }
    }
}

private struct Sparkline: View {
    let values: [Float]
    let color: Color
    let zeroBased: Bool
    var body: some View {
        Canvas { ctx, size in
            let slots = 60
            var base = Path(); base.move(to: CGPoint(x: 0, y: size.height - 0.5)); base.addLine(to: CGPoint(x: size.width, y: size.height - 0.5))
            ctx.stroke(base, with: .color(.primary.opacity(0.12)), lineWidth: 1)
            guard values.count >= 2, let hi = values.max(), let lo = values.min() else { return }
            var top = Double(hi), bottom = 0.0
            if zeroBased { top = max(top * 1.15, 0.05) } else {
                let span = max(Double(hi - lo), Double(hi) * 0.1, 1)
                bottom = Double(lo) - span * 0.15; top = Double(lo) + span * 1.15
            }
            let h = size.height - 6, n = values.count
            func pt(_ i: Int) -> CGPoint {
                let x = size.width * CGFloat(i + slots - n) / CGFloat(slots - 1)
                let y = 3 + h - h * CGFloat((Double(values[i]) - bottom) / (top - bottom))
                return CGPoint(x: x, y: min(max(y, 3), 3 + h))
            }
            var line = Path(); line.move(to: pt(0))
            for i in 1..<n { line.addLine(to: pt(i)) }
            var area = line
            area.addLine(to: CGPoint(x: pt(n - 1).x, y: size.height)); area.addLine(to: CGPoint(x: pt(0).x, y: size.height)); area.closeSubpath()
            ctx.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.35), color.opacity(0.0)]),
                                                 startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            let l = pt(n - 1)
            ctx.fill(Path(ellipseIn: CGRect(x: l.x - 6, y: l.y - 6, width: 12, height: 12)), with: .color(color.opacity(0.25)))
            ctx.fill(Path(ellipseIn: CGRect(x: l.x - 2.5, y: l.y - 2.5, width: 5, height: 5)), with: .color(color))
        }
    }
}
