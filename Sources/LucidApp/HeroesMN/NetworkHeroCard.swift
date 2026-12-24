import AppKit
import SwiftUI
import LucidCore
import LucidDesign

@MainActor @Observable
final class NetworkHeroModel { var input: NetworkHeroInput?; var hover = MNHeroHover() }

struct NetworkScene: View {
    @MainActor static var shotProvider: (@MainActor (CGSize) -> CGImage?)?
    let input: NetworkHeroInput
    let hover: MNHeroHover
    var body: some View {
        if let p = Self.shotProvider {
            GeometryReader { g in if let img = p(g.size) { Image(decorative: img, scale: 2).resizable() } }
        } else {
            NetworkSceneRepresentable(input: input, hover: hover)
        }
    }
}
struct NetworkSceneRepresentable: NSViewRepresentable {
    let input: NetworkHeroInput
    let hover: MNHeroHover
    func makeNSView(context: Context) -> NetworkHeroView {
        let v = NetworkHeroView(); v.set(input, animated: false); WowCenter.shared.attach(v, hero: .network); return v
    }
    func updateNSView(_ v: NetworkHeroView, context: Context) { v.set(input); v.setHovered(hover.index) }
}

@MainActor enum NetTone {
    static func slot(_ i: Int) -> Color {
        Color(nsColor: [Tokens.cpu, Tokens.network, Tokens.gpu, Tokens.energy, Tokens.dynamic(dark: 0xB4B8C8, light: 0x6A6F85)][i])
    }
}

struct NetworkHeroCard: View {
    let model: NetworkHeroModel
    let wide: Bool
    var sceneH: CGFloat = 430
    var body: some View {
        StorageFrame(label: "\u{25C6} NETWORK", trailing: model.input.flatMap { Self.trailing($0.link) }) {
            if let i = model.input { content(i) } else { HeroReading(what: "the network") }
        }
        .onAppear { WowCenter.shared.bindings[.network] = WowBindings.network(model: model); SpeedTestController.shared.pageDidOpen() }
    }
    static func trailing(_ l: NetworkLink) -> String? { l.kind == .wifi ? "Wi-Fi \u{00B7} \(l.iface)" : l.kind == .wired ? "\(l.name) \u{00B7} \(l.iface)" : nil }

