import AppKit
import SwiftUI
import LucidCore
import LucidDesign
import LucidInsight

/// The Battery page: charging card, 24 h charge history, chargers seen, health and cycles, apps that used the most
/// energy on battery. Hosted in the content pane like the Overview.
@MainActor
final class BatteryPageController: NSViewController {
    override func loadView() {
        let h = NSHostingView(rootView: BatteryPage(model: BatteryModel.shared))
        h.sizingOptions = []
        view = h
    }
}

struct BatteryPage: View {
    let model: BatteryModel
    var body: some View {
        GeometryReader { geo in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 14) {
                    if model.hasBattery {
                        BatteryHeroCard(model: model, wide: geo.size.width >= HeroMetrics.wideMin, height: HeroMetrics.sceneHeight(wide: geo.size.width >= HeroMetrics.wideMin, pageHeight: geo.size.height))
                        ChargingCard(model: model.card)
                        HistoryCard(model: model)
                        if geo.size.width >= 760 {
                            HStack(alignment: .top, spacing: 14) { ChargersCard(model: model); VStack(spacing: 14) { HealthCard(model: model); EnergyCard(model: model) } }
                        } else {
                            ChargersCard(model: model); HealthCard(model: model); EnergyCard(model: model)
                        }
                    } else {
                        Text("This Mac has no battery.").font(.system(size: 14)).foregroundStyle(.ink(0.6)).padding(.top, 60)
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

private struct BatteryCardFrame<Content: View>: View {
    let label: String
    var trailing: String? = nil
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                BatteryHUDLabel(label)
                Spacer(minLength: 6)
                if let t = trailing { Text(t).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.ink(0.55)).lineLimit(1) }
            }
            content
        }
        .padding(.horizontal, 18).padding(.vertical, 15)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .batteryGlassCard()
    }
}

// MARK: history

private struct HistoryCard: View {
    let model: BatteryModel
    var body: some View {
        let pts = model.history.points
        BatteryCardFrame(label: "\u{25C6} CHARGE \u{00B7} LAST 24 HOURS", trailing: pts.isEmpty ? nil : "\(pts.count) points \u{00B7} 1 per minute") {
            if pts.count < 2 {
                Text("Collecting: the chart fills in as the app runs (one point per minute, kept for 24 hours).")
                    .font(.system(size: 12.5)).foregroundStyle(.ink(0.55)).frame(height: 90, alignment: .center)
            } else {
                ChargeChart(points: pts).frame(height: 130)
                HStack(spacing: 14) {
                    legend(BatteryTone.teal.color, "plugged in")
                    legend(BatteryTone.purple.color, "on battery")
                    Spacer()
                }.font(.system(size: 11)).foregroundStyle(.ink(0.55))
            }
        }
    }
    private func legend(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 5) { Circle().fill(c).frame(width: 7, height: 7); Text(t) }
    }
}

/// Percent over time, drawn as paths (no per-frame work). Line colour follows plugged / unplugged.
struct ChargeChart: View {
    let points: [BatteryHistory.Point]
    var body: some View {
        let t1 = points.last!.t, t0 = t1 - BatteryHistory.window
        Canvas { ctx, size in
            let left: CGFloat = 30, bottom: CGFloat = 16
            let w = size.width - left, h = size.height - bottom
            func x(_ t: Double) -> CGFloat { left + w * CGFloat(max(0, t - t0) / BatteryHistory.window) }
            func y(_ p: Int) -> CGFloat { h * (1 - CGFloat(p) / 100) }
            for g in [0, 50, 100] {
                var line = Path(); line.move(to: CGPoint(x: left, y: y(g))); line.addLine(to: CGPoint(x: size.width, y: y(g)))
                ctx.stroke(line, with: .color(.ink(g == 0 ? 0.18 : 0.08)), lineWidth: 1)
                ctx.draw(Text("\(g)%").font(.system(size: 9.5, design: .monospaced)).foregroundStyle(.ink(0.55)), at: CGPoint(x: 0, y: y(g)), anchor: .leading)
            }
            for (label, hoursAgo) in [("24 h ago", 24.0), ("12 h", 12), ("now", 0)] {
                let tx = t1 - hoursAgo * 3600
                ctx.draw(Text(label).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(.ink(0.55)),
                         at: CGPoint(x: hoursAgo == 0 ? size.width : (hoursAgo == 24 ? left : x(tx)), y: size.height - 6),
                         anchor: hoursAgo == 0 ? .trailing : (hoursAgo == 24 ? .leading : .center))
            }
            // segments of equal plugged state; a gap longer than 5 minutes breaks the line (the app was not running)
            var i = 0
            while i < points.count {
                var j = i
                while j + 1 < points.count, points[j + 1].plugged == points[i].plugged, points[j + 1].t - points[j].t <= 300 { j += 1 }
                let color = points[i].plugged ? BatteryTone.teal.color : BatteryTone.purple.color
                var path = Path(), area = Path()
                for k in i...j {
                    let p = CGPoint(x: x(points[k].t), y: y(points[k].percent))
                    if k == i { path.move(to: p); area.move(to: CGPoint(x: p.x, y: h)); area.addLine(to: p) } else { path.addLine(to: p); area.addLine(to: p) }
                }
                area.addLine(to: CGPoint(x: x(points[j].t), y: h)); area.closeSubpath()
                ctx.fill(area, with: .color(color.opacity(0.14)))
                ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                i = j + 1
            }
        }
    }
}

