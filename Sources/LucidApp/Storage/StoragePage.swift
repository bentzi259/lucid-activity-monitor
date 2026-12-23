import AppKit
import SwiftUI
import LucidCore
import LucidDesign
import LucidInsight

/// The Storage page (sidebar > Resources > Storage): how full the disk is, what takes the space, what the disk is doing
/// now, how healthy the SSD is, and below it the table of every process by disk traffic. Hosted in the content pane like
/// the Battery and Fans pages. No SwiftUI repeating animation anywhere: the page is static; per-sample numbers and the
/// graphs are Core Animation views fed through `Live`.
@MainActor
final class StoragePageController: NSViewController {
    let model: StorageModel
    let table: ProcessTableController?
    init(model: StorageModel, table: ProcessTableController?) { self.model = model; self.table = table; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }
    override func loadView() {
        let h = NSHostingView(rootView: StoragePage(model: model, table: table))
        h.sizingOptions = []
        view = h
    }
}

/// Colours of the bar and the legend. One family per meaning; none is red (red is for "almost full" only).
@MainActor enum StorageTone {
    static func color(_ k: SegmentKind) -> NSColor {
        switch k {
        case .system: return Tokens.dynamic(dark: 0x8F9BCB, light: 0x5B6692)
        case .apps: return Tokens.cpu
        case .docker: return Tokens.network
        case .caches: return Tokens.energy
        case .clutter: return Tokens.disk
        case .files: return Tokens.dynamic(dark: 0xA68BFF, light: 0x6A4BD8)
        case .purgeable: return Tokens.gpu
        case .free: return Tokens.dynamic(dark: 0xFFFFFF, light: 0x3A3566)
        }
    }
    static func swiftUI(_ k: SegmentKind) -> Color { Color(nsColor: color(k)) }
    static let read = Tokens.network
    static let write = Tokens.disk
    static let good = Color(nsColor: Tokens.dynamic(dark: 0x47F499, light: 0x1F7A4D))
    static let caution = Color(nsColor: Tokens.dynamic(dark: 0xE0AC4C, light: 0x8A5A00))
    static let low = Color(nsColor: Tokens.dynamic(dark: 0xFF6B6B, light: 0xB42318))
    static func level(_ l: StorageLevel) -> Color { l == .good ? good : (l == .caution ? caution : low) }
}

private let hudFont = TypeScale.label

struct StoragePage: View {
    let model: StorageModel
    let table: ProcessTableController?

    var body: some View {
        GeometryReader { geo in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 14) {
                    StorageHeroCard(model: model, wide: geo.size.width >= HeroMetrics.wideMin, sceneHeight: HeroMetrics.sceneHeight(wide: geo.size.width >= HeroMetrics.wideMin, pageHeight: geo.size.height))
                    if geo.size.width >= 940 {
                        HStack(alignment: .top, spacing: 14) {
                            VStack(spacing: 14) { SpaceUsersCard(model: model); DrivesCard(model: model) }.frame(maxWidth: .infinity)
                            VStack(spacing: 14) { TrafficCard(model: model); SSDCard(model: model) }.frame(width: 400)
                        }.fixedSize(horizontal: false, vertical: true)
                    } else {
                        SpaceUsersCard(model: model); TrafficCard(model: model); SSDCard(model: model); DrivesCard(model: model)
                    }
                    if let table { ProcessesCard(table: table) }
                }
                .padding(.horizontal, HeroMetrics.pageInset).padding(.top, 14).padding(.bottom, 26)
                .frame(width: geo.size.width)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
        .background { PageBackdrop() }
    }
}

// MARK: - card frame

struct StorageFrame<C: View>: View {
    let label: String
    var trailing: String? = nil
    /// What the picture's encodings mean: shown in a (?) popover instead of a mono key line inside the card.
    var key: String? = nil
    @ViewBuilder var content: C
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(label).font(hudFont).tracking(1.3).foregroundStyle(.ink(0.55)).lineLimit(1)
                if let key { HeroKeyButton(text: key) }
                Spacer(minLength: 6)
                if let t = trailing { Text(t).font(.system(size: TypeScale.labelSize, design: .monospaced)).foregroundStyle(.ink(0.55)).lineLimit(1) }
            }.zIndex(2)   // the label row is always above the scene that extends behind it
            content
        }
        .padding(.horizontal, 18).padding(.vertical, 15)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .lucidGlassCard(24, flat: OVDiag.flatShots)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label.replacingOccurrences(of: "\u{25C6} ", with: ""))
    }
}

// MARK: - hero

