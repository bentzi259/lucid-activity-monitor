import AppKit
import SwiftUI
import LucidCore
import LucidDesign
import LucidInsight

/// The Fans page (sidebar > Resources > Fans, Macs with fans only): the Cooling card, a larger 10-minute trace,
/// each fan's numbers, and a plain explanation of what the words mean. Hosted in the content pane like the Battery page.
@MainActor
final class FansPageController: NSViewController {
    let model: OverviewModel
    let hero: FansHeroModel
    init(model: OverviewModel) { self.model = model; hero = FansHeroModel(live: model.live.cooling); super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }
    override func loadView() {
        let h = NSHostingView(rootView: FansPage(model: model, hero: hero))
        h.sizingOptions = []
        view = h
    }
}

/// The 10-minute trace; while the fans have not moved it collapses to one line instead of an empty chart.
struct FanTraceCard<C: View>: View {
    let model: OverviewModel
    let content: () -> C
    @State private var gate: HistoryActivityGate
    init(model: OverviewModel, content: @escaping () -> C) {
        self.model = model; self.content = content
        _gate = State(initialValue: HistoryActivityGate(live: model.live.fanHist) { $0.count >= HeroMetrics.sparkMinSamples && ($0.max() ?? 0) > 0.02 })
    }
    var body: some View {
        if gate.active { content() }
        else {
            HStack(spacing: 8) {
                Text("\u{25C6} FAN SPEED").font(.system(size: 10.5, weight: .medium, design: .monospaced)).tracking(1.3).foregroundStyle(.ink(0.55))
                Text("No fan movement recorded in the last 10 minutes").font(.system(size: 12)).foregroundStyle(.ink(0.6))
                Spacer()
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .lucidGlassCard(24, flat: OVDiag.flatShots)
        }
    }
}

struct FansPage: View {
    let model: OverviewModel
    let hero: FansHeroModel
    var body: some View {
        GeometryReader { geo in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 14) {
                    if model.hasFans {
                        FansHeroCard(model: hero, wide: geo.size.width >= HeroMetrics.wideMin, height: HeroMetrics.sceneHeight(wide: geo.size.width >= HeroMetrics.wideMin, pageHeight: geo.size.height))
                        if geo.size.width >= 820 {
                            HStack(alignment: .top, spacing: 14) {
                                VStack(spacing: 14) { CoolingCard(model: model); explain }.frame(width: 372)
                                VStack(spacing: 14) { trace; perFan }.frame(maxWidth: .infinity)
                            }.fixedSize(horizontal: false, vertical: true)
                        } else {
                            CoolingCard(model: model); trace; perFan; explain
                        }
                    } else {
                        Text("No fans \u{2014} this Mac cools silently.").font(.system(size: 14)).foregroundStyle(.ink(0.6)).padding(.top, 60)
                    }
                }
                .padding(.horizontal, HeroMetrics.pageInset).padding(.top, 14).padding(.bottom, 26)
                .frame(width: geo.size.width)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
        .background { PageBackdrop() }
    }

    private func fanFrame<C: View>(_ label: String, trailing: String? = nil, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(label).font(.system(size: 10.5, weight: .medium, design: .monospaced)).tracking(1.3).foregroundStyle(.ink(0.55)).lineLimit(1)
                Spacer(minLength: 6)
                if let t = trailing { Text(t).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.ink(0.55)).lineLimit(1) }
            }
            content()
        }
        .padding(.horizontal, 18).padding(.vertical, 15)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .lucidGlassCard(24, flat: OVDiag.flatShots)
    }

    private var trace: some View { FanTraceCard(model: model, content: traceCard) }
    private func traceCard() -> some View { traceFrame }
    private var traceFrame: some View {
        fanFrame("\u{25C6} FAN SPEED \u{00B7} LAST 10 MINUTES", trailing: "share of the top speed") {
            LiveSparkline(live: model.live.fanHist, color: FanTone.sky, capacity: OverviewModel.fanHistLen, fixedMax: 1,
                          label: "Fan speed as a share of the top speed, last 10 minutes", height: 120).frame(height: 120)
            HStack {
                Text("idle").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.ink(0.55))
                Spacer()
                Text("top speed").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.ink(0.55))
            }
        }
    }

    private var perFan: some View {
        fanFrame("\u{25C6} EACH FAN") {
            let live = model.live.cooling
            ForEach(0..<max(1, model.fanCount), id: \.self) { i in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Fan \(i + 1)").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.ink(0.92))
                        Spacer()
                        LiveText(live: live, style: OVTextStyle(size: 12, weight: .medium, mono: true, alpha: 0.92, align: .right), width: 110) {
                            $0.fans.indices.contains(i) ? "\(CoolingText.rpm($0.fans[i].actual)) rpm" : ""
                        }
                    }
                    FanBar(live: live, index: i).frame(height: 6)
                    LiveText(live: live, style: OVTextStyle(size: 11, mono: true, alpha: 0.55), width: 460) { s in
                        guard s.fans.indices.contains(i) else { return "" }
                        let f = s.fans[i]
                        return "idle \(CoolingText.rpm(f.min)) \u{00B7} top \(CoolingText.rpm(f.max))" + (f.target.map { " \u{00B7} macOS asks for \(CoolingText.rpm($0))" } ?? "")
                    }
                }
            }
        }
    }

    private var explain: some View {
        fanFrame("\u{25C6} HOW TO READ IT") {
            Text("Effort is where a fan sits between its idle speed and its top speed. Up to 10% is idle, up to 60% working, above 60% working hard, and from 95% of the top speed the fans are at maximum.")
                .font(.system(size: 12)).foregroundStyle(.ink(0.7)).fixedSize(horizontal: false, vertical: true)
            Text("The apps named are the busiest by CPU right now. Heat can also come from the GPU and the Neural Engine, so this is a hint, not a cause. macOS slows the chip down only when its thermal state reaches \u{201C}serious\u{201D}; before that the fans are the whole response.")
                .font(.system(size: 12)).foregroundStyle(.ink(0.55)).fixedSize(horizontal: false, vertical: true)
        }
    }
}
