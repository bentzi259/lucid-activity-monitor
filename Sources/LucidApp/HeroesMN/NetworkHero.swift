import AppKit
import SwiftUI
import LucidCore
import LucidDesign

// MARK: - numbers (pure, unit-tested)

struct NetworkApp: Equatable, Identifiable { var id: String; var name: String; var down: Double; var up: Double; var path: String? }

struct NetworkHeroInput: Equatable {
    var link = NetworkLink()
    var down: Double? = nil, up: Double? = nil        // total bytes per second, nil = could not be read
    var apps: [NetworkApp] = []                       // up to 4 busiest; the rest are "Everything else"
    var elseDown = 0.0, elseUp = 0.0
}

enum NetworkHeroMap {
    static let slots = 5
    static let platter: Float = 1.5
    static let S = SIMD3<Float>(-0.55, 0.27, -0.12), T = SIMD3<Float>(0.78, 0.32, -0.14)       // radio source on the Mac, receiving antennas
    static let cablePoints: [SIMD3<Float>] = [[-1.17, 0.03, 0.18], [-1.22, 0.014, 0.50], [-0.70, 0.014, 0.66], [0, 0.014, 0.70], [0.70, 0.014, 0.62], [1.06, 0.014, 0.36], [1.03, 0.03, 0.07]]
    /// The cable as a smooth curve (Catmull-Rom through the control points, two steps per span).
    static let cable: [SIMD3<Float>] = {
        let p = cablePoints; var out: [SIMD3<Float>] = [p[0]]
        for i in 0..<(p.count - 1) {
            let p0 = p[max(0, i - 1)], p1 = p[i], p2 = p[i + 1], p3 = p[min(p.count - 1, i + 2)]
            for k in 1...2 {
                let t = Float(k) / 2, t2 = t * t, t3 = t2 * t
                let a: SIMD3<Float> = 2 * p1
                let b: SIMD3<Float> = (p2 - p0) * t
                let c: SIMD3<Float> = (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2
                let d: SIMD3<Float> = (3 * p1 - p0 - 3 * p2 + p3) * t3
                out.append((a + b + c + d) * 0.5)
            }
        }
        return out
    }()

    /// The busiest apps by total traffic; the rest are folded into one slot. An app with no traffic is not listed.
    static func split(_ groups: [(id: String, name: String, down: Double?, up: Double?, path: String?)]) -> (apps: [NetworkApp], elseDown: Double, elseUp: Double) {
        let live = groups.compactMap { g -> NetworkApp? in
            let d = g.down ?? 0, u = g.up ?? 0
            return d + u > 0 ? NetworkApp(id: g.id, name: g.name, down: d, up: u, path: g.path) : nil
        }.sorted { $0.down + $0.up > $1.down + $1.up }
        let top = Array(live.prefix(slots - 1)), rest = live.dropFirst(slots - 1)
        return (top, rest.reduce(0) { $0 + $1.down }, rest.reduce(0) { $0 + $1.up })
    }
    /// Cumulative share per slot for one direction (the packets pick their colour from it); all zero when nothing moves.
    static func cdf(_ w: [Double]) -> [Float] {
        let s = w.reduce(0, +); guard s > 0 else { return [Float](repeating: 0, count: slots) }
        var acc = 0.0; var o: [Float] = []
        for i in 0..<slots { acc += (i < w.count ? w[i] : 0); o.append(Float(acc / s)) }
        o[slots - 1] = 1; return o
    }
    static func weights(_ i: NetworkHeroInput, down: Bool) -> [Double] {
        var w = i.apps.map { down ? $0.down : $0.up }; w += [Double](repeating: 0, count: slots - 1 - w.count)
        return w + [down ? i.elseDown : i.elseUp]
    }
    static let elseSlot = slots - 1
    static func density(_ bytesPerSec: Double?) -> Double { StorageDiscMap.density(bytesPerSec ?? 0) }
    /// Which link is drawn lit: (wifi, wired) weights, and the ghost weight when nothing is connected.
    static func modes(_ l: NetworkLink) -> (wifi: Double, wired: Double, ghost: Double) { l.kind == .wifi ? (1, 0, 0) : l.kind == .wired ? (0, 1, 0) : (0, 0, 1) }
    static func ring(_ l: NetworkLink) -> Double { l.kind == .wifi ? max(0.12, NetworkText.quality(rssi: l.rssi)) : l.kind == .wired ? 1 : 0 }
    /// Strength of the wavefronts: the signal quality while Wi-Fi is the link.
    static func waveAmp(_ l: NetworkLink) -> Double { l.kind == .wifi ? 0.30 + 0.70 * (l.rssi == nil ? 0.5 : NetworkText.quality(rssi: l.rssi)) : 0.13 }

    static func boxes(ghost: Double, wifiK: Double, wiredK: Double, dark: Bool) -> [MNHeroBox] {
        let g = Float(1 - 0.5 * ghost)
        var o: [MNHeroBox] = []
        // invisible footprints (style 9): they only cast the contact shadow and colour spill on the platter; the devices are ray-marched in NetworkDevices
        o.append(MNHeroBox(c: [-0.82, 0.016, 0.14], h: [0.36, 0.016, 0.225], rgb: [0.55, 0.68, 0.95], alpha: 0.66 * g, glow: 0.05, style: 9))
        o.append(MNHeroBox(c: [0.92, 0.03, -0.12], h: [0.27, 0.03, 0.15], rgb: [0.42, 0.70, 1.0], alpha: 0.64 * g, glow: 0.06, style: 9))
        return o
    }
}

// MARK: - the view

@MainActor
final class NetworkHeroView: MNHeroMetalView {
    var onHover: ((Int?) -> Void)?
    private(set) var hovered: Int?
    private var input = NetworkHeroInput()
    private var wifiK = 0.0, wiredK = 0.0, ghostK = 1.0, tgtWifi = 0.0, tgtWired = 0.0, tgtGhost = 1.0
    private var denD = 0.0, denU = 0.0, tgtD = 0.0, tgtU = 0.0, phD = 0.0, phU = 0.0, wavePh = 0.0, ethPh = 0.0
    private var amp = 0.13, tgtAmp = 0.13, ringCur = 0.0, hovS = 0.0
    private var colors = [SIMD3<Float>](repeating: .zero, count: 5)
    private var ringRGB = SIMD3<Float>.zero, waveRGB = SIMD3<Float>.zero, cableRGB = SIMD3<Float>.zero
    private var cdfD = [Float](repeating: 0, count: 5), cdfU = [Float](repeating: 0, count: 5)
    private let midLabel = NSTextField(labelWithString: ""), sigLabel = NSTextField(labelWithString: ""), cableLabel = NSTextField(labelWithString: "")

