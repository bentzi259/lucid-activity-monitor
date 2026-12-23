import AppKit
import SwiftUI
import LucidCore
import LucidDesign

@MainActor @Observable final class APCityModel { var apps: [APApp]?; var hover: Int?; var processes = 0 }
@MainActor @Observable final class APRootModel { var input: APRootInput?; var hover: Int? }

private func apColor(_ c: SIMD3<Float>) -> Color { Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z)) }
private let apMono = Font.system(size: 12, design: .monospaced)

// MARK: - Apps: the glass city

struct APCityScene: View {
    @MainActor static var shotProvider: (@MainActor (CGSize) -> CGImage?)?
    let model: APCityModel
    let apps: [APApp]
    var onPick: ((String) -> Void)?
    var body: some View {
        if let p = Self.shotProvider { GeometryReader { g in if let img = p(g.size) { Image(decorative: img, scale: 2).resizable() } } }
        else { APCityRep(model: model, apps: apps, onPick: onPick) }
    }
}
struct APCityRep: NSViewRepresentable {
    let model: APCityModel
    let apps: [APApp]
    var onPick: ((String) -> Void)?
    func makeNSView(context: Context) -> APCityView {
        let v = APCityView(); v.onHover = { [model] k in model.hover = k }; v.onPick = onPick; v.set(apps, animated: false); WowCenter.shared.attach(v, hero: .apps); return v
    }
    func updateNSView(_ v: APCityView, context: Context) { v.onPick = onPick; if v.towers.map(\.app) != Array(apps.prefix(APCityMap.maxTowers)) { v.set(apps) }; v.setHovered(model.hover) }
}

struct APCityCard: View {
    let model: APCityModel
    let wide: Bool
    var sceneH: CGFloat = 430
    var onPick: ((String) -> Void)?
    var body: some View {
        StorageFrame(label: "\u{25C6} APPS", trailing: model.apps.map { _ in HeroHW.chip }, key: "A tower is an app: its footprint is its memory, its height is the CPU it uses, and the small cubes around it are its helper processes.") {
            if let a = model.apps { content(a) } else { HeroReading(what: "apps") }
        }
        .onAppear { WowCenter.shared.bindings[.apps] = WowBindings.city(model: model) }
    }
    @ViewBuilder private func content(_ apps: [APApp]) -> some View {
        let hov = model.hover.flatMap { $0 < apps.count ? apps[$0] : nil }
        let top = Array(apps.prefix(4)), rest = apps.count - top.count
        let restMem = apps.dropFirst(4).reduce(UInt64(0)) { $0 + $1.mem }
        let centre = VStack(alignment: .leading, spacing: 0) {
            HeroBigLine {
                Text(hov.map { mnHeroBytes($0.mem).split(separator: " ").first.map(String.init) ?? "" } ?? "\(apps.count)").font(.system(size: 50, weight: .light)).foregroundStyle(.ink(0.96)).monospacedDigit()
                Text(hov.map { "\(mnHeroBytes($0.mem).split(separator: " ").last ?? "") \u{00B7} \($0.name)" } ?? "apps").font(.system(size: 20, weight: .medium)).foregroundStyle(hov.map { _ in apColor(APCityMap.tint(rank: model.hover ?? 0)) } ?? Color.ink(0.7)).lineLimit(1)
            }
            Text(hov.map { String(format: "%.2f cores \u{00B7} %d processes", $0.cores, $0.procs) } ?? "\(model.processes) processes in total").font(.system(size: 14)).foregroundStyle(.ink(0.75)).lineLimit(2).padding(.top, 2)
        }.allowsHitTesting(false)
        let scene = APCityScene(model: model, apps: apps, onPick: onPick).frame(maxWidth: .infinity)
        let legend = VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(top.enumerated()), id: \.element.id) { i, a in
                MNHeroPill(color: apColor(APCityMap.tint(rank: i)), title: a.name, value: mnHeroBytes(a.mem), lit: model.hover == i, dimmed: model.hover != nil && model.hover != i)
                    .onHover { on in if on { model.hover = i } else if model.hover == i { model.hover = nil } }
                    .onTapGesture { onPick?(a.id) }
                    .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
            }
            if rest > 0 { MNHeroPill(color: apColor(APCityMap.pale), title: "\(rest) other apps", value: mnHeroBytes(restMem), hollow: true) }
            if let t = apps.first {
                Color.clear.frame(height: 8)
                HStack(spacing: 7) { Circle().fill(HeroTone.good).frame(width: 8, height: 8); Text("Spotlight on \(t.name)").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.ink(0.92)).lineLimit(1); Spacer() }
                Text("Biggest memory footprint. \(t.helperMem.count) helper\(t.helperMem.count == 1 ? "" : "s") orbit it.").font(.system(size: 12)).foregroundStyle(.ink(0.55))
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
        HeroBody(wide: wide, sceneHeight: sceneH, spark: nil, summary: "Apps: \(apps.count) apps, \(model.processes) processes. Biggest by memory: " + top.map { "\($0.name) \(mnHeroBytes($0.mem))" }.joined(separator: ", ")) { centre } scene: { scene } legend: { if wide { legend } }
    }
}

