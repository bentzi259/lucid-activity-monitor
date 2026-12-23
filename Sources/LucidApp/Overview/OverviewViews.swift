import AppKit
import SwiftUI
import LucidCore
import LucidCosmos
import LucidInstruments
import LucidVitals
import LucidDesign
import LucidInsight
import LucidPanels

// Glass bento Overview. Follows the app appearance: dark = deep graphite/indigo field, light = lilac/indigo-white.

private struct OVAnimatesKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues { var ovAnimates: Bool { get { self[OVAnimatesKey.self] } set { self[OVAnimatesKey.self] = newValue } } }

@MainActor enum C {
    static let cpu = Color(nsColor: Tokens.cpu)
    static let mem = Color(nsColor: Tokens.memory)
    static let energy = Color(nsColor: Tokens.energy)
    static let gpu = Color(nsColor: Tokens.gpu)
    static let disk = Color(nsColor: Tokens.disk)
    static let net = Color(nsColor: Tokens.network)
    static let good = Color(nsColor: PanelTokens.good)
    static let caution = Color(nsColor: PanelTokens.caution)
    static let bad = Color(nsColor: PanelTokens.bad)
    static let dim = Color.ink(0.55)
}

/// Where the page's one PictureCard goes: each layout leaves a placeholder of the right size and reports its frame here.
private struct PictureSlotKey: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) { value = value ?? nextValue() }
}

/// The three layouts of the Overview. The class only changes past a 50 pt dead band (1150 up / 1100 down, 700 / 660), so a
/// window dragged along a breakpoint does not flip layouts back and forth.
enum OVLayoutClass: Equatable {
    case wide, narrow, single
    static func next(width w: CGFloat, current: OVLayoutClass?) -> OVLayoutClass {
        switch current {
        case .wide?: if w >= 1100 { return .wide }
        case .narrow?: if w >= 660 && w < 1150 { return .narrow }
        case .single?: if w < 700 { return .single }
        default: break
        }
        return w >= 1150 ? .wide : (w >= 700 ? .narrow : .single)
    }
}

struct OverviewPage: View {
    let model: OverviewModel
    @State private var layoutClass: OVLayoutClass = .wide
    @State private var classKnown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion


