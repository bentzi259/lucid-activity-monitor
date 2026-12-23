import AppKit
import SwiftUI
import LucidCore
import LucidInsight

/// Fans hero: twin crystal turbines whose blades turn at the apparent speed of the real rpm (FanMotion), an rpm arc on the 0 to max scale,
/// teal airflow, and the CPU die block with heat haze scaled by its temperature. Fans off (< 100 rpm): still turbines.
@MainActor
final class FansScene: HeroScene {
    static let teal = SIMD3<Float>(0.28, 0.88, 0.82), warm = SIMD3<Float>(1.0, 0.70, 0.30)
    private var count = 0
    private var tgtRpm = [0.0, 0.0], curRpm = [0.0, 0.0], maxRpm = [FanMotion.referenceMaxRPM, FanMotion.referenceMaxRPM]
    private var rot = [0.0, 0.0]
    private var tgtHeat = 0.0, curHeat = 0.0
    private var airPhase = 0.0, airDen = 0.0, tgtAir = 0.0
    override var labels: [HeroLabel] {
        (0..<max(1, count)).map { i in
            HeroLabel(text: tgtRpm[i] < 100 ? "Off" : "\(CoolingText.rpm(tgtRpm[i])) rpm", p: SIMD3(i == 0 ? -1.25 : 1.25, 2.12, -0.25), color: NSColor(srgbRed: 0.28, green: 0.88, blue: 0.82, alpha: 1))
        }
    }
    var anyOn: Bool { count > 0 && curRpm.prefix(max(1, count)).contains { $0 >= 100 } }

    func apply(_ s: CoolingState) {
        count = min(2, s.fans.count)
        for i in 0..<2 {
            if i < s.fans.count { tgtRpm[i] = s.fans[i].actual; maxRpm[i] = s.fans[i].max > 0 ? s.fans[i].max : FanMotion.referenceMaxRPM }
            else { tgtRpm[i] = 0 }
        }
        tgtHeat = FansHeroMap.heat(dieC: s.dieTempC)
        tgtAir = FansHeroMap.airDensity(rpm: s.rpm, ratio: s.ratioOfMax)
        changed()
    }
    override var source: String { Self.msl }
    override var hx: Double { 2.15 }
    override var hz: Double { 1.2 }
    override var particleVerts: Int { 2 * 70 * 3 }
    override var particlesOn: Bool { anyOn && airDen > 0.003 }
    override var busy: Bool { anyOn }
    override var animating: Bool { abs(curHeat - tgtHeat) > 0.004 || abs(airDen - tgtAir) > 0.004 || zip(curRpm, tgtRpm).contains { abs($0 - $1) > 8 } }
    override func settle() { curRpm = tgtRpm; curHeat = tgtHeat; airDen = tgtAir }
    override func step(dt: Double, ambient: Double) {
        let e = min(1, dt * 2.5)
        for i in 0..<2 {
            curRpm[i] += (tgtRpm[i] - curRpm[i]) * e; if abs(curRpm[i] - tgtRpm[i]) < 1 { curRpm[i] = tgtRpm[i] }
            rot[i] = FansHeroMap.advance(angle: rot[i], rpm: curRpm[i], dt: dt * ambient)
        }
        curHeat += (tgtHeat - curHeat) * min(1, dt * 1.5); airDen += (tgtAir - airDen) * e
        airPhase = (airPhase + dt * ambient * FanMotion.airSpeed(effort: airDen) / 150 * 0.7).truncatingRemainder(dividingBy: 1000)
    }
    override func fill(_ u: inout [Float]) {
        u[16] = Float(count)
        for i in 0..<2 {
            let on = curRpm[i] >= 100, ratio = curRpm[i] / maxRpm[i], b = 17 + 8 * i
            u[b] = Float(rot[i]); u[b + 1] = Float(ratio); u[b + 2] = Float(FanMotion.blurPitches(ratioOfMax: on ? ratio : 0)); u[b + 3] = on ? 1 : 0
            u[b + 4] = Float(on ? FansHeroMap.arc(rpm: curRpm[i], max: maxRpm[i]) : 0)
        }
        u[40] = Float(curHeat); u[42] = Float(airPhase); u[43] = Float(airDen)
        u[48] = Self.teal.x; u[49] = Self.teal.y; u[50] = Self.teal.z; u[51] = Self.warm.x; u[52] = Self.warm.y; u[53] = Self.warm.z
    }
    override func geometry(size: CGSize) -> (R: Double, ctr: CGPoint) {
        let wide = size.width >= 800
        if !wide && size.width < size.height * 1.8 {
            return (min(Double(size.width) * 0.90 / (2 * hx + 0.5), Double(size.height) * 0.42), CGPoint(x: size.width * 0.5, y: size.height * 0.56))
        }
        let R = min(Double(size.width) * (wide ? 0.80 : 0.88) / (2 * hx + 0.5), Double(size.height) * 0.36)
        return (R, CGPoint(x: size.width * 0.5, y: size.height * (wide ? 0.72 : 0.68)))
    }
    override func anchors() -> [(slot: Int, p: SIMD3<Double>, radius: Double)] {
        var a: [(slot: Int, p: SIMD3<Double>, radius: Double)] = [(2, SIMD3(0, 0.15, 0.1), 40)]
        for i in 0..<max(1, count) { a.append((i, SIMD3(i == 0 ? -1.25 : 1.25, 1.0, -0.25), 90)) }
        return a
    }