struct StorageHeroCard: View {
    let model: StorageModel
    let wide: Bool
    var sceneHeight: CGFloat = 400
    @State private var hover = StorageHover()
    var body: some View {
        StorageFrame(label: "\u{25C6} THIS MAC\u{2019}S DISK", trailing: model.space.map { StorageText.size($0.total) + " \u{00B7} APFS container" }) {
            if let s = model.space {
                let segs = model.segments
                let level = StorageStatus.level(s)
                let big = StorageText.bigNumber(s.free)
                let hk = hover.kind
                let hs = hk.flatMap { k in segs.first { $0.kind == k } }
                let centre = VStack(alignment: .leading, spacing: 0) {
                    if let hs {
                        let hb = StorageText.bigNumber(hs.bytes)
                        HeroBigLine {
                            Text(hb.value).font(.system(size: 50, weight: .light)).foregroundStyle(.ink(0.96)).monospacedDigit()
                            Text(hb.unit).font(TypeScale.title).foregroundStyle(StorageTone.swiftUI(hs.kind))
                        }
                        Text(hs.kind.title).font(.system(size: 14)).foregroundStyle(.ink(0.75)).lineLimit(2).padding(.top, 2)
                    } else {
                        HeroBigLine {
                            HeroNumber(text: big.value, size: 50)
                            Text("\(big.unit) free").font(.system(size: 20, weight: .medium)).foregroundStyle(.ink(0.85))
                        }
                        Text(model.measuring ? "measuring\u{2026}" : "of \(StorageText.size(s.total))").font(.system(size: 14)).foregroundStyle(.ink(0.75)).lineLimit(2).padding(.top, 2)
                    }
                }.allowsHitTesting(false)
                let scene = StorageDiscScene(model: model, segments: segs, measuring: model.measuring, hover: hover, hovered: hk)
                    .frame(maxWidth: .infinity)
                    .onAppear { WowCenter.shared.bindings[.storage] = WowBindings.storage(model: model, hover: hover) }
                let allSegs = segs.filter { $0.bytes > 0 }
                let shown: [StorageSegment] = {   // five rows: the four biggest used kinds and Free, in the usual order
                    let keep = Set(allSegs.filter { $0.kind != .free }.sorted { $0.bytes > $1.bytes }.prefix(4).map(\.kind)).union(allSegs.contains { $0.kind == .free } ? [.free] : [])
                    return allSegs.filter { keep.contains($0.kind) }
                }()
                let legend = VStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { seg in
                        let lit = hk == seg.kind
                        HStack(spacing: 8) {
                            Circle().fill(StorageTone.swiftUI(seg.kind).opacity(seg.kind == .free ? 0.25 : 1)).frame(width: lit ? 11 : 9, height: lit ? 11 : 9)
                            Text(seg.kind.title).font(.system(size: 12)).foregroundStyle(.ink(0.78)).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(StorageText.size(seg.bytes)).font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(.ink(0.92))
                        }
                        .padding(.vertical, 4).padding(.horizontal, 4)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.ink(lit ? 0.10 : 0)))
                        .overlay(alignment: .bottom) { Rectangle().fill(Color.ink(0.07)).frame(height: 1) }
                        .opacity(hk == nil || lit ? 1 : 0.62)
                        .contentShape(Rectangle())
                        .onHover { on in if on { hover.kind = seg.kind } else if hover.kind == seg.kind { hover.kind = nil } }
                        .help(Self.tip(seg.kind))
                        .accessibilityElement(children: .combine)   // hover only: no button trait
                    }
                    if allSegs.count > shown.count { Text("+\(allSegs.count - shown.count) more on the disk").font(.system(size: 11, design: .monospaced)).foregroundStyle(.ink(0.5)).padding(.top, 6) }
                    Color.clear.frame(height: 8)
                    HStack(spacing: 7) {
                        Circle().fill(StorageTone.level(level)).frame(width: 8, height: 8)
                        Text(StorageStatus.words(level)).font(.system(size: TypeScale.calloutSize, weight: .medium)).foregroundStyle(.ink(0.92))
                        Spacer()
                    }
                    if let p = StorageText.purgeableLine(s) {
                        Text(p + ". Finder counts it as available, so it shows \(StorageText.size(s.freeWithPurgeable)).")
                            .font(TypeScale.callout).foregroundStyle(.ink(0.65)).fixedSize(horizontal: false, vertical: true)
                            .help(StorageText.purgeableExplained)
                    }
                    if model.layout == nil, model.measuredAt != nil {
                        Text("Which part is macOS could not be read, so it is counted with your files.")
                            .font(.system(size: 11.5)).foregroundStyle(.ink(0.55))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                HeroBody(wide: wide, sceneHeight: sceneHeight, spark: nil, columnWidth: 296, summary: "This Mac's disk: \(big.value) \(big.unit) free of \(StorageText.size(s.total)). " + segs.filter { $0.bytes > 0 }.map { "\($0.kind.title) \(StorageText.size($0.bytes))" }.joined(separator: ", ")) { centre } scene: { scene } legend: { legend }
            } else {
                HeroReading(what: "the disk")
            }
        }
    }
    static func tip(_ k: SegmentKind) -> String {
        switch k {
        case .system: return "macOS itself (System, Preboot, Recovery, updates) plus the swap files macOS uses when memory is full. These volumes share the container with your data, so they are counted once."
        case .apps: return "The /Applications folder, measured on request."
        case .docker: return "Docker Desktop's virtual machine disk: a sparse file, so only what it really holds is counted."
        case .caches: return "~/Library/Caches, npm's cache and Xcode's build files, simulators and archives. Only the ones present on this Mac are counted."
        case .clutter: return "Downloads, the Trash and iPhone/iPad backups."
        case .files: return "Everything the page did not measure: documents, photos, mail, other apps' data. Without Full Disk Access some private folders are in here too."
        case .purgeable: return StorageText.purgeableExplained
        case .free: return "Room that is not used by anything."
        }
    }
}