    var body: some View {
        let _ = OVCount.hit("OverviewPage")
        GeometryReader { geo in
            ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                let w = geo.size.width
                VStack(spacing: 14) {
                    StatusBanner(model: model)
                    switch layoutClass {
                    case .wide: wideLayout(width: w)
                    case .narrow: narrowLayout(width: w)
                    case .single: singleLayout(width: w)
                    }
                }
                .padding(.horizontal, HeroMetrics.pageInset).padding(.top, 14).padding(.bottom, 26)
                .frame(width: geo.size.width)
                .coordinateSpace(name: "ovContent")
                // One PictureCard for all layouts: its Metal view keeps its identity (no rebuild, no black frame) while the
                // placeholder in the layout moves; the card follows it.
                .overlayPreferenceValue(PictureSlotKey.self) { slot in
                    if let r = slot {
                        PictureCard(model: model).id("picture")
                            .frame(width: r.width, height: r.height)
                            .position(x: r.midX, y: r.midY)
                            .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: r)
                    }
                }
            }
            .onChange(of: geo.size.width, initial: true) { _, w in
                let n = OVLayoutClass.next(width: w, current: classKnown ? layoutClass : nil)
                if n != layoutClass || !classKnown {
                    classKnown = true
                    if reduceMotion { layoutClass = n } else { withAnimation(.smooth(duration: 0.28)) { layoutClass = n } }
                }
            }
            .task {
                // Test hook: LUCID_OV_ANCHOR=<id> scrolls the page to a card for shots.
                if let a = ProcessInfo.processInfo.environment["LUCID_OV_ANCHOR"] {
                    try? await Task.sleep(for: .seconds(5))
                    proxy.scrollTo(a, anchor: .top)
                }
            }
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
        .background(alignment: .center) { PageBackdrop() }
        .environment(\.ovAnimates, model.animates)
    }

    static let hud = OVTextStyle(size: 10.5, weight: .medium, mono: true, alpha: 0.55, tracking: 1.3)

    /// The picture is composed for 16:9 to 16:10: its card takes that shape from the column width, clamped so it is never a
    /// sliver or taller than the screen. The cards beside and below keep their own heights.
    static func pictureHeight(forWidth w: CGFloat, min lo: CGFloat, max hi: CGFloat) -> CGFloat { Swift.min(hi, Swift.max(lo, (w / 1.6).rounded())) }

    private func singleLayout(width: CGFloat) -> some View {
        VStack(spacing: 14) {
            pictureSlot(Self.pictureHeight(forWidth: width - 44, min: 240, max: 440))
            CPUCard(model: model).id("cpu")
            MemoryCard(model: model)
            GPUCard(model: model).id("gpu")
            StorageCard(model: StorageModel.shared).id("storage")
            PowerCard(model: model).id("power")
            if model.hasFans { CoolingCard(model: model).id("cooling") }
            ChargingSlot()
            NetDiskCard(model: model)
            UsingMostCard(model: model).id("using")
            EventsCard(model: model)
        }
    }

    private func narrowLayout(width: CGFloat) -> some View {
        VStack(spacing: 14) {
            pictureSlot(Self.pictureHeight(forWidth: width - 44, min: 380, max: 640))
            pair(CPUCard(model: model), MemoryCard(model: model)).id("cpu")
            pair(GPUCard(model: model), PowerCard(model: model)).id("gpu")
            pair(StorageCard(model: StorageModel.shared), NetDiskCard(model: model)).id("storage")
            if model.hasFans { CoolingCard(model: model).id("cooling") }
            ChargingSlot()
            pair(UsingMostCard(model: model), EventsCard(model: model)).id("using")
        }
    }

    private func wideLayout(width: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 14) {
                pictureSlot(Self.pictureHeight(forWidth: width - 44 - 372 - 14, min: 430, max: 720))
                pair(UsingMostCard(model: model), EventsCard(model: model))
            }.frame(maxWidth: .infinity)
            VStack(spacing: 14) {
                CPUCard(model: model)
                MemoryCard(model: model)
                GPUCard(model: model).id("gpu")
                StorageCard(model: StorageModel.shared).id("storage")
                PowerCard(model: model).id("power")
                if model.hasFans { CoolingCard(model: model).id("cooling") }
                NetDiskCard(model: model)
                ChargingSlot()
            }.frame(width: 372)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func pictureSlot(_ h: CGFloat) -> some View {
        Color.clear.frame(height: h)
            .background(GeometryReader { g in Color.clear.preference(key: PictureSlotKey.self, value: g.frame(in: .named("ovContent"))) })
    }

    private func pair<A: View, B: View>(_ a: A, _ b: B) -> some View {
        HStack(alignment: .top, spacing: 14) { a; b }.fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - building blocks

private extension View {
    /// Liquid glass plus a faint specular rim (see LucidGlassCard): solid under Reduce Transparency, outlined under Increase Contrast.
    @ViewBuilder func glassCard(_ r: CGFloat, tint: Color? = nil) -> some View {
        // Measurement hook: LUCID_OV_NOGLASS=1 swaps Liquid Glass for a flat fill (cost attribution only).
        self.lucidGlassCard(r, tint: tint, flat: OVDiag.noGlass || OVDiag.flatShots)
    }
}

/// Measurement hooks for cost attribution (read once).
enum OVDiag {
    static let env = ProcessInfo.processInfo.environment
    static let noGlass = env["LUCID_OV_NOGLASS"] == "1"
    /// Offscreen shots (ImageRenderer cannot draw Liquid Glass): flat cards.
    @MainActor static var flatShots = false { didSet { CosmosPanelView.stillsWhenIdle = flatShots; InstrumentsPanelView.stillsWhenIdle = flatShots; VitalsPanelView.stillsWhenIdle = flatShots } }
    static let noCloud = env["LUCID_OV_NOCLOUD"] == "1"
    // Measurement hooks: LUCID_OV_NOPIC=1 shows a plain fill instead of the picture; LUCID_OV_NOSWITCH=1 hides the picture pill.
    static let noPicture = env["LUCID_OV_NOPIC"] == "1"
    static let noSwitch = env["LUCID_OV_NOSWITCH"] == "1"
    static let frozen = env["LUCID_OV_STATIC"] == "1"
}

struct HUDLabel: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text).font(.system(size: 10.5, weight: .medium, design: .monospaced)).tracking(1.3).foregroundStyle(C.dim).lineLimit(1)
    }
}