    override var shaderSource: String { MNHeroShaders.compose(scene: Self.scene) }
    override var particleVertices: Int { Self.np * 3 * 2 }
    override var uniformCount: Int { MNHeroCam.uniformCount }
    override var labelViews: [NSTextField] { [midLabel, sigLabel, cableLabel] }

    override init() {
        super.init()
        for l in [midLabel, sigLabel, cableLabel] { l.font = .monospacedSystemFont(ofSize: 12, weight: .semibold); l.alignment = .center; l.isBezeled = false; l.drawsBackground = false; addSubview(l) }
        startGPU()
    }
    required init?(coder: NSCoder) { fatalError() }

    private static let fake: (Double, Double)? = ProcessInfo.processInfo.environment["LUCID_NET_FAKE"].flatMap { v in
        let p = v.split(separator: ",").compactMap { Double($0) }; return p.count == 2 ? (p[0] * 1e6, p[1] * 1e6) : nil }   // MB/s down, up
    func set(_ i: NetworkHeroInput, animated: Bool = true) {
        guard i != input else { return }
        input = i
        let m = NetworkHeroMap.modes(i.link)
        tgtWifi = m.wifi; tgtWired = m.wired; tgtGhost = m.ghost
        tgtD = NetworkHeroMap.density(Self.fake?.0 ?? i.down); tgtU = NetworkHeroMap.density(Self.fake?.1 ?? i.up)
        tgtAmp = NetworkHeroMap.waveAmp(i.link)
        cdfD = NetworkHeroMap.cdf(NetworkHeroMap.weights(i, down: true)); cdfU = NetworkHeroMap.cdf(NetworkHeroMap.weights(i, down: false))
        if !animated { settleScene() }
        updateLabels()
        sampled(flow: tgtD > 0 || tgtU > 0)
    }
    func setHovered(_ k: Int?) { guard k != hovered else { return }; hovered = k; wake(0.6) }