// MARK: - Processes: the root system

struct APRootScene: View {
    @MainActor static var shotProvider: (@MainActor (CGSize) -> CGImage?)?
    let model: APRootModel
    let input: APRootInput
    var onPick: ((String) -> Void)?
    var body: some View {
        if let p = Self.shotProvider { GeometryReader { g in if let img = p(g.size) { Image(decorative: img, scale: 2).resizable() } } }
        else { APRootRep(model: model, input: input, onPick: onPick) }
    }
}
struct APRootRep: NSViewRepresentable {
    let model: APRootModel
    let input: APRootInput
    var onPick: ((String) -> Void)?
    func makeNSView(context: Context) -> APRootView {
        let v = APRootView(); v.onHover = { [model] k in model.hover = k }; v.onPick = onPick; v.set(input, animated: false); WowCenter.shared.attach(v, hero: .processes); return v
    }
    func updateNSView(_ v: APRootView, context: Context) { v.onPick = onPick; if v.input.procs.map(\.id) != input.procs.map(\.id) || !input.born.isEmpty || !input.exited.isEmpty { v.set(input) }; v.setHovered(model.hover) }
}

struct APRootCard: View {
    let model: APRootModel
    let wide: Bool
    var sceneH: CGFloat = 430
    var onPick: ((String) -> Void)?
    var body: some View {
        StorageFrame(label: "\u{25C6} PROCESSES", trailing: model.input.map { _ in HeroHW.chip }, key: "Branches run from parent to child process. Needle height is CPU, glow is memory. A green needle is a process that just started, a red one has just exited.") {
            if let i = model.input { content(i) } else { HeroReading(what: "processes") }
        }
        .onAppear { WowCenter.shared.bindings[.processes] = WowBindings.root(model: model) }
    }
    @ViewBuilder private func content(_ i: APRootInput) -> some View {
        let dom = APRootMap.classify(i.procs), c = APRootMap.counts(dom)
        let hov = model.hover.flatMap(APDomain.init(rawValue:))
        let centre = VStack(alignment: .leading, spacing: 0) {
            HeroBigLine {
                Text("\(hov.map { c[$0.rawValue] } ?? i.procs.count)").font(.system(size: 50, weight: .light)).foregroundStyle(.ink(0.96)).monospacedDigit()
                Text(hov.map { $0.title.lowercased() } ?? "processes").font(.system(size: 20, weight: .medium)).foregroundStyle(hov.map { apColor($0.tint) } ?? Color.ink(0.7)).lineLimit(1)
            }
            Text("in \(i.apps) apps").font(.system(size: 14)).foregroundStyle(.ink(0.75)).lineLimit(2).padding(.top, 2)
        }.allowsHitTesting(false)
        let scene = APRootScene(model: model, input: i, onPick: onPick).frame(maxWidth: .infinity)
        let legend = VStack(alignment: .leading, spacing: 0) {
            ForEach(APDomain.allCases, id: \.rawValue) { d in
                MNHeroPill(color: apColor(d.tint), title: d.title, value: "\(c[d.rawValue])", lit: model.hover == d.rawValue, dimmed: model.hover != nil && model.hover != d.rawValue)
                    .onHover { on in if on { model.hover = d.rawValue } else if model.hover == d.rawValue { model.hover = nil } }
            }
            MNHeroPill(color: .white, title: "kernel_task \u{00B7} launchd", value: "2", hollow: true)
            Color.clear.frame(height: 8)
            HStack(spacing: 7) { Circle().fill(HeroTone.good).frame(width: 8, height: 8); Text("\(i.born.count) spawning \u{00B7} \(i.exited.count) exiting").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.ink(0.92)); Spacer() }
            Text("New processes grow in; exiting ones fade red.").font(.system(size: 12)).foregroundStyle(.ink(0.55))
        }.frame(maxWidth: .infinity, alignment: .leading)
        HeroBody(wide: wide, sceneHeight: sceneH, spark: nil, summary: "Processes: \(i.procs.count) running in \(i.apps) apps. " + APDomain.allCases.map { "\($0.title) \(c[$0.rawValue])" }.joined(separator: ", ")) { centre } scene: { scene } legend: { if wide { legend } }
    }
}