// Text styles for the live (Core Animation) numbers: same fonts, sizes, weights and colours as the SwiftUI Text they replace.
enum T {
    static let rowName = OVTextStyle(size: 12.5, alpha: 0.92)
    static let pct = OVTextStyle(size: 14, weight: .semibold, alpha: 0.85)
    static let mono12 = OVTextStyle(size: 12, mono: true, alpha: 0.55, align: .right)
    static let mono12L = OVTextStyle(size: 12, mono: true, alpha: 0.55)
    static let legend = OVTextStyle(size: 11, mono: true, alpha: 0.85)
    static let chip = OVTextStyle(size: 14, mono: true, alpha: 0.92)
    static let rate = OVTextStyle(size: 13, weight: .medium, mono: true, alpha: 0.95, align: .right)
    static let side12 = OVTextStyle(size: 12, alpha: 0.55, align: .right)
    static let side12L = OVTextStyle(size: 12, alpha: 0.55)
    static let rowDetail = OVTextStyle(size: 10.5, alpha: 0.5)
    static let evDetail = OVTextStyle(size: 11.5, alpha: 0.55)
    static let evTime = OVTextStyle(size: 11, mono: true, alpha: 0.55, align: .right)
    static let cloudHUD = OVTextStyle(size: 10.5, weight: .medium, mono: true, alpha: 0.55, tracking: 1.3)
}

/// Fixed heights of the lists: a card whose height depends on how many rows are shown makes the glass and the
/// neighbours (and the cloud, which takes the height of the column) re-layout on every change.
enum Layout {
    static let cpuRows: CGFloat = 3 * 20 + 2 * 7
    static let usingRow: CGFloat = 42
    static let usingRows: CGFloat = 6 * usingRow + 5 * 4
    static let eventRow: CGFloat = 24
    static let eventRows: CGFloat = 8 * eventRow + 7 * 2
}

struct Card<Content: View>: View {
    let label: String
    var trailing: String? = nil
    var help: String? = nil
    @ViewBuilder var content: Content
    var body: some View {
        let _ = OVCount.hit("Card")
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HUDLabel(label)
                Spacer(minLength: 6)
                if let t = trailing { Text(t).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(C.dim).lineLimit(1) }
            }
            content
        }
        .padding(.horizontal, 18).padding(.vertical, 15)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .glassCard(24)
        .help(help ?? "")
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label.replacingOccurrences(of: "\u{25C6} ", with: ""))
    }
}

struct Dash: View {
    var size: CGFloat = 46
    let why: String
    var body: some View {
        Text("\u{2013}").font(.system(size: size, weight: .light)).foregroundStyle(C.dim).help(why)
    }
}

@MainActor func icon(_ path: String?) -> NSImage? { OVIconCache.shared.icon(path) }

enum OVIconPath {
    /// A bundle path that is gone (moved or renamed app): look the app up by its name, so the real icon shows, not a blank file.
    static func real(_ path: String) -> String {
        if FileManager.default.fileExists(atPath: path) || !path.hasSuffix(".app") { return path }
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return NSWorkspace.shared.fullPath(forApplication: name) ?? path
    }
}

@MainActor
private final class OVIconCache {
    static let shared = OVIconCache()
    private var cache: [String: NSImage] = [:]
    func icon(_ path: String?) -> NSImage? {
        guard let path else { return nil }
        if let i = cache[path] { return i }
        let i = NSWorkspace.shared.icon(forFile: OVIconPath.real(path))
        i.size = NSSize(width: 18, height: 18)
        cache[path] = i
        return i
    }
}

struct AppIcon: View {
    let path: String?
    var body: some View {
        if let i = icon(path) { Image(nsImage: i).resizable().frame(width: 18, height: 18) }
        else { RoundedRectangle(cornerRadius: 4).fill(Color.ink(0.14)).frame(width: 18, height: 18) }
    }
}

/// Finds one app's values in a live ranking.
func find(_ apps: [OVApp], _ id: String) -> OVApp? { apps.first { $0.id == id } }

// MARK: - 1 status banner

private func firstSentence(_ s: String) -> String {
    if let r = s.range(of: ". ") { return String(s[s.startIndex..<r.lowerBound]) + "." }
    return s
}

