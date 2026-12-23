import AppKit
import SwiftUI
import LucidCore
import LucidDesign

/// Every word and number on the CPU hero is drawn here, as crisp 2D text, placed with the same projection as the Metal scene (CPUGeometry):
/// each core's load, its id, a cluster header over each cluster, and a hover card with the core's last 60 seconds. The overlay is rebuilt at the
/// sample rate (about once a second) and on hover, never per frame.

/// The last 60 seconds of every core. It is fed when the model publishes (Overview, CPU and GPU pages), so after another page was open the chart starts with a gap.
@MainActor
final class CPUCoreHistory {
    static let shared = CPUCoreHistory()
    struct Sample { var t: Double; var v: Double }
    static let window = 60.0
    private(set) var cores: [[Sample]] = []
    func push(_ loads: [Double], now: Double = ProcessInfo.processInfo.systemUptime) {
        if cores.count != loads.count { cores = [[Sample]](repeating: [], count: loads.count) }
        for (i, v) in loads.enumerated() {
            cores[i].append(Sample(t: now, v: min(1, max(0, v))))
            let cut = now - Self.window - 2
            if let first = cores[i].firstIndex(where: { $0.t >= cut }), first > 0 { cores[i].removeFirst(first) }
        }
    }
    /// Samples of one host core inside the window: seconds ago (0...60) and load.
    func series(host: Int, now: Double = ProcessInfo.processInfo.systemUptime) -> [(age: Double, v: Double)] {
        guard host >= 0, host < cores.count else { return [] }
        return cores[host].compactMap { let a = now - $0.t; return a <= Self.window ? (a, $0.v) : nil }
    }
    func reset() { cores = [] }
}

/// The loads the overlay shows, refreshed when the sampler delivers (not per frame).
@MainActor @Observable
final class CPUOverlayModel {
    var loads: [Double] = []      // host order
    var tick = 0
    @ObservationIgnored let layout: CPULayout
    init(live: Live<[Double]>, layout: CPULayout) {
        self.layout = layout
        loads = live.value
        live.subscribe(self) { m, l in m.loads = l; m.tick &+= 1 }
    }
    func load(_ core: CPULayout.Core) -> Double { core.host < loads.count ? min(1, max(0, loads[core.host])) : 0 }
    func average(cluster i: Int) -> Double {
        let cs = layout.cores.filter { $0.cluster == i }
        return cs.isEmpty ? 0 : cs.reduce(0) { $0 + load($1) } / Double(cs.count)
    }
}

/// Set by the Metal view: the labels hide while the Wow camera is zoomed or flying (they would not follow it).
@MainActor @Observable
final class CPUSceneLink { var camActive = false }

private let amber = Color(red: 1.0, green: 0.66, blue: 0.20)

