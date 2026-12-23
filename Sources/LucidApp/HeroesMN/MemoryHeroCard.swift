import AppKit
import SwiftUI
import LucidCore
import LucidDesign

@MainActor @Observable
final class MemoryHeroModel { var input: MemoryHeroInput? ; var hover = MNHeroHover() }

/// A legend pill, as on the Storage hero: glass, a dot in the category colour, the value on the right.
struct MNHeroPill: View {
    let color: Color, title: String, value: String
    var lit = false, dimmed = false, hollow = false
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(color.opacity(hollow ? 0.3 : 1)).frame(width: lit ? 11 : 9, height: lit ? 11 : 9)
            Text(title).font(.system(size: 12)).foregroundStyle(.ink(0.78)).lineLimit(1)
            Spacer(minLength: 8)
            Text(value).font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(.ink(0.92)).lineLimit(1)
        }
        .padding(.vertical, 4).padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.ink(lit ? 0.10 : 0)))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.ink(0.07)).frame(height: 1) }
        .opacity(dimmed ? 0.62 : 1)
        .contentShape(Rectangle())
    }
}

@MainActor /// Bytes with one decimal from 1 GB up ("15.6 GB", "36 GB"): the page shows memory to the tenth.
func mnHeroBytes(_ b: UInt64) -> String {
    let g = Double(b) / 1_073_741_824
    guard g >= 1 else { return Fmt.bytes(b) }
    let s = String(format: "%.1f", g)
    return (s.hasSuffix(".0") ? String(s.dropLast(2)) : s) + " GB"
}
@MainActor enum HeroTone {
    static let good = Color(nsColor: Tokens.dynamic(dark: 0x47F499, light: 0x1F7A4D))
    static let caution = Color(nsColor: Tokens.dynamic(dark: 0xE0AC4C, light: 0x8A5A00))
    static let low = Color(nsColor: Tokens.dynamic(dark: 0xFF6B6B, light: 0xB42318))
    static let swap = Color(nsColor: Tokens.dynamic(dark: 0xFF5260, light: 0xC4202F))
    static func color(_ c: MemCat) -> Color {
        Color(nsColor: [Tokens.wired, Tokens.memory, Tokens.compressed, Tokens.cached, Tokens.dynamic(dark: 0xFFFFFF, light: 0x3A3566)][c.rawValue])
    }
}

struct MemoryScene: View {
    @MainActor static var shotProvider: (@MainActor (CGSize) -> CGImage?)?
    let input: MemoryHeroInput
    let hover: MNHeroHover
    var body: some View {
        if let p = Self.shotProvider {
            GeometryReader { g in if let img = p(g.size) { Image(decorative: img, scale: 2).resizable() } }
        } else {
            MemorySceneRepresentable(input: input, hover: hover)
        }
    }
}
struct MemorySceneRepresentable: NSViewRepresentable {
    let input: MemoryHeroInput
    let hover: MNHeroHover
    func makeNSView(context: Context) -> MemoryHeroView {
        let v = MemoryHeroView(); v.onHover = { [hover] k in hover.index = k }; v.set(input, animated: false); WowCenter.shared.attach(v, hero: .memory); return v
    }
    func updateNSView(_ v: MemoryHeroView, context: Context) { v.set(input); v.setHovered(hover.index) }
}