private struct StatusBanner: View {
    let model: OverviewModel
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let _ = OVCount.hit("StatusBanner")
        let f = model.finding
        let calm = f == nil || f?.id == "all-clear"
        let color: Color = calm ? C.good : (f!.severity >= .critical ? C.bad : (f!.severity >= .warning ? C.caution : Color(nsColor: PanelTokens.info)))
        HStack(spacing: 12) {
            Circle().fill(color).frame(width: 9, height: 9)
            if let f, !calm {
                VStack(alignment: .leading, spacing: 2) {
                    Text(f.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(.ink(1)).lineLimit(1)
                    Text(firstSentence(f.detail)).font(.system(size: 12)).foregroundStyle(C.dim).lineLimit(1)
                        .help(f.detail)
                }
                Spacer(minLength: 8)
                ForEach(f.relatedIDs.prefix(2), id: \.self) { id in
                    if let name = model.findingNames[id] {
                        Button { model.onSelect(id) } label: {
                            Text("Show \(name)").font(.system(size: 12, weight: .medium)).lineLimit(1).padding(.horizontal, 10).padding(.vertical, 5)
                        }.buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule)
                    }
                }
            } else {
                Text("Nothing unusual right now").font(.system(size: 14, weight: .medium)).foregroundStyle(.ink(0.92))
                Spacer()
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(20, tint: color.opacity(scheme == .dark ? (calm ? 0.05 : 0.14) : (calm ? 0.07 : 0.16)))
        .help(calm ? "From the rule-based diagnosis: no rule is firing." : "Rule-based diagnosis, from the latest sample.")
    }
}

// MARK: - 2 cloud

private struct CloudRepresentable: NSViewRepresentable {
    let view: ProcessCloudView
    func makeNSView(context: Context) -> ProcessCloudView { view }
    func updateNSView(_ nsView: ProcessCloudView, context: Context) {}
}

/// The big picture of the page, as chosen in View > Overview Picture.
private struct PictureCard: View {
    let model: OverviewModel
    var body: some View {
        picture.overlay(alignment: .topTrailing) { if !OVDiag.noSwitch { PictureSwitcher(model: model) } }
    }
    @ViewBuilder private var picture: some View {
        if OVDiag.noPicture { Color.gray.opacity(0.2).clipShape(.rect(cornerRadius: 24)) } else {
        switch model.picture {
        case .neuralCosmos: CosmosCard(model: model)
        case .processCloud: CloudCard(model: model)
        case .glassInstruments: InstrumentsCard(model: model)
        case .holographicVitals: VitalsCard(model: model)
        }
        }
    }
}

/// A quiet glass pill with the current picture's name; its menu lists the four pictures (the same setting as View > Overview Picture).
/// Top right, left of the "?" of the cosmos and the vitals; the instruments keep their "?" at the bottom, and the cloud's
/// own heading sits on the first line, so there the pill moves one line down.
struct PictureSwitcher: View {
    let model: OverviewModel
    @Environment(\.colorScheme) private var scheme

    /// The one write path (also used by the View menu): the UserDefaults key "overviewPicture".
    static func choose(_ p: OverviewPicture) { OverviewPicture.current = p }