    static let msl = """
    constant int NP = 70;
    constant float FZ = -0.25, FY0 = 1.0, FR = 0.82;
    float fanX(int i) { return i == 0 ? -1.25 : 1.25; }
    float4 turbine(constant float *u, float3 ro, float3 rd, int i, float tmax, thread float &th) {
        float3 c = float3(fanX(i), FY0, FZ);
        if (rd.z > -1e-4) return float4(0);
        float t = (c.z - ro.z) / rd.z; if (t <= 0.0 || t > tmax) return float4(0);
        float3 P = ro + rd * t; float2 q = (P.xy - c.xy) / FR; float r = length(q); if (r > 1.3) return float4(0);
        th = t;
        int b = 17 + 8 * i; float rot = u[b], blur = u[b + 2], on = u[b + 3], arc = u[b + 4];
        float3 teal = float3(u[48], u[49], u[50]); float dark = u[6]; float pq = u[7] / (u[4] * FR);
        float a = atan2(q.y, q.x);
        float4 acc = float4(0);
        float da = 0.06 * smoothstep(1.0, 0.8, r); acc = over(float4(teal * 0.45 * da, da), acc);
        // blades: seven curved vanes; the faster the fan, the longer the smear (FanMotion.blurPitches)
        float f = fract((a - rot - 1.5 * r) * 7.0 / TAU);
        float wb = (0.20 + 0.55 * blur) * (0.65 + 0.35 * r);
        float m = smoothstep(0.0, 0.03, f) * smoothstep(wb, wb - 0.08, f) * smoothstep(0.14, 0.20, r) * smoothstep(0.98, 0.90, r);
        float ba = m * mix(0.78, 0.34, blur) * mix(0.42, 1.0, on);   // fans off: the blades stand dim and still
        float3 bc = teal * (0.85 + 0.25 * sin(r * 9.0)) + float3(1.0) * smoothstep(0.06, 0.0, f) * m * 0.55;
        acc = over(float4(bc * ba, ba), acc);
        float ring = smoothstep(2.4 * pq, 0.3 * pq, fabs(r - 1.0));
        float ring2 = smoothstep(1.6 * pq, 0.2 * pq, fabs(r - 0.93)) * 0.35;
        float ra = clamp(ring * 0.95 + ring2, 0.0, 1.0);
        acc = over(float4((dark > 0.5 ? float3(0.85, 0.95, 1.0) : float3(0.3, 0.4, 0.6)) * ra, ra), acc);
        float hub = smoothstep(0.19, 0.15, r);
        float3 hc = mix(teal * 1.25, float3(1.0), smoothstep(0.10, 0.0, r));
        acc = over(float4(hc * hub, hub), acc);
        float hg = exp(-r * 3.2) * 0.22 * (1.0 - hub);
        acc = over(float4(teal * hg, hg), acc);
        // rpm arc: 270 degrees from the lower left, clockwise over the top; lit up to rpm / max
        float kk = fmod(-2.356 - a + 2.0 * TAU, TAU) / 4.712;
        if (kk <= 1.0 && r > 1.05 && r < 1.2) {
            float rm = smoothstep(1.06, 1.08, r) * smoothstep(1.17, 1.15, r);
            float tf = fract(kk * 54.0);
            float line = smoothstep(0.40, 0.12, fabs(tf - 0.5)) * rm;
            bool lit = kk <= arc && on > 0.5;
            float la = line * (lit ? 0.95 : 0.13);
            float3 lc = lit ? teal * 1.3 : (dark > 0.5 ? float3(0.7, 0.8, 1.0) : float3(0.3, 0.35, 0.6));
            acc = over(float4(lc * la, la), acc);
            float nd = smoothstep(0.028, 0.0, fabs(kk - arc)) * rm * on;
            acc = over(float4(float3(1.0) * nd, nd), acc);
        }
        return acc * dimK(u, i);
    }
    float4 sceneObjects(constant float *u, float3 ro, float3 rd, float tmax, bool refl) {
        float4 cs[16]; float ts[16]; int n = 0; float th;
        int cnt = int(u[16]); float heat = u[40];
        for (int i = 0; i < 2; i++) {
            if (i >= max(cnt, 1)) continue;
            th = 1e9; PUSH(turbine(u, ro, rd, i, tmax, th) * (refl ? 0.16 : 1.0), th)   // the floor reflection is a faint hint: at full strength it read as four fans
            th = 1e9; PUSH(dimC(glassBox(u, ro, rd, float3(fanX(i), 0.07, FZ), float3(0.56, 0.07, 0.20), float3(0.50, 0.66, 1.0), 0.40, 0.05, tmax, th), dimK(u, i)), th)
        }
        float3 warm = mix(float3(u[51], u[52], u[53]), float3(1.0, 0.36, 0.16), heat);
        th = 1e9; PUSH(dimC(glassBox(u, ro, rd, float3(0.0, 0.06, 0.1), float3(0.36, 0.06, 0.30), float3(0.75, 0.70, 0.65), 0.30, 0.10 + 0.2 * heat, tmax, th), dimK(u, 2)), th)
        th = 1e9; PUSH(dimC(glassBox(u, ro, rd, float3(0.0, 0.115, 0.1), float3(0.21, 0.055, 0.19), warm, 0.95, 0.55 + 0.9 * heat, tmax, th), dimK(u, 2)), th)
        float4 acc = compose(cs, ts, n);
        if (!refl && heat > 0.02) {
            float3 p0 = float3(0.0, 0.12, 0.1); float3 w0 = ro - p0; float b = rd.y, d = dot(rd, w0), e = w0.y; float den = 1.0 - b * b;
            if (den > 1e-4) {
                float s = (b * e - d) / den; float tt = clamp((e - b * d) / den, 0.0, 1.35);
                float3 pr = ro + rd * s; float3 pl = p0 + float3(0.0, tt, 0.0);
                pl.x += sin(tt * 11.0 - u[5] * 2.2) * 0.035;
                float dist = length(pr - pl);
                float g = exp(-dist * dist / (0.040 + 0.06 * tt)) * pow(1.0 - tt / 1.35, 1.4) * heat * (s > 0.0 && s < tmax ? 1.0 : 0.0);
                acc = over(acc, float4(warm * g * 0.55, g * 0.16));
            }
        }
        return acc;
    }
    float4 planeLayer(constant float *u, float2 p, float t, float pxu) {
        float4 acc = float4(0);
        float3 teal = float3(u[48], u[49], u[50]);
        for (int i = 0; i < 2; i++) {
            if (i >= max(int(u[16]), 1)) continue;
            float g = exp(-length((p - float2(fanX(i), 0.0)) * float2(0.7, 1.0)) * 1.8) * 0.12 * u[17 + 8 * i + 3] * (0.5 + 0.5 * u[17 + 8 * i + 1]);
            acc = over(float4(teal * g, g), acc);
        }
        float hg = exp(-length(p - float2(0.0, 0.1)) * 3.0) * 0.20 * u[40];
        acc = over(float4(float3(u[51], u[52], u[53]) * hg, hg), acc);
        return acc;
    }
    vertex PV hp_vs(uint vid [[vertex_id]], constant float *u [[buffer(0)]]) {
        uint stream = vid / uint(NP * 3); uint rest = vid % uint(NP * 3); uint pi = rest / 3; uint tl = rest % 3;
        float fi = float(pi) + 1.0 + 200.0 * float(stream);
        float h1 = h11(fi * 1.37), h2 = h11(fi * 2.71 + 9.3), h3 = h11(fi * 3.31 + 4.1), h4 = h11(fi * 5.17 + 1.3), h5 = h11(fi * 7.77 + 2.2);
        float on = u[17 + 8 * int(stream) + 3]; float den = u[43];
        float f = fract(h1 + u[42]) - float(tl) * 0.04;
        float alive = saturate((den - h2) * 8.0) * on * (int(stream) < max(int(u[16]), 1) ? 1.0 : 0.0);
        float ang = h3 * TAU, rad = sqrt(h5) * 0.78;
        float x = fanX(int(stream)) + cos(ang) * rad * (1.0 + 0.45 * f);
        float y = FY0 + sin(ang) * rad;
        float3 p = float3(x + (h4 - 0.5) * 0.5 * f, max(0.03, y - 0.75 * f * f), FZ + f * 2.1);
        float fade = smoothstep(0.0, 0.12, f) * smoothstep(1.0, 0.7, f);
        float tail = tl == 0 ? 1.0 : (tl == 1 ? 0.55 : 0.28);
        float a = f < 0.0 ? 0.0 : alive * fade * tail * (0.6 + 0.4 * h1) * dimK(u, int(stream));
        return mkP(u, p, float3(u[48], u[49], u[50]), a, (3.0 + 3.0 * h4) * (tl == 0 ? 1.0 : (tl == 1 ? 0.8 : 0.6)));
    }
    """
}