// MARK: - the panes the tables host

@MainActor
class APPane: NSObject, TableHero {
    var fillsPage: Bool { true }
    var pick: ((String) -> Void)?
    var view: NSView { NSView() }
    func update(_ snap: Snapshot) {}
    func layout(wide: Bool, sceneHeight: CGFloat) -> CGFloat { 0 }
    func setPick(_ f: @escaping (String) -> Void) { pick = f }
}

@MainActor
final class APCityPane: APPane {
    let model = APCityModel()
    private lazy var host: NSView = { let v = NSHostingView(rootView: APCityPaneRoot(model: model, pane: self)); v.sizingOptions = []; return v }()
    override var view: NSView { host }
    override func update(_ snap: Snapshot) {
        let a = APCityMap.apps(snap.groups)
        if model.apps != a { model.apps = a }
        if model.processes != snap.processCount { model.processes = snap.processCount }
    }
}
struct APCityPaneRoot: View {
    let model: APCityModel
    let pane: APPane
    var body: some View { GeometryReader { g in let w = g.size.width >= HeroMetrics.wideMin; APCityCard(model: model, wide: w, sceneH: HeroMetrics.fillBody(wide: w, hostHeight: g.size.height), onPick: { pane.pick?($0) }).frame(width: g.size.width) } }
}

@MainActor
final class APRootPane: APPane {
    let model = APRootModel()
    private var prev: Set<String>?
    private lazy var host: NSView = { let v = NSHostingView(rootView: APRootPaneRoot(model: model, pane: self)); v.sizingOptions = []; return v }()
    override var view: NSView { host }
    override func update(_ snap: Snapshot) {
        let ps = APRootMap.procs(snap), ids = Set(ps.map(\.id))
        let d = APRootMap.delta(prev: prev, now: ids); prev = ids
        model.input = APRootInput(procs: ps, born: d.born, exited: d.exited, apps: snap.appCount)
    }
}
struct APRootPaneRoot: View {
    let model: APRootModel
    let pane: APPane
    var body: some View { GeometryReader { g in let w = g.size.width >= HeroMetrics.wideMin; APRootCard(model: model, wide: w, sceneH: HeroMetrics.fillBody(wide: w, hostHeight: g.size.height), onPick: { pane.pick?($0) }).frame(width: g.size.width) } }
}

enum APHeroes {
    /// The Apps and Processes pages' hero; nil elsewhere (and when LUCID_HERO=off, the measurement switch).
    @MainActor static func pane(_ kind: ViewKind) -> TableHero? {
        if ProcessInfo.processInfo.environment["LUCID_HERO"] == "off" { return nil }
        return kind == .apps ? APCityPane() : kind == .processes ? APRootPane() : nil
    }
}
