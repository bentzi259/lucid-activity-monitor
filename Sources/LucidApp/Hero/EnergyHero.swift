import AppKit
import SwiftUI
import LucidCore
import LucidInsight

/// Energy hero: a crystal prism splits the white beam (whole-Mac watts) into CPU, GPU, Neural Engine and system/display beams.
/// Beam width = watts (they add up to the white beam), pillar height = watts, particles run along the beams.
@MainActor
final class EnergyScene: HeroScene {
    static let colors: [SIMD3<Float>] = [SIMD3(0.30, 0.55, 1.0), SIMD3(1.0, 0.36, 0.80), SIMD3(0.20, 0.90, 0.78), SIMD3(1.0, 0.72, 0.25)]
    private var tgtW = [Double](repeating: 0, count: 4), curW = [Double](repeating: 0, count: 4)
    private var tgtH = [Double](repeating: 0, count: 4), curH = [Double](repeating: 0, count: 4)
    private var tgtD = [Double](repeating: 0, count: 4), curD = [Double](repeating: 0, count: 4)
    private var tgtInc = 0.0, curInc = 0.0, tgtDInc = 0.0, curDInc = 0.0
    private var phase = 0.0
    private(set) var powered = false
    static let pz: [Double] = [-1.0, -0.35, 0.3, 0.95]
    private var watts = [Double](repeating: 0, count: 4)
    static let shortNames = ["CPU", "GPU", "Neural Engine", "System"]
    override var labels: [HeroLabel] {
        guard powered else { return [] }
        return (0..<4).filter { watts[$0] >= 0.05 }.map { i in
            let c = Self.colors[i]
            return HeroLabel(text: "\(Self.shortNames[i]) \(String(format: watts[i] >= 100 ? "%.0f W" : "%.1f W", watts[i]))", p: SIMD3(2.05, max(0.2, tgtH[i]) * 0.9, Self.pz[i]),
                             color: NSColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1), anchor: .leading)
        }
    }

    func apply(_ p: EnergyHeroMap.Parts?) {
        powered = p != nil
        watts = p?.list ?? [0, 0, 0, 0]
        if let p {
            tgtW = EnergyHeroMap.beamWidths(p); tgtH = EnergyHeroMap.pillarHeights(p); tgtD = EnergyHeroMap.densities(p)
            tgtInc = EnergyHeroMap.incidentWidth(total: p.total); tgtDInc = HeroFlow.density(watts: p.total)
        } else { tgtW = [0, 0, 0, 0]; tgtH = tgtW; tgtD = tgtW; tgtInc = 0.16; tgtDInc = 0 }
        changed()
    }
    override var source: String { Self.msl }
    override var particleVerts: Int { 5 * 60 * 3 }
    override var particlesOn: Bool { powered && (curDInc > 0.003 || curD.contains { $0 > 0.003 }) }
    override var busy: Bool { particlesOn }
    override var animating: Bool {
        zip(curW, tgtW).contains { abs($0 - $1) > 0.002 } || zip(curH, tgtH).contains { abs($0 - $1) > 0.004 } || abs(curInc - tgtInc) > 0.002 || zip(curD, tgtD).contains { abs($0 - $1) > 0.004 }
    }
    override func settle() { curW = tgtW; curH = tgtH; curD = tgtD; curInc = tgtInc; curDInc = tgtDInc }
    override func step(dt: Double, ambient: Double) {
        let e = min(1, dt * 3.5)
        for i in 0..<4 { curW[i] += (tgtW[i] - curW[i]) * e; curH[i] += (tgtH[i] - curH[i]) * e; curD[i] += (tgtD[i] - curD[i]) * e }
        curInc += (tgtInc - curInc) * e; curDInc += (tgtDInc - curDInc) * e
        let sp = HeroFlow.speed(max(curDInc, curD.max() ?? 0))
        phase = (phase + dt * sp * ambient).truncatingRemainder(dividingBy: 1000)
    }
    override func fill(_ u: inout [Float]) {
        u[16] = Float(curInc)
        for i in 0..<4 {
            u[17 + i] = Float(curW[i]); u[21 + i] = Float(curH[i]); u[25 + i] = Float(curD[i])
            let c = Self.colors[i]; u[32 + 3 * i] = c.x; u[33 + 3 * i] = c.y; u[34 + 3 * i] = c.z
        }
        u[29] = Float(curDInc); u[30] = Float(phase); u[31] = powered ? 1 : 0
        u[44] = 0.86; u[45] = 0.90; u[46] = 1.0
    }
    override var hx: Double { 2.3 }
    override var hz: Double { 1.4 }
    override func geometry(size: CGSize) -> (R: Double, ctr: CGPoint) {
        let wide = size.width >= 800
        if !wide && size.width < size.height * 1.8 {   // the roomy scene beside the narrow text and legend columns: nearly the full width, centred in the card
            return (min(Double(size.width) * 0.95 / (2 * hx + 0.4), Double(size.height) * 0.42), CGPoint(x: size.width * 0.5, y: size.height * 0.56))
        }
        let R = min(Double(size.width) * (wide ? 0.82 : 0.90) / (2 * hx + 0.4), Double(size.height) * 0.42)
        return (R, CGPoint(x: size.width * 0.5, y: size.height * (wide ? 0.64 : 0.60)))
    }
    override func anchors() -> [(slot: Int, p: SIMD3<Double>, radius: Double)] {
        (0..<4).map { (slot: $0, p: SIMD3(1.85, max(0.2, curH[$0] * 0.5), Self.pz[$0]), radius: 34) }
    }

    static let msl = """
    constant int NP = 60;
    constant float PZ[4] = {-1.0, -0.35, 0.3, 0.95};
    constant float3 A0 = float3(0.17, 0.0, -0.1);
    float4 sceneObjects(constant float *u, float3 ro, float3 rd, float tmax, bool refl) {
        float4 cs[16]; float ts[16]; int n = 0; float th;
        float3 src = float3(u[44], u[45], u[46]);
        th = 1e9; PUSH(glassBox(u, ro, rd, float3(-1.80, 0.16, -0.1), float3(0.16), src, 0.35, 0.15 + 0.25 * u[31], tmax, th), th)
        th = 1e9; PUSH(glassBox(u, ro, rd, float3(-1.80, 0.16, -0.1), float3(0.08), float3(1.0), 0.95, 0.8 * u[31], tmax, th), th)
        Poly pr; pr.n = 5;
        pr.p[0] = float4(0, -1, 0, 0); pr.p[1] = float4(-0.912, 0.410, 0, 0.684); pr.p[2] = float4(0.912, 0.410, 0, 0.1368);
        pr.p[3] = float4(0, 0, 1, 0.42); pr.p[4] = float4(0, 0, -1, 0.62);
        th = 1e9; PUSH(glassPoly(u, pr, ro, rd, float3(0.62, 0.70, 1.0), 0.16, 0.10, 0.9, tmax, th), th)
        for (int i = 0; i < 4; i++) {
            float hgt = u[21 + i]; if (hgt < 0.006) continue;
            float3 col = float3(u[32 + 3 * i], u[33 + 3 * i], u[34 + 3 * i]); float k = dimK(u, i);
            th = 1e9; PUSH(dimC(glassBox(u, ro, rd, float3(1.85, hgt * 0.5, PZ[i]), float3(0.095, hgt * 0.5, 0.095), col, 0.40, 0.30 * u[31], tmax, th), k), th)
            th = 1e9; PUSH(dimC(glassBox(u, ro, rd, float3(1.85, hgt * 0.5, PZ[i]), float3(0.045, hgt * 0.5 - 0.01, 0.045), col, 0.9, 0.85 * u[31], tmax, th), k), th)
            th = 1e9; PUSH(dimC(glassBox(u, ro, rd, float3(1.85, hgt + 0.03, PZ[i]), float3(0.115, 0.03, 0.115), col, 0.95, 0.9, tmax, th), k), th)
        }
        return compose(cs, ts, n);
    }
    float4 planeLayer(constant float *u, float2 p, float t, float pxu) {
        float4 acc = float4(0); float pw = u[31];
        {
            float hw = max(0.5 * u[16], 0.012); float d = fabs(p.y + 0.1);
            float along = smoothstep(-1.66, -1.56, p.x) * smoothstep(-0.70, -0.78, p.x);
            float body = smoothstep(hw, hw * 0.45, d), core = smoothstep(hw * 0.5, 0.0, d), glow = exp(-d / (hw * 1.8 + 0.01)) * 0.16;
            float flow = 0.88 + 0.12 * sin(p.x * 16.0 - u[30] * TAU * 2.0);
            float a = (body * 0.50 + glow) * along * pw;
            acc = over(float4(mix(float3(0.62, 0.68, 1.0), float3(1.0), core) * flow * a, a), acc);
        }
        for (int i = 0; i < 4; i++) {
            float w = u[17 + i]; if (w <= 0.0) continue;
            float2 A = A0.xz, E = float2(1.78, PZ[i]); float2 ab = E - A;
            float s = clamp(dot(p - A, ab) / dot(ab, ab), 0.0, 1.0); float d = length(p - A - ab * s);
            float hw = max(0.007, mix(0.35, 1.0, s) * 0.5 * w);
            float body = smoothstep(hw, hw * 0.4, d), core = smoothstep(hw * 0.45, 0.0, d), glow = exp(-d / (hw * 2.0 + 0.01)) * 0.12;
            float a = (body * 0.55 + core * 0.25 + glow) * smoothstep(0.0, 0.12, s) * pw * dimK(u, i);
            float3 col = mix(float3(u[32 + 3 * i], u[33 + 3 * i], u[34 + 3 * i]), float3(1.0), core * 0.5);
            acc = over(float4(col * a, a), acc);
        }
        return acc;
    }
    vertex PV hp_vs(uint vid [[vertex_id]], constant float *u [[buffer(0)]]) {
        uint stream = vid / uint(NP * 3); uint rest = vid % uint(NP * 3); uint pi = rest / 3; uint tl = rest % 3;
        float fi = float(pi) + 1.0 + 200.0 * float(stream);
        float h1 = h11(fi * 1.37), h2 = h11(fi * 2.71 + 9.3), h4 = h11(fi * 5.17 + 1.3), h5 = h11(fi * 7.77 + 2.2);
        float den = stream == 0 ? u[29] : u[24 + stream];
        float f = fract(h1 + u[30]) - float(tl) * 0.035;
        float alive = saturate((den - h2) * 10.0);
        float3 p; float3 col; float k = 1.0;
        if (stream == 0) {
            p = float3(mix(-1.58, -0.74, f), 0.035 + 0.03 * h5, -0.1 + (h4 - 0.5) * u[16] * 0.8); col = float3(0.75, 0.80, 1.0);
        } else {
            int i = int(stream) - 1; float3 A = float3(A0.x, 0.04, A0.z), E = float3(1.78, 0.04, PZ[i]);
            p = mix(A, E, f); float2 dir = normalize(E.xz - A.xz); float2 perp = float2(-dir.y, dir.x);
            p.xz += perp * (h4 - 0.5) * mix(0.35, 1.0, f) * u[17 + i] * 0.8; p.y += 0.02 * sin(f * 9.0 + h5 * 6.0);
            col = float3(u[32 + 3 * i], u[33 + 3 * i], u[34 + 3 * i]); k = dimK(u, i);
        }
        float fade = smoothstep(0.0, 0.1, f) * smoothstep(1.0, 0.82, f);
        float tail = tl == 0 ? 1.0 : (tl == 1 ? 0.55 : 0.28);
        float a = (f < 0.0) ? 0.0 : alive * fade * tail * (0.65 + 0.35 * h1) * u[31] * k;
        return mkP(u, p, col, a, (3.0 + 3.0 * h4) * (tl == 0 ? 1.0 : (tl == 1 ? 0.8 : 0.6)));
    }
    """
}

