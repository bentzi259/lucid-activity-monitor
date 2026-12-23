import AppKit
import SwiftUI
import LucidCore
import LucidInsight

/// Battery hero: a glass cell lit to the charge %, a worn segment beyond the health %, the charger puck feeding the Mac straight along a rail
/// and/or the cell, the cell feeding the Mac when it drains. Every number comes from the battery telemetry the charging card already uses.
@MainActor
final class BatteryScene: HeroScene {
    private var tgtLit = 0.0, curLit = 0.0, usable = 1.0
    private var tgtF = BatteryHeroMap.Flow(direct: 0, intoCell: 0, outOfCell: 0)
    private var d = [0.0, 0.0, 0.0], tgtD = [0.0, 0.0, 0.0]
    private var tgtLoad = 0.0, curLoad = 0.0
    private var plugged = false
    private var fillRGB = SIMD3<Float>(0.30, 0.92, 0.70)
    private var phase = 0.0
    private(set) var has = false
    override var labels: [HeroLabel] {
        guard has else { return [] }
        func w(_ v: Double) -> String { BatteryText.watts(v) }
        var out: [HeroLabel] = []
        let amber = NSColor(srgbRed: 1, green: 0.74, blue: 0.28, alpha: 1), cyan = NSColor(srgbRed: 0.3, green: 0.85, blue: 1, alpha: 1)
        if tgtF.direct >= 0.05 { out.append(HeroLabel(text: "\(w(tgtF.direct)) to the Mac", p: SIMD3(0.2, 0.04, 1.0), color: amber)) }
        if tgtF.intoCell >= 0.05 { out.append(HeroLabel(text: "\(w(tgtF.intoCell)) charging", p: SIMD3(-1.3, 0.04, 1.0), color: cyan)) }
        if tgtF.outOfCell >= 0.05 { out.append(HeroLabel(text: "\(w(tgtF.outOfCell)) from battery", p: SIMD3(1.0, 0.04, 1.0), color: cyan)) }
        return out
    }

    func apply(_ b: BatterySnapshot?, power: SmoothedPower?, state: BatteryState?) {
        guard let b else { has = false; changed(); return }
        has = true; plugged = b.externalConnected
        tgtLit = BatteryHeroMap.lit(percent: b.percent, health: b.healthPercent); usable = BatteryHeroMap.usable(health: b.healthPercent)
        let p = power ?? .raw(b)
        tgtF = BatteryHeroMap.flow(plugged: b.externalConnected, wallW: p.wallW, loadW: p.loadW, batteryW: p.batteryW)
        tgtD = [HeroFlow.density(watts: tgtF.direct), HeroFlow.density(watts: tgtF.intoCell), HeroFlow.density(watts: tgtF.outOfCell)]
        tgtLoad = BatteryHeroMap.loadGlow(loadW: p.loadW)
        fillRGB = b.externalConnected ? SIMD3(0.30, 0.92, 0.70) : (b.percent <= 20 ? SIMD3(1.0, 0.50, 0.40) : SIMD3(0.62, 0.52, 1.0))
        changed()
    }
    override var source: String { Self.msl }
    override var hx: Double { 2.3 }
    override var hz: Double { 1.2 }
    override var particleVerts: Int { 3 * 64 * 3 }
    override var particlesOn: Bool { has && d.contains { $0 > 0.003 } }
    override var busy: Bool { particlesOn }
    override var animating: Bool { abs(curLit - tgtLit) > 0.002 || abs(curLoad - tgtLoad) > 0.004 || zip(d, tgtD).contains { abs($0 - $1) > 0.004 } }
    override func settle() { curLit = tgtLit; curLoad = tgtLoad; d = tgtD }
    override func step(dt: Double, ambient: Double) {
        let e = min(1, dt * 3)
        curLit += (tgtLit - curLit) * e; curLoad += (tgtLoad - curLoad) * e
        for i in 0..<3 { d[i] += (tgtD[i] - d[i]) * e }
        phase = (phase + dt * HeroFlow.speed(d.max() ?? 0) * ambient).truncatingRemainder(dividingBy: 1000)
    }
    override func fill(_ u: inout [Float]) {
        u[16] = Float(curLit); u[17] = Float(usable); u[18] = fillRGB.x; u[19] = fillRGB.y; u[20] = fillRGB.z; u[21] = plugged ? 1 : 0; u[22] = has ? 1 : 0
        u[24] = Float(d[0]); u[25] = Float(d[1]); u[26] = Float(d[2]); u[27] = Float(phase); u[28] = Float(curLoad)
        u[32] = 0.30; u[33] = 0.85; u[34] = 1.0; u[35] = 1.0; u[36] = 0.74; u[37] = 0.28
    }
    override func geometry(size: CGSize) -> (R: Double, ctr: CGPoint) {
        let wide = size.width >= 800
        if !wide && size.width < size.height * 1.8 {
            return (min(Double(size.width) * 0.84 / (2 * hx + 0.3), Double(size.height) * 0.42), CGPoint(x: size.width * 0.5, y: size.height * 0.56))
        }
        let R = min(Double(size.width) * (wide ? 0.80 : 0.88) / (2 * hx + 0.3), Double(size.height) * 0.40)
        return (R, CGPoint(x: size.width * 0.5, y: size.height * (wide ? 0.68 : 0.64)))
    }
    override func anchors() -> [(slot: Int, p: SIMD3<Double>, radius: Double)] {
        [(0, SIMD3(-1.95, 0.1, 0.72), 40), (1, SIMD3(1.95, 0.2, 0.72), 40), (2, SIMD3(-0.3, 0.44, -0.2), 70), (3, SIMD3(1.05, 0.44, -0.2), 40)]
    }