// MARK: - what takes the space

private struct SpaceUsersCard: View {
    let model: StorageModel
    var body: some View {
        let list = model.listedItems
        let top = max(1, list.compactMap(\.bytes).max() ?? 1)
        let done = model.items.filter { $0.measure != nil }.count
        StorageFrame(label: "\u{25C6} WHAT TAKES THE SPACE",
                     trailing: model.measuring ? "\(done) of \(model.items.count) folders measured\u{2026}" : model.measuredAt.map { "measured " + StorageText.ago(Date().timeIntervalSince($0)) }) {
            if list.isEmpty {
                Text("Measuring the usual big folders in the background\u{2026}").font(.system(size: 12.5)).foregroundStyle(.ink(0.55))
            }
            ForEach(Array(list.enumerated()), id: \.element.id) { i, it in
                if i > 0 { Divider().overlay(Color.ink(0.06)) }
                SpaceRow(model: model, item: it, top: top)
            }
            let hidden = StorageAdvice.unreadable(model.items)
            if !hidden.isEmpty {
                Text("macOS keeps \(hidden.map(\.title).joined(separator: ", ")) private, so they are not measured. Full Disk Access (System Settings > Privacy & Security) would include them.")
                    .font(.system(size: 11.5)).foregroundStyle(.ink(0.5)).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text("Only folder totals are read; no file names are kept. Nothing here deletes anything.")
                    .font(.system(size: 10.5)).foregroundStyle(.ink(0.55)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button { model.measureIfStale(force: true) } label: {
                    Text(model.measuring ? "Measuring\u{2026}" : "Measure again").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.ink(0.85)).padding(.horizontal, 10).padding(.vertical, 4)
                }
                .buttonStyle(.plain).disabled(model.measuring)
                .glassEffect(.regular.interactive(), in: .capsule)
                .opacity(model.measuring ? 0.5 : 1)
            }
        }
    }
}

private struct SpaceRow: View {
    let model: StorageModel
    let item: StorageItem
    let top: UInt64
    var body: some View {
        let kind = StorageSegments.kind(ofItem: item.id) ?? .files
        let color = StorageTone.swiftUI(kind)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(item.title).font(TypeScale.body).foregroundStyle(.ink(0.92)).lineLimit(1)
                Spacer(minLength: 6)
                if let b = item.bytes {
                    Text((item.partial ? "at least " : "") + StorageText.size(b)).font(.system(size: 13, weight: .medium, design: .monospaced)).foregroundStyle(.ink(0.9))
                } else {
                    Text(StorageAdvice.why(item.measure)).font(.system(size: 11.5)).foregroundStyle(.ink(0.55))
                }
                Button { model.reveal(item) } label: { Image(systemName: "arrow.up.forward.square").font(TypeScale.callout).foregroundStyle(.ink(0.5)) }
                    .buttonStyle(.plain).help("Show in Finder").opacity(item.bytes == nil ? 0 : 1).disabled(item.bytes == nil)
            }
            if let b = item.bytes {
                GeometryReader { g in
                    Capsule().fill(Color.ink(0.07)).overlay(alignment: .leading) {
                        Capsule().fill(color.opacity(0.85)).frame(width: max(3, g.size.width * CGFloat(b) / CGFloat(top)))
                    }
                }.frame(height: 4)
                if let a = StorageAdvice.line(id: item.id, bytes: b) {
                    Text(a).font(.system(size: 11.5)).foregroundStyle(.ink(0.58)).fixedSize(horizontal: false, vertical: true)
                }
                if item.partial {
                    Text("macOS refused some folders inside, so the real size is larger.").font(.system(size: 11)).foregroundStyle(.ink(0.55))
                }
            }
        }
        .help(item.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
    }
}

