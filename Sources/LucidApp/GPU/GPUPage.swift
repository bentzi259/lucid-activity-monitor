import AppKit
import SwiftUI
import LucidCore
import LucidDesign
import LucidInsight

/// The GPU page (sidebar > Resources > GPU): a glowing chip with one tile per core, the big "% busy" with one plain sentence, power /
/// speed / memory, the last 10 minutes, who is using the GPU and why, and the compact list of every process using it.
/// Hosted in the content pane like the Battery and Fans pages.
@MainActor
final class GPUPageController: NSViewController {
    let model: OverviewModel
    init(model: OverviewModel) { self.model = model; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }
    override func loadView() {
        let h = NSHostingView(rootView: GPUPage(model: model))
        h.sizingOptions = []
        view = h
    }
}

enum GPULayout {
    static let userRows = 5
    static let procRows = 6
    static let procRow: CGFloat = 24
}

struct GPUPage: View {
    let model: OverviewModel
    var body: some View {
        let _ = OVCount.hit("GPUPage")
        GeometryReader { geo in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 14) {
                    if model.gpuAvailable {
                        GPUHeroCard(model: model, wide: geo.size.width >= HeroMetrics.wideMin, sceneHeight: HeroMetrics.sceneHeight(wide: geo.size.width >= HeroMetrics.wideMin, pageHeight: geo.size.height))
                        if geo.size.width >= 1000 {
                            HStack(alignment: .top, spacing: 14) { GPUTraceCard(model: model); GPUUsersCard(model: model) }
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            GPUTraceCard(model: model); GPUUsersCard(model: model)
                        }
                        GPUProcsCard(model: model)
                        GPUExplainCard(model: model)
                    } else {
                        Text("The GPU can\u{2019}t be read on this Mac, so there is nothing to show here.")
                            .font(.system(size: 14)).foregroundStyle(.ink(0.6)).padding(.top, 60)
                    }
                }
                .padding(.horizontal, HeroMetrics.pageInset).padding(.top, 14).padding(.bottom, 26)
                .frame(width: geo.size.width)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
        .background { PageBackdrop() }
    }
}

/// A card with the page's heading style (the same frame the Fans page uses).
struct GPUFrame<Content: View>: View {
    let label: String
    var trailing: String? = nil
    @ViewBuilder var content: Content
    var body: some View {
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
        .lucidGlassCard(24, flat: OVDiag.noGlass || OVDiag.flatShots)
    }
}

// MARK: - last 10 minutes

private struct GPUTraceCard: View {
    let model: OverviewModel
    var body: some View {
        GPUFrame(label: "\u{25C6} LAST 10 MINUTES", trailing: "busy share and power") {
            GPUTrace(util: model.live.gpuUtilHist, watts: model.live.gpuWattHist, height: 186)
            HStack(spacing: 16) {
                legend(GPUTone.green, "busy share of the GPU")
                legend(GPUTraceView.wattColor, "power, right scale")
                Spacer()
            }
        }
    }
    private func legend(_ c: NSColor, _ t: String) -> some View {
        HStack(spacing: 6) { Capsule().fill(Color(nsColor: c)).frame(width: 14, height: 3); Text(t).font(.system(size: 11)).foregroundStyle(C.dim) }
    }
}

// MARK: - who is using the GPU

private struct GPUUsersCard: View {
    let model: OverviewModel
    var body: some View {
        let rank = model.live.rank[.gpu]!
        GPUFrame(label: "\u{25C6} WHO IS USING THE GPU", trailing: "share of its time") {
            VStack(spacing: 4) {
                ForEach(model.rowsGPU.prefix(GPULayout.userRows)) { r in
                    Button { model.onSelect(r.id) } label: { AppRow(row: r, rank: rank, color: Tokens.gpu, showDetail: false) }.buttonStyle(.plain)
                        .overlay { LiveTip(live: rank) { "\(r.name): \(find($0, r.id)?.text ?? ""). Click to select.\n\n\(find($0, r.id)?.full ?? "")" } }
                }
                if model.rowsGPU.isEmpty {
                    Text("Nothing is using the GPU right now").font(.system(size: 12)).foregroundStyle(C.dim).frame(maxWidth: .infinity, minHeight: 60)
                }
            }
            .frame(height: CGFloat(GPULayout.userRows) * Layout.usingRow + CGFloat(GPULayout.userRows - 1) * 4, alignment: .top)
        }
    }
}

// MARK: - all processes