    var R: CGFloat { wow.cam.radius(max(40, min(bounds.width * 0.36, bounds.height * (bounds.width < bounds.height * 1.8 ? 0.52 : 0.64)))) }
    var centre: CGPoint { wow.cam.centre(CGPoint(x: bounds.midX, y: bounds.height * 0.44), in: bounds.size) }

    override func refreshTheme() {
        let cols: [NSColor] = [Tokens.cpu, Tokens.network, Tokens.gpu, Tokens.energy, Tokens.dynamic(dark: 0xB4B8C8, light: 0x6A6F85)]
        for i in 0..<5 { colors[i] = mnHeroRGB(cols[i], in: self) }
        waveRGB = dark ? [0.30, 0.65, 1.0] : [0.05, 0.30, 0.85]
        cableRGB = dark ? [0.30, 0.95, 0.85] : [0.0, 0.5, 0.5]
        ringRGB = mnHeroRGB(Tokens.dynamic(dark: 0x03C2E4, light: 0x007F8F), in: self)
        let c = dark ? NSColor(white: 1, alpha: 0.86) : NSColor(white: 0, alpha: 0.75)
        for l in [midLabel, sigLabel, cableLabel] { l.setColor(c) }
        updateLabels()
    }
    private func styled(_ s: String, _ l: NSTextField) -> NSAttributedString { NSAttributedString(string: s, attributes: [.font: l.font!, .foregroundColor: l.textColor ?? .white, .kern: 0.3]) }
    private var labelsDirty = true
    private func updateLabels() {
        let l = input.link
        var mid = "", cab = "", sig = ""
        // The encodings carry their own number: the link rate sits on the beam (the band, channel and width are in the sentence beside the
        // picture); a link that is not in use gets no label at all.
        switch l.kind {
        case .wifi:
            mid = l.txMbps.map { NetworkText.linkSpeed($0) } ?? ""
            if let r = l.rssi { sig = NetworkText.dbm(r) }
        case .wired:
            cab = ([l.name, l.linkMbps.map { NetworkText.linkSpeed($0) }].compactMap { $0 }).joined(separator: " \u{00B7} ")
        case .none: mid = "Not connected"
        }
        let a = midLabel.setAttributed(styled(mid, midLabel)), b = sigLabel.setAttributed(styled(sig, sigLabel)), c = cableLabel.setAttributed(styled(cab, cableLabel))
        if a || b || c { labelsDirty = true; needsLayout = true }
    }
    override func layout() {
        super.layout()
        let c = centre, r = Double(R)
        func place(_ l: NSTextField, _ p: SIMD3<Double>) {
            l.fit(changed: labelsDirty); let o = MNHeroCam.project(p, R: r)
            l.setFrameOrigin(NSPoint(x: c.x + o.x - l.frame.width / 2, y: c.y + o.y - l.frame.height / 2))
        }
        place(midLabel, [0.05, 0, 0.30]); place(sigLabel, [-0.82, 0, 0.44]); place(cableLabel, [0, 0, 0.92])
        labelsDirty = false
    }

    override func settleScene() {
        wifiK = tgtWifi; wiredK = tgtWired; ghostK = tgtGhost; denD = tgtD; denU = tgtU; amp = tgtAmp; ringCur = NetworkHeroMap.ring(input.link); hovS = hovered == nil ? 0 : 1
    }
    override var sceneAnimating: Bool {
        abs(wifiK - tgtWifi) > 0.004 || abs(wiredK - tgtWired) > 0.004 || abs(ghostK - tgtGhost) > 0.004 || abs(denD - tgtD) > 0.004 || abs(denU - tgtU) > 0.004 || abs(amp - tgtAmp) > 0.004 || abs(hovS - (hovered == nil ? 0 : 1)) > 0.004 || hovered != nil
    }
    override var sceneFlow: Bool { denD > 0.001 || denU > 0.001 || tgtD > 0 || tgtU > 0 }
    override var sceneParticles: Bool { denD > 0.003 || denU > 0.003 }

