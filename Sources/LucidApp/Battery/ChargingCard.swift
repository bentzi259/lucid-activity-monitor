import SwiftUI
import LucidCore
import LucidDesign
import LucidInsight

// The charging card. Standalone: give it a `ChargingCardModel`
// (BatteryModel.shared.card) and put it anywhere; it draws its own glass background and shows nothing on a Mac
// without a battery. Small views read only the model fields they show, so a new sample redraws only what changed.

extension BatteryTone {
    /// Dynamic: bright on the dark page, deeper (3:1 or better on the light cards) on the light page.
    @MainActor var color: Color {
        func d(_ dark: UInt32, _ light: UInt32) -> Color { Color(nsColor: Tokens.dynamic(dark: dark, light: light)) }
        switch self {
        case .teal: return d(0x5CD9F2, 0x0A7C99)
        case .green: return d(0x4DE08D, 0x13804A)
        case .amber: return d(0xFFB847, 0xB06800)
        case .red: return d(0xFF6B6B, 0xC8352D)
        case .purple: return d(0xBFB3FF, 0x5A43D6)
        case .lime: return d(0x8CD973, 0x3F8A1F)
        case .grey: return Color.ink(0.55)
        case .white: return Color.ink(1)
        }
    }
}

/// Shot hook only: ImageRenderer cannot draw Liquid Glass, so an offscreen harness swaps in a flat fill.
enum BatteryChrome { @MainActor static var flat = false }

extension View {
    /// Liquid glass plus a faint specular rim, same look as the Overview cards (LucidGlassCard).
    func batteryGlassCard(_ r: CGFloat = 24) -> some View { lucidGlassCard(r, flat: BatteryChrome.flat) }
}

struct BatteryHUDLabel: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text).font(.system(size: 10.5, weight: .medium, design: .monospaced)).tracking(1.3).foregroundStyle(.ink(0.55)).lineLimit(1)
    }
}

struct ChargingCard: View {
    let model: ChargingCardModel
    var body: some View {
        if model.has {
            VStack(alignment: .leading, spacing: 14) {
                ChargingHeader(model: model)
                ChargingHero(model: model)
                ChargingMeterRow(model: model)
                ChargingFlow(model: model)
                ChargingReasons(model: model)
                Divider().overlay(.ink(0.08))
                ChargingFooter(model: model)
            }
            .padding(.horizontal, 18).padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .batteryGlassCard()
            // Only Full motion animates: Calm and Still show new values without any transition.
            .transaction { t in if !model.rich { t.animation = nil } }
        }
    }
}

private struct ChargingHeader: View {
    let model: ChargingCardModel
    var body: some View {
        HStack {
            BatteryHUDLabel("\u{25C6} POWER \u{00B7} CHARGING")
            Spacer()
            Text(model.pill).font(.system(size: 11, weight: .bold, design: .monospaced))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Capsule().fill(model.tone.color.opacity(0.18)))
                .overlay(Capsule().strokeBorder(model.tone.color.opacity(0.5)))
                .foregroundStyle(model.tone.color)
        }
    }
}

private struct ChargingHero: View {
    let model: ChargingCardModel
    var body: some View {
        HStack(spacing: 18) {
            BatteryGlyph(model: model)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(model.percent)").font(.system(size: 44, weight: .light)).monospacedDigit().foregroundStyle(.ink(1))
                        .contentTransition(model.rich ? .numericText() : .identity)
                    Text("%").font(.system(size: 20, weight: .light)).foregroundStyle(.ink(0.6))
                    Text(model.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(.ink(1)).padding(.leading, 6).lineLimit(1)
                }
                Text(model.sub).font(.system(size: 13)).foregroundStyle(.ink(0.65)).fixedSize(horizontal: false, vertical: true)
                if let t = model.intake {
                    Text(t).font(.system(size: 12.5, weight: .medium)).foregroundStyle(model.tone.color).fixedSize(horizontal: false, vertical: true)
                        .help("Battery voltage x current; %/h is the share of the battery's full capacity gained per hour at this rate")
                }
            }
            Spacer(minLength: 0)
        }
    }
}

struct BatteryGlyph: View {
    let model: ChargingCardModel
    var body: some View {
        let color = model.tone.color
        HStack(spacing: 3) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 11).strokeBorder(.ink(0.55), lineWidth: 2.5)
                GeometryReader { g in
                    RoundedRectangle(cornerRadius: 7)
                        .fill(LinearGradient(colors: [color.opacity(0.95), color.opacity(0.6)], startPoint: .top, endPoint: .bottom))
                        .frame(width: max(8, (g.size.width - 10) * CGFloat(model.percent) / 100))
                        .padding(5).shadow(color: color.opacity(0.6), radius: 8)
                        .animation(model.rich ? .spring(duration: 0.45, bounce: 0.15) : nil, value: model.percent)
                }
                if model.showBolt {
                    Image(systemName: "bolt.fill").font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.5), radius: 2).frame(maxWidth: .infinity)
                        .symbolEffect(.bounce, options: .nonRepeating, value: model.rich ? model.showBolt : false)
                        // One bounce when charging starts, never a repeating pulse: a forever-running SwiftUI effect re-renders
                        // the whole hosting page every display frame (about 6% → 24% of a core on the Overview).
                }
            }.frame(width: 92, height: 46)
            RoundedRectangle(cornerRadius: 2).fill(.ink(0.55)).frame(width: 5, height: 16)
        }
    }
}