    var body: some View {
        // Three pictures are always dark panels; the cloud follows the appearance.
        let dark = model.picture != .processCloud || scheme == .dark
        let ink: Color = dark ? .white.opacity(0.88) : .black.opacity(0.72)
        let selection = Binding<OverviewPicture>(get: { model.picture }, set: { Self.choose($0) })
        Menu {
            Picker("Overview picture", selection: selection) {
                ForEach(OverviewPicture.allCases, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 5) {
                Text(model.picture.title).font(.system(size: 11.5, weight: .medium))
                Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold)).opacity(0.7)
            }
            .foregroundStyle(ink)
            .padding(.horizontal, 10).frame(height: 24)
            .background(Capsule().fill(dark ? Color.black.opacity(0.34) : Color.white.opacity(0.6)))
            .overlay(Capsule().strokeBorder(dark ? Color.white.opacity(0.18) : Color.black.opacity(0.1), lineWidth: 0.75))
            .contentShape(Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .clipShape(Capsule())
        .padding(.trailing, model.picture == .glassInstruments || model.picture == .processCloud ? 18 : 64)
        .padding(.top, model.picture == .processCloud ? 40 : 16)
        .help("Change the Overview picture")
        .accessibilityLabel("Overview picture: \(model.picture.title)")
    }
}

private struct CosmosRepresentable: NSViewRepresentable {
    let view: CosmosPanelView
    func makeNSView(context: Context) -> CosmosPanelView { view }
    func updateNSView(_ nsView: CosmosPanelView, context: Context) {}
}

/// Neural cosmos. The scene is always a dark "space" panel (light-on-dark glow cannot be inverted), set inside the page's
/// own glass card: in light mode that reads as a dark window in a light frame, in dark mode the frame melts into the page.
private struct CosmosCard: View {
    let model: OverviewModel
    var body: some View {
        let _ = OVCount.hit("CosmosCard")
        CosmosRepresentable(view: model.cosmos)
            .clipShape(.rect(cornerRadius: 19, style: .continuous))
            .padding(5)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .glassCard(24)
            .clipShape(.rect(cornerRadius: 24))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Neural cosmos")
    }
}

private struct InstrumentsRepresentable: NSViewRepresentable {
    let view: InstrumentsPanelView
    func makeNSView(context: Context) -> InstrumentsPanelView { view }
    func updateNSView(_ nsView: InstrumentsPanelView, context: Context) {}
}

/// Glass instruments. Like the cosmos, the scene is always a dark panel (glow cannot be inverted), set inside the page's glass card.
private struct InstrumentsCard: View {
    let model: OverviewModel
    var body: some View {
        let _ = OVCount.hit("InstrumentsCard")
        InstrumentsRepresentable(view: model.instruments)
            .clipShape(.rect(cornerRadius: 19, style: .continuous))
            .padding(5)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .glassCard(24)
            .clipShape(.rect(cornerRadius: 24))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Glass instruments")
    }
}

private struct VitalsRepresentable: NSViewRepresentable {
    let view: VitalsPanelView
    func makeNSView(context: Context) -> VitalsPanelView { view }
    func updateNSView(_ nsView: VitalsPanelView, context: Context) {}
}

/// Holographic vitals. Same frame as the cosmos: always a dark panel, so light mode shows a dark window in a light frame.
private struct VitalsCard: View {
    let model: OverviewModel
    var body: some View {
        let _ = OVCount.hit("VitalsCard")
        VitalsRepresentable(view: model.vitals)
            .clipShape(.rect(cornerRadius: 19, style: .continuous))
            .padding(5)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .glassCard(24)
            .clipShape(.rect(cornerRadius: 24))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Holographic vitals")
    }
}

private struct CloudCard: View {
    let model: OverviewModel
    var body: some View {
        let _ = OVCount.hit("CloudCard")
        ZStack(alignment: .topLeading) {
            if !OVDiag.noCloud { CloudRepresentable(view: model.cloud) }
            HStack {
                LiveText(live: model.live.nodeCount, style: T.cloudHUD, width: 300) { "\u{25C6} PROCESS CLOUD \u{00B7} \($0) PROCESSES" }
                Spacer()
                HUDLabel("SIZE = MEMORY \u{00B7} GLOW = CPU")
            }.padding(.horizontal, 18).padding(.top, 15).allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassCard(24)
        .clipShape(.rect(cornerRadius: 24))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Process cloud")
    }
}

// MARK: - 3 CPU

private struct CPUCard: View {
    let model: OverviewModel
    var body: some View {
        let _ = OVCount.hit("CPUCard")
        let total = model.coresTotal
        let rank = model.live.cpuTop
        Card(label: "\u{25C6} CPU \u{00B7} \(total) CORES",
             help: "Measured by this app (host_processor_info), over the last 2 s sample.") {
            if model.avail.coresUsed {
                LiveBigNumber(live: model.live.coresUsed, unit: "of \(total) cores busy") { String(format: "%.1f", $0 ?? 0) }
                // The same load as a share of the whole CPU, the way people say it ("23% busy").
                LiveText(live: model.live.coresUsed, style: T.pct) { c in
                    guard let c, total > 0 else { return "" }
                    return String(format: "%.0f%% of the CPU busy", min(100, c / Double(total) * 100))
                }
            } else {
                Dash(why: "CPU load could not be read")
            }
            if model.avail.coreLoads {
                LiveCoreStrip(live: model.live.coreLoads)
            } else {
                Text("Per-core load not read").font(.system(size: 11)).foregroundStyle(C.dim).frame(height: 30)
            }
            VStack(spacing: 7) {
                ForEach(model.rowsCPUTop) { a in
                    Button { model.onSelect(a.id) } label: {
                        HStack(spacing: 8) {
                            AppIcon(path: a.bundlePath)
                            Text(a.name).font(.system(size: 12.5)).foregroundStyle(.ink(0.92)).lineLimit(1)
                            Spacer(minLength: 4)
                            LiveText(live: rank, style: T.mono12, width: 80) { find($0, a.id)?.text ?? "" }
                        }.frame(height: 20).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .overlay { LiveTip(live: rank) { "\(a.name): \(find($0, a.id)?.text ?? ""), measured by ps-style counters (proc_pid_rusage). Click to select." } }
                }
                if model.rowsCPUTop.isEmpty { Text("Nothing is using the CPU right now").font(.system(size: 12)).foregroundStyle(C.dim).frame(maxWidth: .infinity, alignment: .leading) }
            }
            // Fixed height (3 rows): the card never changes size when an app enters or leaves, so the glass, the
            // neighbouring cards and the cloud next to it are not re-laid out.
            .frame(height: Layout.cpuRows, alignment: .top)
        }
    }
}

// MARK: - 4 memory

private struct MemoryCard: View {
    let model: OverviewModel
    var body: some View {
        let _ = OVCount.hit("MemoryCard")
        let total = model.memTotal
        let level = model.pressureLevel
        let word = level >= 4 ? "critical" : (level >= 2 ? "warning" : "normal")
        let pcolor = level >= 4 ? C.bad : (level >= 2 ? C.caution : C.good)
        Card(label: "\u{25C6} MEMORY \u{00B7} \(total.map { Fmt.bytes($0) } ?? "\u{2013}")",
             help: "Measured by this app (vm_statistics, sysctl).") {
            if let total {
                LiveBigNumber(live: model.live.memory, unit: "GB of \(Fmt.bytes(total))") { m in
                    let used = Double(m?.used ?? 0) / 1_073_741_824
                    return String(format: used >= 10 ? "%.1f" : "%.2f", used)
                }
                LiveText(live: model.live.memory, style: T.pct) { m in
                    guard let m, total > 0 else { return "" }
                    return String(format: "%.0f%% of memory in use", min(100, Double(m.used) / Double(total) * 100))
                }
                VStack(alignment: .leading, spacing: 9) {
                    LiveMemBar(live: model.live.memory)
                    LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 4) {
                        ForEach(0..<4, id: \.self) { i in
                            HStack(spacing: 5) {
                                Circle().fill(Color(nsColor: MemBarView.colors[i])).frame(width: 6, height: 6)
                                Text(MemBarView.names[i]).font(.system(size: 11)).foregroundStyle(C.dim)
                                LiveText(live: model.live.memory, style: T.legend, width: 58) { m in
                                    guard let m else { return "" }
                                    return Fmt.bytes([m.app, m.wired, m.compressed, m.cached][i])
                                }
                            }.lineLimit(1)
                        }
                    }
                }
                HStack(spacing: 7) {
                    Circle().fill(pcolor).frame(width: 8, height: 8)
                    Text("Pressure \(word)").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.ink(0.92)).lineLimit(1).fixedSize()
                    Spacer()
                    LiveText(live: model.live.memory, style: T.side12, width: 150) { m in
                        guard let m else { return "" }
                        return m.swapTotalMiB > 0 || m.swapUsedMiB > 0 ? "Swap \(Fmt.mib(m.swapUsedMiB)) of \(Fmt.mib(m.swapTotalMiB))" : "No swap in use"
                    }
                }
                .help("Memory pressure level from the kernel (kern.memorystatus_vm_pressure_level); swap from vm.swapusage.")
            } else {
                Dash(why: "memory could not be read")
            }
        }
    }
}

// MARK: - 5 power

private struct PowerCard: View {
    let model: OverviewModel
    var body: some View {
        let _ = OVCount.hit("PowerCard")
        let av = model.avail
        let thermal: (String, Color) = {
            switch model.thermalState {
            case 0: return ("Normal", C.good)
            case 1: return ("Warm", C.caution)
            case 2: return ("Hot", C.bad)
            default: return ("Critical", C.bad)
            }
        }()
        Card(label: "\u{25C6} POWER & HEAT", help: "Whole-Mac power: SMC rail (PSTR). Chip power: IOReport Energy Model. Thermal: ProcessInfo.thermalState.") {
            HStack(alignment: .bottom) {
                if av.systemPower {
                    LiveBigNumber(live: model.live.system, size: 38, unit: "W whole Mac") { s in
                        let w = s.systemPowerW ?? 0
                        return String(format: w >= 10 ? "%.1f" : "%.2f", w)
                    }
                } else { Dash(size: 38, why: "whole-Mac power not readable on this Mac") }
            }
            HStack(spacing: 14) {
                chip("CPU", av.cpuPower, C.cpu) { $0.cpuPowerW }
                chip("GPU", av.gpuPower, C.gpu) { $0.gpuPowerW }
                chip("Neural", av.anePower, C.energy) { $0.anePowerW }
            }
            Divider().overlay(Color.ink(0.08))
            HStack {
                HStack(spacing: 6) {
                    Circle().fill(thermal.1).frame(width: 8, height: 8)
                    Text("Thermal \(thermal.0.lowercased())").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.ink(0.92))
                }
                Spacer()
                LiveText(live: model.live.system, style: T.side12, width: 130) { s in
                    s.hottestSensorC.map { String(format: "%.0f \u{00B0}C hottest", $0) } ?? "\u{2013} \u{00B0}C"
                }
                .help(av.hottest ? "Hottest CPU/SoC sensor, read from the HID sensor service." : "Sensor not readable (needs the root helper)")
            }
        }
    }
    func chip(_ n: String, _ ok: Bool, _ c: Color, _ get: @escaping (SystemStats) -> Double?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) { Circle().fill(c).frame(width: 6, height: 6); Text(n).font(.system(size: 10.5)).foregroundStyle(C.dim) }
            LiveText(live: model.live.system, style: T.chip, width: 64) { s in get(s).map { String(format: "%.1f W", $0) } ?? "\u{2013}" }
                .help(ok ? "IOReport Energy Model, over the last sample." : "Chip power is read only while the Overview is open, or needs the root helper.")
        }
    }
}