struct MemoryHeroCard: View {
    let model: MemoryHeroModel
    let wide: Bool
    var sceneH: CGFloat = 430
    var body: some View {
        StorageFrame(label: "\u{25C6} MEMORY", trailing: model.input.map { [$0.chip, $0.total > 0 ? mnHeroBytes($0.total) + " unified memory" : ""].filter { !$0.isEmpty }.joined(separator: " \u{00B7} ") }, key: "Each block is a kind of memory: app, wired, compressed, cached and free. Its height is its share of the total. Light streams on the bus are memory traffic; red ones are swapping to the SSD.") {
            if let i = model.input { content(i) } else { HeroReading(what: "memory") }
        }
        .onAppear { WowCenter.shared.bindings[.memory] = WowBindings.memory(model: model) }
    }
    @ViewBuilder private func content(_ i: MemoryHeroInput) -> some View {
        let hov = model.hover.index.flatMap { MemCat(rawValue: $0) }
        let bytes: [UInt64] = [i.wired, i.app, i.compressed, i.cached, i.free]
        let shown = hov.map { bytes[$0.rawValue] } ?? i.used
        let parts = mnHeroBytes(shown).split(separator: " ").map(String.init)
        let centre = VStack(alignment: .leading, spacing: 0) {
            HeroBigLine {
                HeroNumber(text: parts.first ?? "0", size: 50)
                Text(hov.map { _ in parts.last ?? "" } ?? "\(parts.last ?? "") used").font(.system(size: 20, weight: .medium)).foregroundStyle(hov.map { HeroTone.color($0) } ?? Color.ink(0.7))
            }
            Text(hov?.title ?? "of \(mnHeroBytes(i.total)) unified memory").font(.system(size: 14)).foregroundStyle(.ink(0.75)).lineLimit(2).padding(.top, 2)
            if hov == nil, i.compressed > 0 { Text("\(mnHeroBytes(i.compressed)) compressed instead of swapped").font(.system(size: 11, design: .monospaced)).foregroundStyle(.ink(0.5)).padding(.top, 4) }
        }.allowsHitTesting(false)
        let scene = MemoryScene(input: i, hover: model.hover).frame(maxWidth: .infinity)
        let level: (Color, String) = i.pressure >= 4 ? (HeroTone.low, "Critical") : (i.pressure >= 2 ? (HeroTone.caution, "Warning") : (HeroTone.good, "Normal"))
        // The legend needs ~330 pt; a short window drops the lower blocks instead of drawing them over each other.
        let showStatus = sceneH >= 300, showApps = false   // the three-app list is gone: the table below has it
        let legend = VStack(alignment: .leading, spacing: 0) {
            ForEach([MemCat.app, .wired, .compressed, .cached, .free], id: \.rawValue) { c in
                MNHeroPill(color: HeroTone.color(c), title: c.title, value: mnHeroBytes(bytes[c.rawValue]), lit: hov == c, dimmed: hov != nil && hov != c, hollow: c == .free)
                    .onHover { on in if on { model.hover.index = c.rawValue } else if model.hover.index == c.rawValue { model.hover.index = nil } }
                    .help(c.tip)
                    .accessibilityElement(children: .combine)   // hover only: no button trait
            }
            if showStatus { Color.clear.frame(height: 8) }
            if showStatus { HStack(spacing: 7) {
                Circle().fill(level.0).frame(width: 8, height: 8)
                Text("Pressure: \(level.1)").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.ink(0.92))
                Spacer()
            } }
            if showStatus { HStack(spacing: 7) {
                Circle().fill(i.swapUsedMiB < 1024 ? Color.ink(0.35) : HeroTone.swap).frame(width: 8, height: 8)
                Text(i.swapUsedMiB < 1 ? "No swap in use" : "\(Fmt.mib(i.swapUsedMiB)) swapped to the SSD").font(.system(size: 12.5)).foregroundStyle(.ink(0.7))
                Spacer()
            } }
            if showApps, !i.topApps.isEmpty {
                Divider().overlay(Color.ink(0.08))
                ForEach(i.topApps) { a in
                    HStack(spacing: 8) {
                        StorageAppIcon(path: a.path).frame(width: 16, height: 16)
                        Text(a.name).font(.system(size: 12)).foregroundStyle(.ink(0.7)).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(mnHeroBytes(a.bytes)).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.ink(0.6))
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
        HeroBody(wide: wide, sceneHeight: sceneH, spark: HeroSparks.memory, summary: "Memory: \(mnHeroBytes(i.used)) used of \(mnHeroBytes(i.total)). Apps \(mnHeroBytes(i.app)), wired \(mnHeroBytes(i.wired)), compressed \(mnHeroBytes(i.compressed)), cached \(mnHeroBytes(i.cached)), free \(mnHeroBytes(i.free)). Pressure \(level.1).") { centre } scene: { scene } legend: { if wide { legend } }   // narrow: the legend is left out, the table below says the same
    }
}

/// The hero as the Memory page hosts it: feeds from each snapshot (every 2 s while the page is shown).
@MainActor
final class MemoryHeroPane: NSObject, TableHero {
    var fillsPage: Bool { true }
    func layout(wide: Bool, sceneHeight: CGFloat) -> CGFloat { 0 }
    let model = MemoryHeroModel()
    private var prev: (VMCounters, UInt64)?
    private var lastRates = (bus: 0.0, swap: 0.0), rated = false
    lazy var view: NSView = {
        let v = NSHostingView(rootView: MemoryHeroPaneRoot(model: model)); v.sizingOptions = []; return v
    }()
    var height: CGFloat { (view.bounds.width >= 700 ? 430 : 340) + 74 }
    func update(_ snap: Snapshot) {
        var i = MemoryHeroInput(snap.memory)
        let c = VMReader.counters()
        if let p = prev, let r = MemoryHeroMap.rates(p.0, c, dt: Double(snap.timestampNs &- p.1) / 1e9) { lastRates = r; rated = true } else if prev != nil { rated = false }
        prev = (c, snap.timestampNs)
        i.busRate = lastRates.bus; i.swapRate = lastRates.swap; i.rated = rated; i.chip = VMReader.chip
        i.topApps = snap.groups.compactMap { g in g.footprint.map { MemoryTopApp(id: g.id, name: g.name, bytes: $0, path: g.bundlePath) } }.sorted { $0.bytes > $1.bytes }.prefix(3).map { $0 }
        if model.input != i { model.input = i }
    }
}
struct MemoryHeroPaneRoot: View {
    let model: MemoryHeroModel
    var body: some View { GeometryReader { g in let w = g.size.width >= HeroMetrics.wideMin; MemoryHeroCard(model: model, wide: w, sceneH: HeroMetrics.fillBody(wide: w, hostHeight: g.size.height)).frame(width: g.size.width) } }
}

enum MNHeroes {
    /// The Memory and Network pages' hero; nil elsewhere (and when LUCID_HERO=off, the measurement switch).
    @MainActor static func pane(_ kind: ViewKind) -> TableHero? {
        if ProcessInfo.processInfo.environment["LUCID_HERO"] == "off" { return nil }
        return kind == .memory ? MemoryHeroPane() : kind == .network ? NetworkHeroPane() : nil
    }
}