    @ViewBuilder private func content(_ i: NetworkHeroInput) -> some View {
        let l = i.link
        let hs = model.hover.index
        let rows: [(slot: Int, name: String, rate: Double, path: String?)] = i.apps.enumerated().map { ($0.offset, $0.element.name, $0.element.down + $0.element.up, $0.element.path) }
            + ((i.elseDown + i.elseUp) > 0 ? [(NetworkHeroMap.elseSlot, "Everything else", i.elseDown + i.elseUp, nil)] : [])
        let down = Fmt.rate(i.down ?? 0).split(separator: " ").map(String.init)
        let text = VStack(alignment: .leading, spacing: 0) {
            if l.kind == .none {
                Text("Not connected").font(.system(size: wide ? 46 : 38, weight: .light)).foregroundStyle(.ink(0.9))
                Text("No default route: this Mac has no network path out.").font(.system(size: 14)).foregroundStyle(.ink(0.75)).lineLimit(2).padding(.top, 2)
            } else {
                HeroBigLine {
                    HeroNumber(text: i.down == nil ? "\u{2014}" : (down.first ?? "0"), size: 50)
                    Text("\(down.count > 1 ? down[1] : "B/s") down").font(.system(size: 20, weight: .medium)).foregroundStyle(.ink(0.85))
                }
                Text(l.kind == .wifi ? NetworkText.wifiLine(l) : [l.name, l.linkMbps.map { NetworkText.linkSpeed($0) + " link" }].compactMap { $0 }.joined(separator: " \u{00B7} "))
                    .font(.system(size: 14)).foregroundStyle(.ink(0.75)).lineLimit(2).lineLimit(2).padding(.top, 2)
                Text(Self.upLine(i)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.ink(0.5)).padding(.top, 4)
            }
        }.allowsHitTesting(false)
        // wide: the speed block floats at the scene's bottom right (the left column is full once the 60 s trend shows); narrow: it goes beside the text
        let centre = HStack(alignment: .top, spacing: 16) {
            text
            if !wide && l.kind != .none { Spacer(minLength: 0); SpeedCard(model: SpeedTestController.shared, compact: true).frame(width: 250) }
        }
        let scene = NetworkScene(input: i, hover: model.hover).frame(maxWidth: .infinity)
        let legend = VStack(alignment: .leading, spacing: 0) {
            ForEach(rows, id: \.slot) { r in
                MNHeroPill(color: NetTone.slot(r.slot), title: r.name, value: Fmt.rate(r.rate), lit: hs == r.slot, dimmed: hs != nil && hs != r.slot)
                    .onHover { on in if on { model.hover.index = r.slot } else if model.hover.index == r.slot { model.hover.index = nil } }
            }
            if rows.isEmpty { Text(l.kind == .none ? "" : "No app is using the network right now.").font(.system(size: 12.5)).foregroundStyle(.ink(0.5)) }
            if l.kind == .wifi, let r = l.rssi {
                Color.clear.frame(height: 8)
                HStack(spacing: 7) {
                    Circle().fill(r >= -65 ? HeroTone.good : (r >= -75 ? HeroTone.caution : HeroTone.low)).frame(width: 8, height: 8)
                    Text("Signal: \(NetworkText.signalWord(rssi: r))").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.ink(0.92))
                    Spacer()
                }
                Text(Self.signalLine(l)).font(.system(size: 12)).foregroundStyle(.ink(0.62)).fixedSize(horizontal: false, vertical: true)
            } else if l.kind == .wired {
                Color.clear.frame(height: 8)
                HStack(spacing: 7) { Circle().fill(HeroTone.good).frame(width: 8, height: 8); Text("Wired link").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.ink(0.92)); Spacer() }
            }
                    }.frame(maxWidth: .infinity, alignment: .leading)
        HeroBody(wide: wide, sceneHeight: sceneH, spark: HeroSparks.network, summary: l.kind == .none ? "Network: not connected." : "Network: \(l.kind == .wifi ? "Wi-Fi" : "wired"), \(Fmt.rate(i.down ?? 0)) down, \(Fmt.rate(i.up ?? 0)) up. " + rows.prefix(4).map { "\($0.name) \(Fmt.rate($0.rate))" }.joined(separator: ", ")) { centre } scene: { scene } legend: { if wide { legend } }
        .overlay(alignment: .bottomTrailing) {
            if wide && l.kind != .none {
                SpeedCard(model: SpeedTestController.shared).padding(10).frame(width: 262)
                    .background(RoundedRectangle(cornerRadius: 10).fill(.ultraThinMaterial))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.ink(0.10), lineWidth: 1))
            }
        }   // narrow: the legend is left out, the table below says the same
    }
    static func upLine(_ i: NetworkHeroInput) -> String {
        // the link rate and the signal are written on the picture (the beam and the laptop), not repeated here
        let p = ["\u{25B2} " + (i.up.map { Fmt.rate($0) } ?? "\u{2014}") + " up"]
        return p.joined(separator: " \u{00B7} ")
    }
    static func signalLine(_ l: NetworkLink) -> String {
        guard let r = l.rssi else { return "" }
        if let n = l.noise { return "\(NetworkText.dbm(r)) signal over \(NetworkText.dbm(n)) noise (\(r - n) dB apart)." }
        return "\(NetworkText.dbm(r)) signal."
    }
}

@MainActor
final class NetworkHeroPane: NSObject, TableHero {
    var fillsPage: Bool { true }
    func layout(wide: Bool, sceneHeight: CGFloat) -> CGFloat { 0 }
    let model = NetworkHeroModel()
    lazy var view: NSView = { let v = NSHostingView(rootView: NetworkHeroPaneRoot(model: model)); v.sizingOptions = []; return v }()
    /// The link (CoreWLAN + SystemConfiguration calls, ~10 ms on the main thread) changes rarely: read it at most every 6 s, not every tick.
    private var link = NetworkLink(), linkAt = -Double.infinity
    func update(_ snap: Snapshot) {
        var i = NetworkHeroInput()
        let now = ProcessInfo.processInfo.systemUptime
        if now - linkAt >= 6 { link = NetworkLinkReader.read(); linkAt = now }
        i.link = link
        let anyIn = snap.groups.contains { $0.netInBytesPerSec != nil }, anyOut = snap.groups.contains { $0.netOutBytesPerSec != nil }
        i.down = anyIn ? snap.groups.reduce(0) { $0 + ($1.netInBytesPerSec ?? 0) } : nil
        i.up = anyOut ? snap.groups.reduce(0) { $0 + ($1.netOutBytesPerSec ?? 0) } : nil
        let s = NetworkHeroMap.split(snap.groups.map { ($0.id, $0.name, $0.netInBytesPerSec, $0.netOutBytesPerSec, $0.bundlePath) })
        i.apps = s.apps; i.elseDown = s.elseDown; i.elseUp = s.elseUp
        if model.input != i { model.input = i }
    }
}
struct NetworkHeroPaneRoot: View {
    let model: NetworkHeroModel
    var body: some View { GeometryReader { g in let w = g.size.width >= HeroMetrics.wideMin; NetworkHeroCard(model: model, wide: w, sceneH: HeroMetrics.fillBody(wide: w, hostHeight: g.size.height)).frame(width: g.size.width) } }
}