struct CPUOverlay: View {
    let topology: CPUTopology
    let layout: CPULayout
    var model: CPUOverlayModel
    var hover: ChipHeroHover
    var link: CPUSceneLink
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { g in
            let (R, centre) = CPUGeometry.disc(g.size)
            let clusters = Array(topology.clusters.prefix(CPULayout.maxClusters))
            let _ = model.tick
            let hs = hover.slot
            ZStack(alignment: .topLeading) {
                ForEach(Array(layout.cores.enumerated()), id: \.offset) { k, c in
                    let r = CPUGeometry.cellRect(c, centre: centre, R: Double(R))
                    CPUCellLabel(rect: r, load: model.load(c), tag: c.tag, trace: CPUCoreHistory.shared.series(host: c.host), lifted: hs == 100 + k)
                }
                ForEach(Array(layout.clusters.enumerated()), id: \.offset) { i, cl in
                    if i < clusters.count {
                        let a = CPUGeometry.project([cl.x0, CPULayout.labelY, CPULayout.headerZ], centre: centre, R: Double(R))
                        let b = CPUGeometry.project([cl.x1, CPULayout.labelY, CPULayout.headerZ], centre: centre, R: Double(R))
                        CPUClusterHeader(name: clusters[i].name, avg: model.average(cluster: i), l2: clusters[i].l2Bytes > 0 ? "\(CPUTopology.size(clusters[i].l2Bytes)) L2" : nil, lit: hs == i, dimmed: hs != nil && hs != i && (hs ?? 0) < 100)
                            .frame(width: max(40, b.x - a.x), alignment: .leading)
                            .position(x: a.x + max(40, b.x - a.x) / 2, y: a.y)
                            .onHover { on in if on { hover.slot = i } else if hover.slot == i { hover.slot = nil } }
                            .help("\(clusters[i].name): \(clusters[i].cores) cores" + (clusters[i].l2Bytes > 0 ? " sharing \(CPUTopology.size(clusters[i].l2Bytes)) of L2 cache" : "") + ". Average load of the cluster.")
                    }
                }
                if let s = hs, s >= 100, s - 100 < layout.cores.count {
                    let c = layout.cores[s - 100]
                    let r = CPUGeometry.cellRect(c, centre: centre, R: Double(R))
                    CPUHoverCard(name: clusters.indices.contains(c.cluster) ? clusters[c.cluster].name : "Cores", tag: c.tag, load: model.load(c), trace: CPUCoreHistory.shared.series(host: c.host))
                        .position(x: min(max(105 + 4, r.midX), g.size.width - 105 - 4), y: r.minY - 6 - 35 < 4 ? r.maxY + 6 + 35 : r.minY - 6 - 35)
                }
            }
            .opacity(link.camActive ? 0 : 1)
            .animation(.easeOut(duration: 0.15), value: link.camActive)
            .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
        }
    }
}

struct CPUCellLabel: View {
    let rect: CGRect
    let load: Double
    let tag: String
    let trace: [(age: Double, v: Double)]
    let lifted: Bool
    @State private var ring = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var hot: Bool { load > CPUTier.hotAt }
    private var pct: Int { Int((load * 100).rounded()) }