// MARK: - cooling (Macs with fans only)

/// Fans: a glyph that turns at a speed that follows the real rpm, the busiest fan's speed, one bar per fan (idle ... top, a tick at
/// the speed macOS asks for), the words from `CoolingState`, and the last 10 minutes. A Mac without fans does not get this card.
struct CoolingCard: View {
    let model: OverviewModel
    var body: some View {
        let _ = OVCount.hit("CoolingCard")
        let live = model.live.cooling
        Card(label: "\u{25C6} COOLING", trailing: "10 min",
             help: "Fan speeds from the SMC (read only). Effort = where a fan sits between its idle and its top speed. Chip temperature: the HID sensor service.") {
            HStack(spacing: 14) {
                FanGlyph(live: live).frame(width: 54, height: 54)
                VStack(alignment: .leading, spacing: 1) {
                    LiveBigNumber(live: live, size: 34, unit: "rpm") { CoolingText.rpm($0.rpm) }
                    LiveText(live: live, style: T.side12L, width: 240) { $0.headline }
                }
            }
            VStack(spacing: 7) {
                ForEach(0..<max(1, model.fanCount), id: \.self) { i in
                    HStack(spacing: 8) {
                        Text("Fan \(i + 1)").font(.system(size: 11)).foregroundStyle(C.dim).frame(width: 38, alignment: .leading)
                        FanBar(live: live, index: i).frame(height: 6)
                        LiveText(live: live, style: T.mono12, width: 58) { $0.fans.indices.contains(i) ? CoolingText.rpm($0.fans[i].actual) : "" }
                    }
                }
            }
            LiveText(live: live, style: T.evDetail, width: 330) { $0.busiestText ?? "" }
                .overlay { LiveTip(live: live) { $0.detail } }
            LiveText(live: live, style: T.evDetail, width: 330) { $0.heatText ?? ($0.level == .idle ? "Idle fans: the Mac is cool enough without them" : "") }
            LiveSparkline(live: model.live.fanHist, color: FanTone.sky, capacity: OverviewModel.fanHistLen, fixedMax: 1,
                          label: "Fan speed as a share of the top speed, last 10 minutes", height: 28).frame(height: 28)
        }
    }
}