    override func stepScene(dt: Double, ambient: Double) {
        let e = min(1, dt * 2.4), e2 = min(1, dt * 11)
        wifiK += (tgtWifi - wifiK) * e; wiredK += (tgtWired - wiredK) * e; ghostK += (tgtGhost - ghostK) * e
        denD += (tgtD - denD) * e; denU += (tgtU - denU) * e; amp += (tgtAmp - amp) * e
        ringCur += (NetworkHeroMap.ring(input.link) - ringCur) * min(1, dt * 2); hovS += ((hovered == nil ? 0 : 1) - hovS) * e2
        phD += dt * (0.25 + 0.9 * denD) * ambient; phU += dt * (0.25 + 0.9 * denU) * ambient
        wavePh += dt * 0.22 * ambient; ethPh += dt * 0.3 * ambient
    }

    override func fillUniforms(_ u: inout [Float], width: Int, height: Int, scale s: Float) {
        let boxes = NetworkHeroMap.boxes(ghost: ghostK, wifiK: wifiK, wiredK: wiredK, dark: dark)
        MNHeroCam.header(&u, width: width, height: height, ctr: centre, R: R, scale: s, t: t, dark: dark, hov: hovered ?? -1, hovS: hovS, boxes: boxes)
        for i in 0..<5 { u[11 + i] = cdfD[i]; u[16 + i] = cdfU[i]; u[21 + 3 * i] = colors[i].x; u[22 + 3 * i] = colors[i].y; u[23 + 3 * i] = colors[i].z }
        u[36] = Float(ringCur); u[37] = ringRGB.x; u[38] = ringRGB.y; u[39] = ringRGB.z
        u[40] = Float(wavePh.truncatingRemainder(dividingBy: 1000))
        u[41] = Float(wifiK * amp + (1 - wifiK) * 0.13)         // the strength of the waves: signal quality while Wi-Fi is the link, a ghost otherwise
        u[42] = Float(wifiK); u[43] = Float(wiredK); u[44] = Float(phD.truncatingRemainder(dividingBy: 1000)); u[45] = Float(phU.truncatingRemainder(dividingBy: 1000))
        u[46] = Float(denD); u[47] = Float(denU); u[48] = Float(ethPh.truncatingRemainder(dividingBy: 1000)); u[49] = Float(ghostK); u[50] = NetworkHeroMap.platter
        u[51] = waveRGB.x; u[52] = waveRGB.y; u[53] = waveRGB.z; u[54] = cableRGB.x; u[55] = cableRGB.y; u[56] = cableRGB.z
        for (i, a) in NetworkHeroMap.cable.dropLast().enumerated() { MNHeroCam.trace(&u, i, a: a, b: NetworkHeroMap.cable[i + 1], kind: 2, strength: 1) }
        for i in (NetworkHeroMap.cable.count - 1)..<MNHeroCam.maxTraces { MNHeroCam.trace(&u, i, a: .zero, b: .zero, kind: -9, strength: 0) }
    }

    // MARK: shader