    var body: some View {
        ZStack {
            Canvas { ctx, size in
                guard trace.count > 1 else { return }
                var p = Path()
                // the trace lives in the lower band of the cell; the number above it stays clear
                let inset: CGFloat = 5, top = size.height * 0.60, bottom = size.height - 6
                for (i, s) in trace.enumerated() {
                    let x = inset + (size.width - 2 * inset) * CGFloat(1 - s.age / CPUCoreHistory.window)
                    let y = bottom - (bottom - top) * CGFloat(s.v)
                    if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                }
                ctx.stroke(p, with: .color(hot ? amber.opacity(0.85) : Color.ink(0.34)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
            }
            .allowsHitTesting(false)
            RoundedRectangle(cornerRadius: 5).stroke(amber, lineWidth: 2).scaleEffect(1 + 0.16 * (1 - ring)).opacity(ring * 0.9).allowsHitTesting(false)
            Group {
                if load < 0.08 { (Text("\(pct)").font(.system(size: 13, design: .monospaced)) + Text("%").font(.system(size: 11, design: .monospaced))).foregroundStyle(.ink(0.40)) }
                else { (Text("\(pct)").font(.system(size: 16, weight: .semibold, design: .monospaced)) + Text("%").font(.system(size: 11, weight: .medium, design: .monospaced))).foregroundStyle(.ink(0.96)) }
            }.offset(y: -rect.height * 0.10)
            Text(tag).font(.system(size: 10, design: .monospaced)).foregroundStyle(.ink(0.50))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(.leading, 5).padding(.top, 3)
        }
        .frame(width: rect.width, height: rect.height)
        .position(x: rect.midX, y: rect.midY - (lifted ? 6 : 0))
        .onChange(of: hot) { _, h in
            guard h, !reduceMotion else { return }
            ring = 1
            DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.4)) { ring = 0 } }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct CPUClusterHeader: View {
    let name: String
    let avg: Double
    let l2: String?
    let lit: Bool
    let dimmed: Bool
    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(showL2: true)
            row(showL2: false)
            // narrow cluster: a smaller single row, never a two-line stack (it climbed over the board's top edge)
            HStack(alignment: .firstTextBaseline, spacing: 5) { nameT(11, tracking: 0.3); avgT(14) }
            HStack(alignment: .firstTextBaseline, spacing: 4) { nameT(10, tracking: 0); avgT(12) }
            // six or more clusters (a Mac Studio M2 Ultra: 4 + 2): the level names shortened, then only the letter
            HStack(alignment: .firstTextBaseline, spacing: 4) { nameT(10, tracking: 0, text: Self.shortName(name)); avgT(12) }
            HStack(alignment: .firstTextBaseline, spacing: 3) { nameT(9, tracking: 0, text: Self.shortName(name)); avgT(10) }
            HStack(alignment: .firstTextBaseline, spacing: 3) { nameT(9, tracking: 0, text: Self.initials(name)); avgT(10) }
        }
        .opacity(dimmed ? 0.45 : 1)
        .contentShape(Rectangle())
    }
    private var nameText: some View { nameT(12, tracking: 0.72) }
    private var avgText: some View { avgT(20) }
    /// "Performance A" -> "Perf A", "Efficiency B" -> "Eff B" (other names unchanged).
    static func shortName(_ n: String) -> String { n.replacingOccurrences(of: "Performance", with: "Perf").replacingOccurrences(of: "Efficiency", with: "Eff") }
    /// "Performance A" -> "P A", "Efficiency" -> "E".
    static func initials(_ n: String) -> String { n.split(separator: " ").map { String($0.prefix(1)) }.joined(separator: " ") }
    private func nameT(_ size: CGFloat, tracking: CGFloat, text: String? = nil) -> some View { Text((text ?? name).uppercased()).font(.system(size: size, weight: .semibold)).tracking(tracking).foregroundStyle(.ink(lit ? 0.95 : 0.75)).lineLimit(1).fixedSize() }
    private func avgT(_ size: CGFloat) -> some View { Text("\(Int((avg * 100).rounded()))%").font(.system(size: size, weight: .light, design: .monospaced)).foregroundStyle(.ink(0.92)).lineLimit(1).fixedSize() }
    private func row(showL2: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            nameText
            avgText
            Spacer(minLength: 4)
            if showL2, let l2 { Text(l2).font(.system(size: 11)).foregroundStyle(.ink(0.50)).lineLimit(1).fixedSize() }
        }
    }
}

struct CPUHoverCard: View {
    let name: String
    let tag: String
    let load: Double
    let trace: [(age: Double, v: Double)]
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("\(name) \u{00B7} core \(tag)").font(.system(size: 12, weight: .semibold)).foregroundStyle(.ink(0.92)).lineLimit(1)
            Text("\(Int((load * 100).rounded()))% now").font(.system(size: 12, design: .monospaced)).foregroundStyle(.ink(0.75))
            Canvas { ctx, size in
                var base = Path(); base.move(to: CGPoint(x: 0, y: size.height - 0.5)); base.addLine(to: CGPoint(x: size.width, y: size.height - 0.5))
                ctx.stroke(base, with: .color(Color.ink(0.15)), lineWidth: 1)
                guard trace.count > 1 else { return }
                var p = Path()
                for (i, s) in trace.enumerated() {
                    let pt = CGPoint(x: size.width * CGFloat(1 - s.age / CPUCoreHistory.window), y: size.height - 1 - (size.height - 2) * CGFloat(s.v))
                    if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                }
                ctx.stroke(p, with: .color(load > CPUTier.hotAt ? amber : Color(nsColor: Tokens.cpu)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }.frame(width: 160, height: 22)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(width: 210, height: 70, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(scheme == .dark ? Color(red: 0.05, green: 0.08, blue: 0.18).opacity(0.94) : Color.white.opacity(0.94)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.ink(0.16), lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