// MARK: - 6 network & disk

private struct NetDiskCard: View {
    let model: OverviewModel
    var horizontal = false
    var body: some View {
        let _ = OVCount.hit("NetDiskCard")
        let av = model.avail
        Card(label: "\u{25C6} NETWORK & DISK", trailing: "60 s",
             help: "Sums over all processes (NetworkStatistics for network, proc_pid_rusage for disk), last 60 s.") {
            let rows = Group {
                row("Network in", av.netIn, model.live.netIn, model.live.netInHist, Tokens.network, "needs the network source")
                row("Network out", av.netOut, model.live.netOut, model.live.netOutHist, Tokens.network.withAlphaComponent(0.7), "needs the network source")
                row("Disk read + write", av.disk, model.live.disk, model.live.diskHist, Tokens.disk, "disk counters not readable")
            }
            if horizontal { HStack(spacing: 22) { rows } } else { rows }
        }
    }
    func row(_ title: String, _ ok: Bool, _ v: Live<Double?>, _ hist: Live<[Double]>, _ c: NSColor, _ why: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.system(size: 12)).foregroundStyle(C.dim)
                Spacer()
                if ok { LiveText(live: v, style: T.rate, width: 100) { $0.map { Fmt.rate($0) } ?? "\u{2013}" } }
                else { Text("\u{2013}").foregroundStyle(C.dim).help(why) }
            }
            LiveSparkline(live: hist, color: c).frame(height: 22)
        }
    }
}

// MARK: - 7 using the most