    static let msl = """
    constant int NP = 64;
    constant float X0 = -1.05, CL = 2.4, CZ = -0.2, RZ = 0.72;
    float4 sceneObjects(constant float *u, float3 ro, float3 rd, float tmax, bool refl) {
        float4 cs[16]; float ts[16]; int n = 0; float th;
        float lit = u[16], usable = u[17]; float3 fc = float3(u[18], u[19], u[20]);
        float3 shell = float3(0.62, 0.82, 0.95);
        th = 1e9; PUSH(glassBox(u, ro, rd, float3(0.15, 0.44, CZ), float3(1.2, 0.44, 0.5), shell, 0.07, 0.0, tmax, th), th)
        float xs = X0 + 0.07, span = CL - 0.14;
        float lenF = span * lit;
        if (lenF > 0.02) { th = 1e9; PUSH(dimC(glassBox(u, ro, rd, float3(xs + lenF * 0.5, 0.44, CZ), float3(lenF * 0.5, 0.37, 0.43), fc, 0.60, 0.55, tmax, th), dimK(u, 2)), th) }
        float wStart = xs + span * usable, wLen = xs + span - wStart;
        if (wLen > 0.02) { th = 1e9; PUSH(dimC(glassBox(u, ro, rd, float3(wStart + wLen * 0.5, 0.44, CZ), float3(wLen * 0.5, 0.37, 0.43), float3(0.55, 0.58, 0.66), 0.40, 0.0, tmax, th), dimK(u, 3)), th) }
        th = 1e9; PUSH(glassBox(u, ro, rd, float3(1.47, 0.36, CZ), float3(0.07, 0.16, 0.20), float3(0.75, 0.80, 0.90), 0.40, 0.0, tmax, th), th)
        float3 cc = float3(u[32], u[33], u[34]); float pl = u[21];
        th = 1e9; PUSH(dimC(glassCyl(u, ro, rd, float3(-1.95, 0.0, RZ), 0.30, 0.15, cc, 0.25 + 0.75 * pl, tmax, th), dimK(u, 0)), th)
        th = 1e9; PUSH(dimC(glassCyl(u, ro, rd, float3(-1.95, 0.0, RZ), 0.17, 0.19, cc, 0.3 + 0.7 * pl, tmax, th), dimK(u, 0)), th)
        float3 lc = float3(u[35], u[36], u[37]); float lg = u[28];
        th = 1e9; PUSH(dimC(glassBox(u, ro, rd, float3(1.95, 0.2, RZ), float3(0.2), lc, 0.50, 0.25 + 0.6 * lg, tmax, th), dimK(u, 1)), th)
        th = 1e9; PUSH(dimC(glassBox(u, ro, rd, float3(1.95, 0.2, RZ), float3(0.11), mix(lc, float3(1.0), 0.5), 0.95, 0.2 + 1.0 * lg, tmax, th), dimK(u, 1)), th)
        return compose(cs, ts, n);
    }
    inline float segD(float2 p, float2 a, float2 b) { float2 ab = b - a; float s = clamp(dot(p - a, ab) / dot(ab, ab), 0.0, 1.0); return length(p - a - ab * s); }
    float4 strip(float2 p, float2 a, float2 b, float hw, float3 col, float flow, float pxu) {
        float d = segD(p, a, b);
        float body = smoothstep(hw, hw * 0.3, d) * (0.16 + 0.34 * flow);
        float line = smoothstep(1.3 * pxu, 0.1 * pxu, fabs(d - hw)) * (0.28 + 0.3 * flow);
        float glow = exp(-d / (hw * 2.5)) * 0.10 * flow;
        float al = clamp(body + line + glow, 0.0, 1.0);
        return float4(mix(float3(0.8, 0.85, 1.0), col, 0.5 + 0.5 * flow) * al, al);
    }
    float4 planeLayer(constant float *u, float2 p, float t, float pxu) {
        float4 acc = float4(0);
        float3 amber = float3(1.0, 0.80, 0.40), fc = float3(u[18], u[19], u[20]);
        acc = over(strip(p, float2(-1.72, RZ), float2(1.78, RZ), 0.05, amber, max(u[24], u[26]), pxu), acc);
        acc = over(strip(p, float2(-0.85, RZ), float2(-0.85, 0.31), 0.04, fc, u[25], pxu), acc);
        acc = over(strip(p, float2(0.65, 0.31), float2(0.65, RZ), 0.04, fc, u[26], pxu), acc);
        float g = exp(-length((p - float2(-1.95, RZ)) * float2(0.8, 1.0)) * 2.6) * 0.20 * u[21];
        acc = over(float4(float3(u[32], u[33], u[34]) * g, g), acc);
        float g2 = exp(-length(p - float2(1.95, RZ)) * 2.8) * 0.18 * u[28];
        acc = over(float4(float3(u[35], u[36], u[37]) * g2, g2), acc);
        return acc;
    }
    vertex PV hp_vs(uint vid [[vertex_id]], constant float *u [[buffer(0)]]) {
        uint stream = vid / uint(NP * 3); uint rest = vid % uint(NP * 3); uint pi = rest / 3; uint tl = rest % 3;
        float fi = float(pi) + 1.0 + 200.0 * float(stream);
        float h1 = h11(fi * 1.37), h2 = h11(fi * 2.71 + 9.3), h4 = h11(fi * 5.17 + 1.3), h5 = h11(fi * 7.77 + 2.2);
        float den = u[24 + int(stream)];
        float f = fract(h1 + u[27]) - float(tl) * 0.035;
        float alive = saturate((den - h2) * 10.0);
        float lat = (h4 - 0.5) * 0.05;
        float3 p; float3 col = float3(1.0, 0.86, 0.5);
        if (stream == 0) {
            p = float3(mix(-1.72, 1.76, f), 0.04 + 0.03 * h5, RZ + lat);
        } else if (stream == 1) {
            float d = f * 1.57; col = float3(u[18], u[19], u[20]);
            if (d < 0.85) p = float3(-1.72 + d, 0.04, RZ + lat);
            else if (d < 1.27) p = float3(-0.85 + lat, 0.04, RZ - (d - 0.85));
            else { float e = d - 1.27; p = float3(-0.85 + e + lat, 0.04 + e * 1.2, 0.31 - e * 0.6); }
        } else {
            float d = f * 1.82; col = float3(u[18], u[19], u[20]);
            if (d < 0.3) { float e = 0.3 - d; p = float3(0.65 + lat, 0.04 + e * 1.2, 0.31 - e * 0.6); }
            else if (d < 0.72) p = float3(0.65 + lat, 0.04, 0.31 + (d - 0.3));
            else p = float3(0.65 + (d - 0.72), 0.04, RZ + lat);
        }
        float fade = smoothstep(0.0, 0.1, f) * smoothstep(1.0, 0.84, f);
        float tail = tl == 0 ? 1.0 : (tl == 1 ? 0.55 : 0.28);
        float a = f < 0.0 ? 0.0 : alive * fade * tail * (0.65 + 0.35 * h1) * u[22];
        return mkP(u, p, col, a, (3.0 + 3.0 * h4) * (tl == 0 ? 1.0 : (tl == 1 ? 0.8 : 0.6)));
    }
    """
}