// MARK: - traffic

private struct TrafficCard: View {
    let model: StorageModel
    var body: some View {
        StorageFrame(label: "\u{25C6} DISK TRAFFIC \u{00B7} 10 MIN", trailing: "whole disk") {
            rateRow("Read", StorageTone.read, \.read, model.live.readHist)
            rateRow("Write", StorageTone.write, \.write, model.live.writeHist)
            LiveText(live: model.live.busy, style: OVTextStyle(size: 12, weight: .medium, mono: true, alpha: 0.8), width: 340) { b in
                b.map { "SSD busy \(Int($0.percent.rounded()))% \u{00B7} \($0.word)" + ($0.latencyMs.map { String(format: " \u{00B7} avg %.1f ms per command", $0) } ?? "") } ?? "SSD busy \u{2013}"
            }
            .help("Share of the last 2 s the SSD spent on commands (IOKit Total Time), capped at 100 %. Calm under 40 %, busy to 80 %, saturated above.")
            Divider().overlay(Color.ink(0.06))
            Text("Busiest now").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.ink(0.55))
            let live = model.live.top
            VStack(spacing: 6) {
                ForEach(model.topRows) { u in
                    HStack(spacing: 8) {
                        StorageAppIcon(path: u.bundlePath)
                        Text(u.name).font(.system(size: 12.5)).foregroundStyle(.ink(0.92)).lineLimit(1)
                        Spacer(minLength: 4)
                        LiveText(live: live, style: OVTextStyle(size: 12, mono: true, alpha: 0.6, align: .right), width: 84) { l in
                            l.first { $0.id == u.id }.map { Fmt.rate($0.bytesPerSec) } ?? ""
                        }
                    }.frame(height: 20)
                }
                if model.topRows.isEmpty { Text("Nothing is using the disk right now").font(TypeScale.callout).foregroundStyle(.ink(0.55)).frame(maxWidth: .infinity, alignment: .leading) }
            }
            .frame(minHeight: 5 * 20 + 4 * 6, alignment: .top)
            Text("Per-app numbers add reads and writes. The totals above also count the system's own traffic, so they are larger.")
                .font(.system(size: 10.5)).foregroundStyle(.ink(0.55)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func rateRow(_ title: String, _ color: NSColor, _ pick: KeyPath<DiskRate, Double>, _ hist: Live<[Double]>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Circle().fill(Color(nsColor: color)).frame(width: 7, height: 7)
                Text(title).font(.system(size: TypeScale.calloutSize, weight: .medium)).foregroundStyle(.ink(0.8))
                Spacer()
                LiveText(live: model.live.rate, style: OVTextStyle(size: 18, weight: .medium, mono: true, alpha: 0.95, align: .right), width: 140) { r in
                    r.map { Fmt.rate($0[keyPath: pick]) } ?? "\u{2013}"
                }
            }
            LiveSparkline(live: hist, color: color, capacity: StorageModel.histLen, label: "\(title) rate of the disk, last 10 minutes", height: 46).frame(height: 46)
        }
    }
}

struct StorageAppIcon: View {
    let path: String?
    var body: some View {
        AppIcon(path: path?.isEmpty == true ? nil : path)
    }
}

// MARK: - SSD

private struct SSDCard: View {
    let model: StorageModel
    var body: some View {
        StorageFrame(label: "\u{25C6} SSD HEALTH", trailing: model.ssd?.model) {
            if let h = model.ssd {
                let ok = h.criticalWarning == 0 && h.mediaErrors == 0
                HStack(spacing: 7) {
                    Circle().fill(ok ? StorageTone.good : StorageTone.caution).frame(width: 8, height: 8)
                    Text(ok ? "No warnings from the drive" : "The drive reports a problem").font(.system(size: 13, weight: .medium)).foregroundStyle(.ink(0.92))
                }
                line("Wear", StorageText.wear(h), "The controller's own \u{201C}percentage used\u{201D}: 100% is the rated life. Read from the drive's NVMe SMART page.")
                line("Spare cells", "\(h.availableSpare)% left", "Spare capacity the drive keeps for worn-out blocks (it warns below \(h.spareThreshold)%).")
                line("Written in its life", StorageText.size(h.bytesWritten), "Data units written, from the same page (1 unit = 512,000 bytes).")
                line("Media errors", "\(h.mediaErrors)", "Errors the drive could not correct.")
                line("Temperature", "\(h.temperatureC) \u{00B0}C", "Drive temperature.")
            } else if model.ssdChecked {
                Text("This Mac's SSD does not report its wear.").font(.system(size: 12.5)).foregroundStyle(.ink(0.55))
            } else {
                Text("Reading\u{2026}").font(.system(size: 12.5)).foregroundStyle(.ink(0.55))
            }
        }
    }
    private func line(_ k: String, _ v: String, _ tip: String) -> some View {
        HStack { Text(k).font(.system(size: 12.5)).foregroundStyle(.ink(0.7)); Spacer(); Text(v).font(TypeScale.number).foregroundStyle(.ink(0.9)) }
            .help(tip)
    }
}