private struct UsingMostCard: View {
    let model: OverviewModel
    @State private var metric: OVMetric = .cpu
    var body: some View {
        let _ = OVCount.hit("UsingMostCard")
        let rows = metric == .cpu ? model.rowsCPU : (metric == .memory ? model.rowsMemory : (metric == .gpu ? model.rowsGPU : model.rowsEnergy))
        let rank = model.live.rank[metric]!
        let ns: NSColor = metric == .cpu ? Tokens.cpu : (metric == .memory ? Tokens.memory : (metric == .gpu ? Tokens.gpu : Tokens.energy))
        Card(label: "\u{25C6} USING THE MOST", help: "Apps, summed over their processes. Source: proc_pid_rusage counters; energy is the ri_energy estimate.") {
            Picker("", selection: $metric) { ForEach(OVMetric.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden()
            VStack(spacing: 4) {
                ForEach(rows) { r in
                    Button { model.onSelect(r.id) } label: { AppRow(row: r, rank: rank, color: ns) }.buttonStyle(.plain)
                        .overlay { LiveTip(live: rank) { "\(r.name): \(find($0, r.id)?.text ?? ""). Click to select." + ((find($0, r.id)?.full).flatMap { $0.isEmpty ? nil : "\n\nBiggest named parts:\n" + $0 } ?? "") } }
                }
                if rows.isEmpty { Text("Nothing to show right now").font(.system(size: 12)).foregroundStyle(C.dim).frame(maxWidth: .infinity, minHeight: 60) }
            }
            .frame(height: Layout.usingRows, alignment: .top)
            // No SwiftUI layout animation here: it re-lays out the whole Overview page at display rate for every 2 s update
            // (about 14.5% -> 7% of a core). Rows change in place; LiveFlash marks what changed.
            .id(metric)
        }
    }
}

struct AppRow: View {
    let row: OVRow
    let rank: Live<[OVApp]>
    let color: NSColor
    /// False on pages whose rows have no second line (GPU): the name and its bar then sit together, centered in the row.
    var showDetail = true
    var body: some View {
        let _ = OVCount.hit("AppRow")
        let id = row.id
        VStack(spacing: showDetail ? 1 : 6) {
            HStack(spacing: 8) {
                AppIcon(path: row.bundlePath)
                Text(row.name).font(.system(size: 12.5)).foregroundStyle(.ink(0.92)).lineLimit(1)
                Spacer(minLength: 4)
                LiveText(live: rank, style: T.mono12, width: 80) { find($0, id)?.text ?? "" }
            }
            // Second line, always reserved so a row never changes height; text follows the 2 s publish like the number.
            if showDetail {
                LiveText(live: rank, style: T.rowDetail) { find($0, id)?.detail ?? "" }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 26)
            }
            LiveBar(live: rank, color: color) { find($0, id)?.fraction ?? 0.02 }.frame(height: 3).padding(.top, showDetail ? 2 : 0)
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .frame(height: Layout.usingRow)
        .contentShape(Rectangle())
        .background(LiveFlash(live: rank, color: color) { find($0, id)?.flash ?? 0 })
    }
}

// MARK: - charging (battery Macs only)

/// The charging card from the battery feature; takes no space on a Mac without a battery.
private struct ChargingSlot: View {
    var body: some View {
        let b = BatteryModel.shared
        if b.hasBattery { ChargingCard(model: b.card).id("charging") }
    }
}

// MARK: - 8 events

private enum EventClock {
    static let f: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()
    static func text(_ d: Date) -> String { f.string(from: d) }
}

private struct EventsCard: View {
    let model: OverviewModel
    var body: some View {
        let _ = OVCount.hit("EventsCard")
        Card(label: "\u{25C6} EVENTS \u{00B7} LAST 60 S", help: "Process starts and exits are differences between two samples (2 s apart); a spike is +0.3 cores in one sample. Processes that live under 6 s are folded into one row per name.") {
            VStack(spacing: 2) {
                ForEach(model.eventRows.prefix(8)) { e in EventRowView(model: model, row: e) }
                if model.eventRows.isEmpty {
                    Text("Quiet: no process started, exited or spiked in the last minute").font(.system(size: 12)).foregroundStyle(C.dim)
                        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                }
            }
            .frame(height: Layout.eventRows, alignment: .top)
        }
    }
}

/// One event row. Name and dot are structure; the count / detail and the time are live values.
private struct EventRowView: View {
    let model: OverviewModel
    let row: EventRow
    var body: some View {
        let _ = OVCount.hit("EventRowView")
        let id = row.id
        let texts = model.live.eventTexts
        Button { model.selectEvent(id) } label: {
            HStack(spacing: 8) {
                Circle().fill(color(row.kind)).frame(width: 7, height: 7)
                Text(row.name).font(.system(size: 12.5)).foregroundStyle(.ink(0.92)).lineLimit(1)
                LiveText(live: texts, style: T.evDetail, width: 140) { $0[id]?.detail ?? "" }
                Spacer(minLength: 4)
                LiveText(live: texts, style: T.evTime, width: 62) { $0[id].map { EventClock.text($0.at) } ?? "" }
            }
            .padding(.horizontal, 6).frame(height: Layout.eventRow).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
    }
    func color(_ k: EventKind) -> Color {
        switch k {
        case .start, .powerIn: return C.good
        case .exit: return C.bad
        case .spike, .powerWarn: return C.caution
        case .powerOut: return Color(red: 0.75, green: 0.70, blue: 1.0)
        case .churn: return C.dim
        }
    }
}
