import SwiftUI
import LucidCore
import LucidDesign

/// The speed block on the Network page: the last result, the one before it, and a "Test now" button.
struct SpeedCard: View {
    let model: SpeedTestController
    var now: Date = Date()
    /// Narrow page: the block sits beside the headline, so the comparison line is left out.
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("SPEED").font(.system(size: TypeScale.labelSize, weight: .medium, design: .monospaced)).foregroundStyle(.ink(0.55))
                Spacer(minLength: 4)
                if model.state == .running {
                    ProgressView().controlSize(.mini)
                    Text("Testing\u{2026} up to 10 s").font(.system(size: 11)).foregroundStyle(.ink(0.7)).lineLimit(1)
                } else {
                    Button("Test now") { model.runNow() }
                        .controlSize(.small).disabled(!model.online)
                        .accessibilityLabel("Test network speed now")
                }
            }
            if let r = model.latest { result(r) } else if model.state != .running {
                Text("No test yet.").font(.system(size: 12)).foregroundStyle(.ink(0.62))
            }
            if case .failed = model.state {
                Text("The test did not finish. Try again.").font(.system(size: 11)).foregroundStyle(HeroTone.caution).fixedSize(horizontal: false, vertical: true)
            }
            Text("Uses Apple\u{2019}s test servers. Sends nothing about you.").font(.system(size: 10.5)).foregroundStyle(.ink(0.5)).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func result(_ r: SpeedResult) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            figure(arrow: "\u{25BC}", r.downMbps, label: "download")
            figure(arrow: "\u{25B2}", r.upMbps, label: "upload")
            Spacer(minLength: 0)
        }
        if let w = SpeedFormat.responsiveness(r.rpm) {
            Text(w).font(.system(size: 12, weight: .medium)).foregroundStyle(.ink(0.88)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        Text(Self.detail(r, now: now)).font(.system(size: 11)).foregroundStyle(.ink(0.6)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        if !compact, let p = model.results.dropFirst().first {
            Text(Self.before(p, now: now)).font(.system(size: 11)).foregroundStyle(.ink(0.5)).lineLimit(1)
        }
    }

    private func figure(arrow: String, _ mbps: Double?, label: String) -> some View {
        let s = SpeedFormat.speed(mbps)
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(arrow).font(.system(size: 9)).foregroundStyle(.ink(0.5))
            HeroNumber(text: s.value, size: 24)
            Text(s.unit).font(.system(size: 11)).foregroundStyle(.ink(0.62))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(SpeedFormat.speedText(mbps))")
    }

    static func detail(_ r: SpeedResult, now: Date) -> String {
        [SpeedFormat.ago(r.date, now: now), SpeedFormat.interfaceText(kind: r.interfaceKind, name: r.interfaceName), SpeedFormat.data(r.bytes).map { "\($0) used" }]
            .compactMap { $0 }.joined(separator: " \u{00B7} ")
    }
    static func before(_ p: SpeedResult, now: Date) -> String {
        "Before: \(SpeedFormat.speedText(p.downMbps)) down, \(SpeedFormat.speedText(p.upMbps)) up (\(SpeedFormat.ago(p.date, now: now)))"
    }
}