private struct ChargingMeterRow: View {
    let model: ChargingCardModel
    var body: some View {
        if let m = model.meter { SpeedMeter(fraction: m, idle: model.idleMeter, rich: model.rich) }
    }
}

/// Tortoise to hare. The marks sit at the slow/normal and normal/fast thresholds on a 0...`meterMaxC` C-rate scale.
struct SpeedMeter: View {
    let fraction: Double
    /// Where the bar would be with an idle Mac; a marker, drawn only when it is ahead of the bar.
    var idle: Double? = nil
    var rich = false
    private var slowEnd: Double { BatteryRules.normalC / BatteryRules.meterMaxC }
    private var fastStart: Double { BatteryRules.fastC / BatteryRules.meterMaxC }
    var body: some View {
        let amber = BatteryTone.amber.color, teal = BatteryTone.teal.color, green = BatteryTone.green.color
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "tortoise.fill").foregroundStyle(.ink(0.55))
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(LinearGradient(colors: [amber.opacity(0.35), teal.opacity(0.35), green.opacity(0.45)], startPoint: .leading, endPoint: .trailing))
                        Capsule().fill(LinearGradient(colors: [amber, teal, green], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(9, g.size.width * min(1, fraction))).shadow(color: green.opacity(0.5), radius: 6)
                            .animation(rich ? .spring(duration: 0.45, bounce: 0.15) : nil, value: fraction)
                        ForEach([slowEnd, fastStart], id: \.self) { f in
                            Rectangle().fill(.black.opacity(0.45)).frame(width: 2).offset(x: g.size.width * f - 1)
                        }
                        if let i = idle {
                            Capsule().fill(.ink(0.9)).frame(width: 3, height: 15).offset(x: g.size.width * min(1, i) - 1.5)
                                .help("Where charging would be if the Mac were idle")
                        }
                    }
                }.frame(height: 9)
                Image(systemName: "hare.fill").foregroundStyle(green)
            }.font(.system(size: 15))
            GeometryReader { g in
                let w = g.size.width - 52
                HStack(spacing: 0) {
                    Text("SLOW").frame(width: w * slowEnd, alignment: .center)
                    Text("NORMAL").frame(width: w * (fastStart - slowEnd), alignment: .center)
                    Text("FAST").frame(width: w * (1 - fastStart), alignment: .center)
                }.padding(.leading, 26)
            }.frame(height: 12)
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced)).foregroundStyle(.ink(0.55))
            if idle != nil {
                Text("\u{2502} marks where it would be if the Mac were idle").font(.system(size: 10.5)).foregroundStyle(.ink(0.5))
            }
        }
    }
}

private struct ChargingFlow: View {
    let model: ChargingCardModel
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(model.flow.enumerated()), id: \.offset) { i, f in
                if i > 0 { Image(systemName: "arrow.right").font(.system(size: 11, weight: .bold)).foregroundStyle(.ink(0.55)).padding(.horizontal, 8).padding(.top, 4) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(f.value).font(.system(size: 15, weight: .medium, design: .monospaced)).foregroundStyle(f.tone.color)
                        .contentTransition(model.rich ? .numericText() : .identity)
                    Text(f.label).font(.system(size: 10.5)).foregroundStyle(.ink(0.5)).lineLimit(2)
                }.help(f.tip)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct ChargingReasons: View {
    let model: ChargingCardModel
    var body: some View {
        ForEach(Array(model.reasons.enumerated()), id: \.offset) { _, r in
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: r.symbol).foregroundStyle(r.tone.color).font(.system(size: 14)).frame(width: 18)
                Text(r.text).font(.system(size: 12.5)).foregroundStyle(.ink(0.85)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(r.tone.color.opacity(0.10)))
        }
    }
}

private struct ChargingFooter: View {
    let model: ChargingCardModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let ch = model.charger {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Label { Text(ch.name).foregroundStyle(.ink(0.85)).lineLimit(1).fixedSize() } icon: { Image(systemName: "powerplug.fill").foregroundStyle(BatteryTone.teal.color) }
                        Text("\u{00B7} " + ch.electrical).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.ink(0.5)).lineLimit(1)
                            .help("Voltage and current the charger announces")
                        Spacer(minLength: 0)
                    }
                    if let v = ch.verdict {
                        Text(v).foregroundStyle((ch.verdictOK ? BatteryTone.teal : BatteryTone.amber).color)
                            .fixedSize(horizontal: false, vertical: true).padding(.leading, 26)
                    }
                }.font(.system(size: 12.5))
            }
            HStack(spacing: 18) {
                if let h = model.health { Label(h, systemImage: "heart.fill").help("macOS \u{201C}Maximum Capacity\u{201D} (System Settings > Battery)") }
                if let c = model.cycles { Label(c, systemImage: "arrow.triangle.2.circlepath").help("Charge cycles used, of the rated number") }
                if let t = model.temperature { Label(t, systemImage: "thermometer.medium").help("Battery temperature") }
            }.font(.system(size: 12)).foregroundStyle(.ink(0.75)).labelStyle(.titleAndIcon)
        }
    }
}