struct BatteryHeroCard: View {
    let model: BatteryModel
    let wide: Bool
    var height: CGFloat? = nil
    @State private var hover = HeroHover()
    var body: some View { make() }
    private func make() -> PageHeroCard {
        let b = model.latest, c = model.content
        let p = model.power
        let flow = b.map { BatteryHeroMap.flow(plugged: $0.externalConnected, wallW: p?.wallW, loadW: p?.loadW, batteryW: p?.batteryW ?? $0.batteryWatts) }
        var rows: [HeroRow] = []
        let w: (Double) -> String = { BatteryText.watts($0) }
        let cy = Color(red: 0.3, green: 0.85, blue: 1), am = Color(red: 1, green: 0.74, blue: 0.28), gr = Color(red: 0.28, green: 0.96, blue: 0.6)
        if let b {
            rows.append(HeroRow(id: 0, title: "Charger", value: !b.externalConnected ? "Unplugged" : (p?.wallW.map { w($0) + ($0 > 0 && b.adapter != nil ? " of \(b.adapter!.watts) W" : "") } ?? b.adapter.map { "up to \($0.watts) W" } ?? "\u{2014}"), color: cy))
            rows.append(HeroRow(id: 1, title: "System draw", value: p?.loadW.map(w) ?? "\u{2014}", color: am))
            let into = flow.map { $0.intoCell } ?? 0, out = flow.map { $0.outOfCell } ?? 0
            rows.append(HeroRow(id: 2, title: out > into ? "Out of battery" : "Into battery", value: w(out > into ? out : into), color: gr))
        }
        let statLine = b.map { [$0.healthPercent.map { "\($0)% health" }, $0.cycleCount.map { "\($0) cycles" }, c?.temperature].compactMap { $0 }.joined(separator: " \u{00B7} ") }
        return PageHeroCard(label: "\u{25C6} BATTERY", trailing: b?.healthPercent.map { "\($0)% health" }, wide: wide, big: b.map { "\($0.percent)" } ?? "\u{2014}", unit: "%",
                     sub: c?.title ?? "No battery data", hint: "light = charge, grey = worn", rows: rows, stats: statLine,
                     verdict: c.map { HeroVerdict(title: $0.pill.capitalized, color: $0.tone.color, body: $0.sub) },
                     scene: model.heroScene, hover: hover, height: height, wowHero: .battery,
                     wowDescribe: { [model] hit in WowExplain.battery(slot: hit.slot, snapshot: model.latest) })
    }
}