// MARK: - drives, snapshots, swap

private struct DrivesCard: View {
    let model: StorageModel
    var body: some View {
        StorageFrame(label: "\u{25C6} DRIVES, SNAPSHOTS AND SWAP") {
            if model.others.isEmpty {
                row("externaldrive", "No other drives connected", nil)
            }
            ForEach(model.others) { v in
                VStack(alignment: .leading, spacing: 3) {
                    row(v.isInternal ? "internaldrive" : "externaldrive", v.name, "\(StorageText.size(v.free)) free of \(StorageText.size(v.total))")
                    GeometryReader { g in
                        Capsule().fill(Color.ink(0.07)).overlay(alignment: .leading) {
                            Capsule().fill(Color(nsColor: Tokens.disk).opacity(0.8)).frame(width: max(3, g.size.width * CGFloat(Double(v.total - min(v.free, v.total)) / Double(max(1, v.total)))))
                        }
                    }.frame(height: 4)
                }.help("\(v.path)\(v.format.isEmpty ? "" : " \u{00B7} " + v.format)")
            }
            Divider().overlay(Color.ink(0.06))
            if let s = model.snapshots {
                if s.total == 0 { row("clock.arrow.circlepath", "No local snapshots", nil) }
                else {
                    row("clock.arrow.circlepath", StorageText.snapshots(s), nil)
                    Text("macOS removes them on its own when room is needed (they are part of purgeable space). Their size cannot be read without admin rights, so it is not shown.")
                        .font(.system(size: 11)).foregroundStyle(.ink(0.55)).fixedSize(horizontal: false, vertical: true)
                }
            }
            if model.swapTotalMiB > 0 || model.swapUsedMiB > 0 {
                row("memorychip", "Swap: \(Fmt.mib(model.swapUsedMiB)) used of \(Fmt.mib(model.swapTotalMiB))", nil)
                Text("Swap files sit on the disk while memory is full. They live outside your files and are counted under \u{201C}macOS and swap\u{201D}. See the Memory page for what fills memory.")
                    .font(.system(size: 11)).foregroundStyle(.ink(0.55)).fixedSize(horizontal: false, vertical: true)
            } else {
                row("memorychip", "No swap in use", nil)
            }
        }
    }
    private func row(_ icon: String, _ title: String, _ value: String?) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon).font(TypeScale.body).foregroundStyle(.ink(0.55)).frame(width: 18)
            Text(title).font(.system(size: 12.5)).foregroundStyle(.ink(0.85)).lineLimit(2)
            Spacer(minLength: 6)
            if let value { Text(value).font(.system(size: 12, design: .monospaced)).foregroundStyle(.ink(0.6)).lineLimit(1) }
        }
    }
}

// MARK: - the process table card

private struct ProcessesCard: View {
    let table: ProcessTableController
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\u{25C6} ALL PROCESSES \u{00B7} READING AND WRITING").font(hudFont).tracking(1.3).foregroundStyle(.ink(0.55)).padding(.horizontal, 18).padding(.top, 15)
            // fixed height (8 rows, scrolls inside): a height that follows the row count made the page jump every 2 s
            TableEmbed(table: table).frame(height: HeroTableCard.height)
            .padding(.horizontal, 6).padding(.bottom, 10)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .lucidGlassCard(24, flat: OVDiag.flatShots)
    }
}

private struct TableEmbed: NSViewRepresentable {
    let table: ProcessTableController
    func makeNSView(context: Context) -> NSView {
        let c = NSView()
        table.root.embedded = true
        table.root.frame = c.bounds
        table.root.autoresizingMask = [.width, .height]
        c.addSubview(table.root)
        return c
    }
    func updateNSView(_ v: NSView, context: Context) {}
}