@MainActor @Observable
final class FansHeroModel {
    private(set) var cooling = CoolingState.none
    private(set) var ssdC: Int?
    private(set) var batteryC: Double?
    @ObservationIgnored let scene = FansScene()
    private let live: Live<CoolingState>
    init(live: Live<CoolingState>) {
        self.live = live
        live.subscribe(self) { m, s in m.set(s) }
        set(live.value)
    }
    private func set(_ s: CoolingState) {
        if s != cooling { cooling = s }
        let ssd = StorageModel.shared.ssd.map(\.temperatureC).flatMap { $0 > 0 ? $0 : nil }
        if ssd != ssdC { ssdC = ssd }
        let bt = BatteryModel.shared.latest?.temperatureC
        if bt != batteryC { batteryC = bt }
        scene.apply(s)
    }
}

struct FansHeroCard: View {
    let model: FansHeroModel
    let wide: Bool
    var height: CGFloat? = nil
    @State private var hover = HeroHover()
    var body: some View { make() }
    private func make() -> PageHeroCard {
        let c = model.cooling
        let teal = Color(red: 0.28, green: 0.88, blue: 0.82)
        var rows: [HeroRow] = []
        for (i, f) in c.fans.prefix(2).enumerated() {
            rows.append(HeroRow(id: i, title: c.fans.count == 1 ? "Fan" : (i == 0 ? "Left fan" : "Right fan"), value: "\(CoolingText.rpm(f.actual)) rpm", color: c.stopped ? Color.ink(0.4) : teal))
        }
        if let d = c.dieTempC { rows.append(HeroRow(id: 2, title: "CPU die", value: String(format: "%.0f \u{00B0}C", d), color: Color(red: 1, green: 0.66, blue: 0.28))) }
        if let s = model.ssdC { rows.append(HeroRow(id: -1, title: "SSD", value: "\(s) \u{00B0}C", color: Color(red: 0.3, green: 0.7, blue: 1))) }
        if let b = model.batteryC { rows.append(HeroRow(id: -2, title: "Battery", value: String(format: "%.0f \u{00B0}C", b), color: Color(red: 0.3, green: 0.9, blue: 0.55))) }
        let maxRpm = c.fans.map(\.max).max() ?? FanMotion.referenceMaxRPM
        let title: String = c.stopped ? "Fans off" : (c.level == .idle ? "Cool and quiet" : c.level == .working ? "Working" : c.level == .hard ? "Working hard" : "At maximum")
        let body = c.stopped ? "The Mac is cool enough without them." : "Fans at \(c.percentOfMax)% of top speed." + (c.throttling ? " macOS is slowing the chip down." : "")
        return PageHeroCard(label: "\u{25C6} FANS", trailing: c.hasFans ? "\(c.fans.count) fan\(c.fans.count == 1 ? "" : "s") \u{00B7} max \(CoolingText.rpm(maxRpm)) rpm" : nil, wide: wide, big: c.hasFans ? CoolingText.rpm(c.rpm) : "\u{2014}", unit: "rpm",
                     sub: c.stopped ? "Fans off" : (c.fans.count > 1 ? c.fans.enumerated().map { "\($0.offset == 0 ? "Left" : "Right") \(CoolingText.rpm($0.element.actual))" }.joined(separator: " \u{00B7} ") + " rpm" : c.headline),
                     hint: "arc = rpm on the 0 to \(CoolingText.rpm(maxRpm)) scale", rows: rows,
                     verdict: HeroVerdict(title: title, color: c.level == .idle ? Color(red: 0.28, green: 0.96, blue: 0.6) : (c.level == .maximum ? Color(red: 1, green: 0.42, blue: 0.42) : Color(red: 0.88, green: 0.67, blue: 0.3)), body: body),
                     scene: model.scene, hover: hover, height: height, spark: HeroSparks.fans, wowHero: .fans,
                     wowDescribe: { [model] hit in
                         let c = model.cooling
                         if hit.slot == 2 { return WowExplain.fan(slot: 2, side: "CPU die", rpm: 0, max: 0, effort: 0, dieC: c.dieTempC, snapshot: WowCenter.shared.snapshot) }
                         guard hit.slot < c.fans.count else { return nil }
                         let f = c.fans[hit.slot]
                         let side = c.fans.count == 1 ? "The fan" : (hit.slot == 0 ? "The left fan" : "The right fan")
                         return WowExplain.fan(slot: hit.slot, side: side, rpm: f.actual, max: f.max, effort: f.effort, dieC: c.dieTempC, snapshot: WowCenter.shared.snapshot)
                     })
    }
}