private struct GPUProcsCard: View {
    let model: OverviewModel
    var body: some View {
        let live = model.live.gpuProcs
        let rows = min(GPULayout.procRows, max(1, model.gpuProcIDs.count))   // sized to what is there, no empty tail
        GPUFrame(label: "\u{25C6} ALL PROCESSES USING THE GPU", trailing: "click to select") {
            VStack(spacing: 0) {
                ForEach(0..<rows, id: \.self) { i in
                    Button { if let p = live.value.indices.contains(i) ? live.value[i] : nil { model.onSelect(p.id) } } label: {
                        HStack(spacing: 10) {
                            LiveText(live: live, style: OVTextStyle(size: 12.5, alpha: 0.92), width: 230) { $0.indices.contains(i) ? $0[i].name : "" }
                            LiveText(live: live, style: OVTextStyle(size: 11.5, alpha: 0.5), width: 190) { l in
                                guard l.indices.contains(i), let a = l[i].appName, a != l[i].name else { return "" }
                                return "in \(a)"
                            }
                            Spacer(minLength: 4)
                            LiveText(live: live, style: T.mono12, width: 60) { $0.indices.contains(i) ? GPUText.percent($0[i].percent) : "" }
                        }
                        .frame(height: GPULayout.procRow).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            .frame(height: CGFloat(rows) * GPULayout.procRow, alignment: .top)
        }
    }
}

// MARK: - how to read it

private struct GPUExplainCard: View {
    let model: OverviewModel
    var body: some View {
        GPUFrame(label: "\u{25C6} HOW TO READ IT") {
            line("Busy is how much of the last 2 seconds the GPU had work. It is one number for all cores, so the glowing tiles show that share, not which cores are working.")
            line("The GPU slows down and switches itself off when it has nothing to do, so speed is an average over the time it was awake.")
            line("The GPU shares its memory with the rest of the Mac. It is part of your RAM, and macOS does not say which app owns it.")
            line("This app uses the GPU too: the glowing pictures and rolling numbers are drawn by it. The Calm and Still motion settings use the least.")
            LiveText(live: model.live.gpu, style: OVTextStyle(size: 11.5, alpha: 0.55), width: 520) { s in
                [s.chipText, s.resets.map { $0 == 0 ? "no GPU resets since startup" : "\($0) GPU reset\($0 == 1 ? "" : "s") since startup" }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
            }
        }
    }
    private func line(_ t: String) -> some View {
        Text(t).font(.system(size: 12)).foregroundStyle(.ink(0.62)).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - the Overview card

/// The GPU card of the Overview: the same weight as CPU and Memory. A ring and the big "% busy", one plain sentence, power / speed /
/// memory, and the three biggest users (WindowServer by name, apps as a whole).
struct GPUCard: View {
    let model: OverviewModel
    var body: some View {
        let _ = OVCount.hit("GPUCard")
        let live = model.live.gpu
        let rank = model.live.gpuTop
        Card(label: "\u{25C6} GPU" + (model.gpuCores.map { " \u{00B7} \($0) CORES" } ?? ""),
             help: "Busy share: IOAccelerator Device Utilization. Power: IOReport Energy Model. Speed: IOReport GPU Performance States. Memory: IOAccelerator driver memory. Users: per-process GPU time.") {
            if model.gpuAvailable {
                HStack(spacing: 14) {
                    GPURing(live: live).frame(width: 54, height: 54)
                    VStack(alignment: .leading, spacing: 1) {
                        LiveBigNumber(live: live, size: 38, unit: "% busy") { String(Int($0.busy.rounded())) }
                        LiveText(live: live, style: T.side12L, width: 250) { $0.verdict }
                    }
                }
                HStack(spacing: 14) {
                    chip("Power", live, 70) { $0.watts.map { String(format: "%.1f W", $0) } ?? "\u{2013}" }
                    chip("Speed", live, 92) { $0.freqMHz.map { GPUText.mhz($0) } ?? ($0.busy < 1 ? "resting" : "\u{2013}") }
                    chip("Graphics memory", live, 70) { $0.memInUse.map { GPUText.bytes($0) } ?? "\u{2013}" }
                }
                VStack(spacing: 7) {
                    ForEach(model.rowsGPUTop) { a in
                        Button { model.onSelect(a.id) } label: {
                            HStack(spacing: 8) {
                                AppIcon(path: a.bundlePath)
                                Text(a.name).font(.system(size: 12.5)).foregroundStyle(.ink(0.92)).lineLimit(1)
                                Spacer(minLength: 4)
                                LiveText(live: rank, style: T.mono12, width: 80) { find($0, a.id)?.text ?? "" }
                            }.frame(height: 20).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        .overlay { LiveTip(live: rank) { "\(a.name): \(find($0, a.id)?.text ?? "") of the GPU\'s time. Click to select." + ((find($0, a.id)?.detail).flatMap { $0.isEmpty ? nil : "\n\n" + $0 } ?? "") } }
                    }
                    if model.rowsGPUTop.isEmpty { Text("Nothing is using the GPU right now").font(.system(size: 12)).foregroundStyle(C.dim).frame(maxWidth: .infinity, alignment: .leading) }
                }
                .frame(height: Layout.cpuRows, alignment: .top)
            } else {
                Dash(why: "the GPU could not be read")
            }
        }
    }
    private func chip(_ n: String, _ live: Live<GPUState>, _ w: CGFloat, _ f: @escaping (GPUState) -> String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(n).font(.system(size: 10.5)).foregroundStyle(C.dim).lineLimit(1)
            LiveText(live: live, style: T.chip, width: w, format: f)
        }
    }
}
