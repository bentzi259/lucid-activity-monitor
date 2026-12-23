import AppKit
import SwiftUI
import LucidCore
import LucidDesign
import LucidInsight

/// Overview card: how much room is left, a thin capacity bar, the disk's read and write rate now and the busiest app.
/// Same weight as the CPU and Memory cards. Per-sample text is Core Animation (Live); SwiftUI re-evaluates it only when the
/// space itself changes (at most every 30 s).
struct StorageCard: View {
    let model: StorageModel
    /// The wide arrangement for the two-column and single-column layouts.
    var horizontal = false
    var body: some View {
        let s = model.space
        let big = s.map { StorageText.bigNumber($0.free) }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\u{25C6} STORAGE \u{00B7} \(s.map { StorageText.size($0.total) } ?? "\u{2013}")").font(.system(size: 10.5, weight: .medium, design: .monospaced)).tracking(1.3)
                    .foregroundStyle(.ink(0.55)).lineLimit(1)
                Spacer(minLength: 6)
            }
            if let s, let big {
                let level = StorageStatus.level(s)
                LiveBigNumber(live: model.live.space, unit: "\(big.unit) free of \(StorageText.size(s.total))") { StorageText.bigNumber($0?.free ?? 0).value }
                HStack(spacing: 7) {
                    Circle().fill(StorageTone.level(level)).frame(width: 8, height: 8)
                    Text(StorageStatus.words(level)).font(.system(size: 14, weight: .semibold)).foregroundStyle(.ink(0.85))
                    Spacer(minLength: 4)
                    if let p = StorageText.purgeableLine(s) { Text(StorageText.size(s.purgeable) + " purgeable").font(.system(size: 12)).foregroundStyle(.ink(0.5)).lineLimit(1).help(p + ". " + StorageText.purgeableExplained) }
                }
                CapacityBar(space: s).frame(height: 6)
            } else {
                Text("\u{2013}").font(.system(size: 46, weight: .light)).foregroundStyle(.ink(0.55)).help("The disk could not be read")
            }
            VStack(spacing: 5) {
                HStack {
                    Circle().fill(Color(nsColor: StorageTone.read)).frame(width: 6, height: 6)
                    Text("Read").font(.system(size: 11.5)).foregroundStyle(.ink(0.55))
                    LiveText(live: model.live.rate, style: OVTextStyle(size: 12, weight: .medium, mono: true, alpha: 0.9), width: 80) { $0.map { Fmt.rate($0.read) } ?? "\u{2013}" }
                    Spacer(minLength: 8)
                    Circle().fill(Color(nsColor: StorageTone.write)).frame(width: 6, height: 6)
                    Text("Write").font(.system(size: 11.5)).foregroundStyle(.ink(0.55))
                    LiveText(live: model.live.rate, style: OVTextStyle(size: 12, weight: .medium, mono: true, alpha: 0.9), width: 80) { $0.map { Fmt.rate($0.write) } ?? "\u{2013}" }
                }
                LiveText(live: model.live.busy, style: OVTextStyle(size: 11.5, weight: .medium, mono: true, alpha: 0.7), width: 330) { b in
                    b.map { "SSD busy \(Int($0.percent.rounded()))% \u{00B7} \($0.word)" + ($0.latencyMs.map { String(format: " \u{00B7} %.1f ms", $0) } ?? "") } ?? "SSD busy \u{2013}"
                }
                LiveText(live: model.live.top, style: OVTextStyle(size: 11.5, alpha: 0.55), width: 330) { t in
                    t.first.map { "Busiest: \($0.name) \u{00B7} \(Fmt.rate($0.bytesPerSec))" } ?? "Nothing is using the disk right now"
                }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 15)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .lucidGlassCard(24, flat: OVDiag.flatShots)
        .help("Space: statfs and URLResourceValues, refreshed every 30 s. Read and write: the internal SSD's IOKit counters, every 2 s. The Storage page has the rest.")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Storage")
    }
}

/// Thin used / purgeable / free bar. Static: redrawn only when the space changes.
private struct CapacityBar: View {
    let space: StorageSpace
    var body: some View {
        GeometryReader { g in
            let t = max(1, Double(space.total))
            let used = max(0, Double(space.used) - Double(space.purgeable))
            let purge = Double(min(space.purgeable, space.used))
            HStack(spacing: 1.5) {
                Capsule().fill(Color(nsColor: Tokens.dynamic(dark: 0xA68BFF, light: 0x6A4BD8))).frame(width: max(2, g.size.width * used / t))
                if purge > 0 { Capsule().fill(Color(nsColor: Tokens.gpu).opacity(0.8)).frame(width: max(2, g.size.width * purge / t)) }
                Spacer(minLength: 0)
            }
            .frame(width: g.size.width, alignment: .leading)
            .background(Capsule().fill(Color.ink(0.08)))
            .clipShape(Capsule())
        }
        .accessibilityHidden(true)
    }
}