    static let np = 70
    static let scene = """
    constant int NP = \(np);
    constant float3 SRC = float3(\(NetworkHeroMap.S.x), \(NetworkHeroMap.S.y), \(NetworkHeroMap.S.z));
    constant float3 DST = float3(\(NetworkHeroMap.T.x), \(NetworkHeroMap.T.y), \(NetworkHeroMap.T.z));
    constant int NSEG = \(NetworkHeroMap.cable.count - 1);
    \(NetworkDevices.msl)
    inline float3 tracePt(constant float *u, int i, float f) { int o = TB + 8 * i; return mix(float3(u[o], u[o + 1], u[o + 2]), float3(u[o + 3], u[o + 4], u[o + 5]), f); }

    // packets: stream 0 comes down (access point to Mac), stream 1 goes up; the first half ride the radio waves, the second half the cable.
    vertex PV p_vs(uint vid [[vertex_id]], constant float *u [[buffer(0)]]) {
        uint stream = vid / uint(NP * 3); uint rest = vid % uint(NP * 3); uint pi = rest / 3; uint tl = rest % 3;
        float fi = float(pi) + 1.0 + 300.0 * float(stream);
        float h1 = h11(fi * 1.37), h2 = h11(fi * 2.71 + 9.3), h3 = h11(fi * 3.31 + 4.1), h4 = h11(fi * 5.17 + 1.3), h6 = h11(fi * 8.91 + 5.5);
        float ph = stream == 0 ? u[44] : u[45]; float den = stream == 0 ? u[46] : u[47];
        bool wifiP = pi < uint(NP / 2);
        float modeK = wifiP ? u[42] : u[43];
        float f = fract(h1 + ph) - float(tl) * 0.03;
        float alive = saturate((den - h2) * 10.0) * saturate(modeK * 4.0 - 0.1);
        float e = stream == 0 ? 1.0 - clamp(f, 0.0, 1.0) : clamp(f, 0.0, 1.0);   // 0 at the Mac, 1 at the access point
        float3 p;
        if (wifiP) {
            float spread = 0.015 + 0.10 * e;
            float lane = (h3 - 0.5) * 2.0, lane2 = (h4 - 0.5) * 2.0;
            p = mix(SRC, DST, e) + float3(0, 0.06 * sin(e * 3.14159) + lane * spread, lane2 * spread);
            p.y = max(p.y, 0.05);
        } else {
            float s = e * float(NSEG); int seg = clamp(int(floor(s)), 0, NSEG - 1);
            p = tracePt(u, seg, s - float(seg)); p.y += 0.02; p.x += (h3 - 0.5) * 0.012; p.z += (h4 - 0.5) * 0.012;
        }
        float fade = smoothstep(0.0, 0.10, f) * smoothstep(1.0, 0.86, f);
        float tail = tl == 0 ? 1.0 : (tl == 1 ? 0.55 : 0.28);
        int j = 0; for (int k = 0; k < 4; k++) { float cd = stream == 0 ? u[11 + k] : u[16 + k]; if (h6 > cd) j = k + 1; }
        float3 col = float3(u[21 + 3 * j], u[22 + 3 * j], u[23 + 3 * j]);
        int hov = int(round(u[8])); float hs = u[9];
        float hk = hov < 0 ? 1.0 : (hov == j ? 1.0 + 0.5 * hs : 1.0 - 0.8 * hs);
        float4 sp = sprite(u, p, col, alive * fade * tail * (0.6 + 0.4 * h1) * hk, (4.6 + 3.6 * h4) * (tl == 0 ? 1.0 : (tl == 1 ? 0.8 : 0.6)) * (hov == j ? 1.25 : 1.0));
        PV o; o.pos = float4(sp.x, sp.y, 0, 1); o.col = float4(col, sp.z); o.sz = sp.w;
        if (alive <= 0.0 || f < 0.0) { o.pos = float4(2, 2, 2, 1); o.sz = 0; }
        return o;
    }

    inline float3 fx(float3 c, float3 rgb, float k, float dark) { return dark > 0.5 ? c + rgb * k : mix(c, rgb * 0.8, saturate(k * 1.6)); }
    // radio wavefronts leaving the Mac (translucent shells, brightest on their rims), a faint volumetric beam, the cable
    float4 sceneFX(constant float *u, float3 ro, float3 rd, float dark, float R, float dpr, float4 base) {
        float3 c = base.rgb; float a = base.a;
        { float4 d0 = deviceLayer(u, 0, ro, rd, dark, R), d1 = deviceLayer(u, 1, ro, rd, dark, R);
          c = d0.rgb + c * (1.0 - d0.a); a = d0.a + a * (1.0 - d0.a); c = d1.rgb + c * (1.0 - d1.a); a = d1.a + a * (1.0 - d1.a); }
        float amp = u[41]; float3 wc = float3(u[51], u[52], u[53]);
        float3 ex = normalize(DST - SRC); float L = length(DST - SRC);
        float3 oc = ro - SRC; float bq = dot(oc, rd), cq = dot(oc, oc);
        float acc = 0.0;
        for (int i = 0; i < 6; i++) {
            float f = (float(i) + fract(u[40])) / 6.0;
            float r = 0.05 + f * L * 1.02;
            float disc = bq * bq - (cq - r * r); if (disc < 0.0) continue;
            float sq = sqrt(disc);
            for (int k = 0; k < 2; k++) {
                float tt = -bq + (k == 0 ? -sq : sq); if (tt <= 0.0) continue;
                float3 P = ro + rd * tt; if (P.y < 0.012) continue;
                float3 v = normalize(P - SRC); float cosA = dot(v, ex); float th = acos(clamp(cosA, -1.0, 1.0));
                float cone = smoothstep(1.0, 0.72, th);
                float az = atan2(v.z, v.y); float dm = abs(fract(az / TAU * 12.0 + 0.5) - 0.5) / 12.0 * TAU;     // meridians of the dome
                float mer = smoothstep(0.045, 0.0, dm) * 0.55;
                float rimA = smoothstep(0.05, 0.0, abs(th - 0.86)) * 0.8;
                float env = pow(sin(3.14159 * f), 0.8) * (0.45 + 0.55 * smoothstep(0.0, 0.15, f));
                acc += (cone * (0.07 + mer * 0.22) + rimA * cone) * env * (k == 0 ? 1.0 : 0.3);
            }
        }
        // ripples on the glass floor, fanning out to the access point
        {
            float tf = (0.004 - ro.y) / rd.y; float3 F = ro + rd * tf;
            if (tf > 0.0 && length(F.xz) < u[50] && F.x > SRC.x + 0.12 && F.x < DST.x - 0.08) {
                float2 dq = F.xz - SRC.xz; float d = length(dq); float ang = atan2(dq.y, dq.x);
                float per = L * 1.02 / 6.0; float fr = fract((d - 0.05) / per - fract(u[40])); float dring = min(fr, 1.0 - fr) * per;
                float fan = smoothstep(0.80, 0.40, abs(ang));
                float env = smoothstep(0.1, 0.5, d) * smoothstep(L + 0.15, L - 0.3, d);
                acc += (smoothstep(0.022, 0.0, dring) * 0.9 + smoothstep(0.10, 0.0, dring) * 0.25) * fan * env * 0.75;
            }
        }
        float3 sg = raySeg(ro, rd, SRC, DST);
        float sigma = 0.04 + 0.12 * sg.y;
        float beam = exp(-pow(sg.x / sigma, 2.0)) * (0.35 + 0.65 * sin(3.14159 * sg.y)) * 0.20;
        c = fx(c, wc, (acc * 0.55 + beam) * amp, dark); a = max(a, (acc * 0.4 + beam) * amp * 0.5);
        // the cable: a glass tube, lit and carrying light when it is the link, ghosted dashes when not
        float wired = u[43], ghost = u[49];
        float3 cc = float3(u[54], u[55], u[56]);
        float bestD = 1e3; float bestS = 0.0;
        for (int i = 0; i < NSEG; i++) {
            int o = TB + 8 * i;
            float3 q = raySeg(ro, rd, float3(u[o], u[o + 1], u[o + 2]), float3(u[o + 3], u[o + 4], u[o + 5]));
            if (q.x < bestD) { bestD = q.x; bestS = (float(i) + q.y) / float(NSEG); }
        }
        float rad = 0.012; float px = dpr / R;
        float edge = smoothstep(rad + 1.2 * px, rad - 1.2 * px, bestD);
        float dash = smoothstep(0.35, 0.65, abs(fract(bestS * 34.0) - 0.5) * 2.0);
        float lit = max(wired, 0.0);
        float idle = (1.0 - lit) * (0.10 + 0.05 * ghost);
        float flow = lit * (0.45 + 0.55 * pow(0.5 + 0.5 * cos((bestS * 5.0 - u[48]) * 6.2831), 6.0));
        float tube = edge * (0.10 + lit * 0.55 + idle * (0.35 + 0.65 * dash));
        float glowK = smoothstep(rad * 5.0, 0.0, bestD) * lit * 0.22;
        c = fx(c, cc, tube * (0.7 + flow * 0.6) + glowK, dark); a = max(a, tube * 0.7 + glowK);
        return float4(c, a);
    }
    """
}