/// What the Energy page's hero shows; updated from every snapshot the table receives.
@MainActor @Observable
final class EnergyHeroModel {
    private(set) var parts: EnergyHeroMap.Parts?
    private(set) var apps: [String] = []
    @ObservationIgnored let scene = EnergyScene()
    func update(_ snap: Snapshot) {
        let p = EnergyHeroMap.parts(cpu: snap.system.cpuPowerW, gpu: snap.system.gpuPowerW, ane: snap.system.anePowerW, total: snap.system.systemPowerW)
        let a = EnergyHeroMap.topApps(snap.groups)
        if p != parts { parts = p; scene.apply(p) }
        if a != apps { apps = a }
    }
}

struct EnergyHeroCard: View {
    let model: EnergyHeroModel
    let wide: Bool
    var height: CGFloat? = nil
    @State private var hover = HeroHover()
    static let names = ["CPU", "GPU", "Neural Engine", "System & display"]
    var body: some View {
        let p = model.parts
        let rows: [HeroRow] = (0..<4).map { i in
            let c = EnergyScene.colors[i]
            return HeroRow(id: i, title: Self.names[i], value: p.map { Self.w($0.list[i]) } ?? "\u{2014}", color: Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z)))
        }
        let big = p.map { String(format: $0.total >= 100 ? "%.0f" : ($0.total >= 10 ? "%.0f" : "%.1f"), $0.total) } ?? "\u{2014}"
        let apps = model.apps
        PageHeroCard(label: "\u{25C6} ENERGY", trailing: HeroHW.chip, wide: wide, big: big, unit: "W now",
                     sub: p == nil ? "Power is not readable on this Mac" : "Package + display + system",
                     hint: "beam width = watts", rows: rows,
                     verdict: p.map { HeroVerdict(title: EnergyHeroMap.verdict(total: $0.total), color: Color(red: 0.28, green: 0.96, blue: 0.6),
                                                   body: apps.isEmpty ? "No app stands out." : "Top energy users: " + apps.joined(separator: ", ") + ".") },
                     scene: model.scene, hover: hover, height: height, spark: HeroSparks.energy, chip: p == nil ? "needs helper" : nil, wowHero: .energy,
                     wowDescribe: { [model] hit in
                         guard let p = model.parts, hit.slot < 4 else { return nil }
                         return WowExplain.energyBeam(slot: hit.slot, watts: p.list[hit.slot], total: p.total, snapshot: WowCenter.shared.snapshot)
                     })
    }
    static func w(_ v: Double) -> String { String(format: v >= 100 ? "%.0f W" : "%.1f W", v) }
}

/// The hero as the Energy table page hosts it.
@MainActor
final class EnergyTableHero: TableHero {
    let model = EnergyHeroModel()
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    private var wide = true, h: CGFloat = 0
    var view: NSView { host }
    /// Height of the narrow card's text block (title, sparkline, four legend rows, verdict). MinimumWindowLayoutTests checks it is not below the card's own fitting height.
    static let narrowText: CGFloat = 290
    init() { host.sizingOptions = [] }
    func update(_ snap: Snapshot) { model.update(snap) }
    func layout(wide: Bool, sceneHeight: CGFloat) -> CGFloat {
        if self.wide != wide || abs(h - sceneHeight) > 0.5 || h == 0 {
            self.wide = wide; h = sceneHeight
            host.rootView = AnyView(EnergyHeroCard(model: model, wide: wide, height: sceneHeight))
        }
        return sceneHeight + 15 + 15 + 24 + 10 + (wide ? 0 : Self.narrowText)
    }
}