// MARK: chargers

private struct ChargersCard: View {
    let model: BatteryModel
    var body: some View {
        let list = model.chargers.entries
        BatteryCardFrame(label: "\u{25C6} CHARGERS SEEN", trailing: list.isEmpty ? nil : "\(list.count)") {
            if list.isEmpty {
                Text("No charger seen yet. Plug one in and it appears here.").font(.system(size: 12.5)).foregroundStyle(.ink(0.55))
            }
            ForEach(Array(list.enumerated()), id: \.offset) { i, e in
                if i > 0 { Divider().overlay(.ink(0.06)) }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "powerplug.fill").foregroundStyle(BatteryTone.teal.color).frame(width: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.manufacturer.map { "\(e.name) \u{00B7} \($0.replacingOccurrences(of: " Inc.", with: ""))" } ?? e.name)
                            .font(.system(size: 12.5)).foregroundStyle(.ink(0.9)).lineLimit(1)
                        Text("first seen \(Self.day(e.first)) \u{00B7} last \(Self.day(e.last))").font(.system(size: 11)).foregroundStyle(.ink(0.55))
                    }
                    Spacer(minLength: 6)
                    Text("\(e.watts) W").font(.system(size: 13, weight: .medium, design: .monospaced)).foregroundStyle(.ink(0.8))
                }
            }
        }
    }
    static func day(_ t: Double) -> String {
        let d = Date(timeIntervalSince1970: t)
        if Calendar.current.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        return d.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}

// MARK: health

private struct HealthCard: View {
    let model: BatteryModel
    var body: some View {
        let b = model.latest
        BatteryCardFrame(label: "\u{25C6} HEALTH") {
            VStack(alignment: .leading, spacing: 10) {
                row("heart.fill", "Health", b?.healthPercent.map { "\($0)%" } ?? "\u{2013}", "macOS \u{201C}Maximum Capacity\u{201D}, read with system_profiler at launch and once an hour")
                row("arrow.triangle.2.circlepath", "Cycles", b?.cycleCount.map { c in b?.designCycleCount.map { "\(c) of \($0)" } ?? "\(c)" } ?? "\u{2013}", "Charge cycles used, of the rated number")
                if let c = b?.cycleCount, let d = b?.designCycleCount, d > 0 {
                    ProgressView(value: min(1, Double(c) / Double(d))).tint(BatteryTone.teal.color)
                }
                row("thermometer.medium", "Temperature", b?.temperatureC.map { String(format: "%.1f \u{00B0}C", $0) } ?? "\u{2013}", "Battery temperature")
            }
        }
    }
    private func row(_ icon: String, _ name: String, _ value: String, _ tip: String) -> some View {
        HStack {
            Label(name, systemImage: icon).foregroundStyle(.ink(0.75))
            Spacer()
            Text(value).font(.system(size: 13, weight: .medium, design: .monospaced)).foregroundStyle(.ink(0.9))
        }.font(.system(size: 12.5)).help(tip)
    }
}

// MARK: energy while on battery

private struct EnergyCard: View {
    let model: BatteryModel
    var body: some View {
        let apps = model.topApps
        BatteryCardFrame(label: "\u{25C6} MOST ENERGY ON BATTERY", trailing: model.onBatterySince.map { "since \(Self.time($0))" }) {
            if apps.isEmpty {
                Text(model.latest?.externalConnected == false ? "Collecting: apps appear after a few samples." : "Plugged in. Unplug the Mac and the apps that use the most energy appear here.")
                    .font(.system(size: 12.5)).foregroundStyle(.ink(0.55))
            } else {
                let top = max(apps.first?.wattHours ?? 0, 0.0001)
                ForEach(apps) { a in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(a.name).font(.system(size: 12.5)).foregroundStyle(.ink(0.9)).lineLimit(1)
                            Spacer()
                            Text(a.wattHours < 0.1 ? String(format: "%.0f mWh", a.wattHours * 1000) : String(format: "%.2f Wh", a.wattHours))
                                .font(.system(size: 12, design: .monospaced)).foregroundStyle(.ink(0.6))
                        }
                        GeometryReader { g in
                            Capsule().fill(Color.ink(0.08)).overlay(alignment: .leading) {
                                Capsule().fill(BatteryTone.amber.color.opacity(0.8)).frame(width: max(3, g.size.width * a.wattHours / top))
                            }
                        }.frame(height: 4)
                    }
                }
                Text("Apps' own energy readings added up while unplugged (per-process energy, not the whole Mac).")
                    .font(.system(size: 10.5)).foregroundStyle(.ink(0.55))
            }
        }
    }
    static func time(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }
}
