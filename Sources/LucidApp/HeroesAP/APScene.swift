import AppKit
import simd
import LucidCore
import LucidDesign

/// MSL for the two Apps / Processes heroes, on top of the shared box + platter prelude: instanced records (a line, a travelling pulse
/// and a tip sprite each, 12 floats a record in buffer 1) and a scene layer with a spotlight beam and a scan ring.
/// u[11] flow phase, u[12] beam strength, u[13...15] beam target, u[16...18] beam colour, u[19] scan 0...1 (-1 off), u[20...22] scan colour.
enum APShaders {
    static let common = """
    inline float3 rA(constant float *r, int o) { return float3(r[o], r[o + 1], r[o + 2]); }
    vertex PV l_vs(uint vid [[vertex_id]], constant float *u [[buffer(0)]], constant float *r [[buffer(1)]]) {
        int o = int(vid >> 1) * 12; bool end = (vid & 1) == 1;
        float3 col = rA(r, o + 6); float alpha = r[o + 9];
        float4 sp = sprite(u, end ? rA(r, o + 3) : rA(r, o), col, alpha * (end ? 1.0 : 0.45), 1.0);
        PV p; p.pos = float4(sp.x, sp.y, 0, 1); p.col = float4(col, sp.z); p.sz = 1;
        if (alpha <= 0.002) { p.pos = float4(2, 2, 2, 1); }
        return p;
    }
    fragment float4 l_fs(PV in [[stage_in]]) { return float4(in.col.rgb * in.col.a, in.col.a); }
    vertex PV p_vs(uint vid [[vertex_id]], constant float *u [[buffer(0)]], constant float *r [[buffer(1)]]) {
        int i = int(vid >> 1); int o = i * 12; bool pulse = (vid & 1) == 1;
        float3 a = rA(r, o), b = rA(r, o + 3), col = rA(r, o + 6); float alpha = r[o + 9], pul = r[o + 10], tip = r[o + 11];
        float h = h11(float(i) + 1.7);
        float f = fract(u[11] * (0.30 + 0.45 * h) + h * 7.0);
        float3 pos = pulse ? mix(a, b, f) : b;
        float on = pulse ? pul * smoothstep(0.0, 0.12, f) * smoothstep(1.0, 0.8, f) : (tip > 0.01 ? 1.0 : 0.0);
        float al = on * (pulse ? min(1.0, alpha * 3.0 + 0.2) : alpha);
        float4 sp = sprite(u, pos, mix(col, float3(1.0), pulse ? 0.35 : 0.2), al, pulse ? 3.4 : tip);
        PV p; p.pos = float4(sp.x, sp.y, 0, 1); p.col = float4(col, sp.z); p.sz = sp.w;
        if (al <= 0.003) { p.pos = float4(2, 2, 2, 1); p.sz = 0; }
        return p;
    }
    float4 sceneFX(constant float *u, float3 ro, float3 rd, float dark, float R, float dpr, float4 base) {
        float3 c = base.rgb; float a = base.a; float k = dark > 0.5 ? 1.0 : 0.55;
        if (u[12] > 0.001) {
            float3 T = float3(u[13], u[14], u[15]);
            float3 sg = raySeg(ro, rd, T, T + float3(-0.55, 1.5, -0.35));
            float wid = 0.018 + 0.11 * sg.y;
            float g = exp(-pow(sg.x / wid, 2.0)) * (1.0 - 0.55 * sg.y) * 0.34 * u[12] * k;
            c += float3(u[16], u[17], u[18]) * g; a = max(a, g * 0.6);
        }
        if (u[19] >= 0.0 && rd.y < -0.001) {
            float3 P = ro + rd * (-ro.y / rd.y); float r = length(P.xz);
            float d = (r - u[19] * 1.42) / 0.028;
            float g = exp(-d * d) * (1.0 - u[19]) * 0.55 * step(r, 1.43) * k;
            c += float3(u[20], u[21], u[22]) * g; a = max(a, g * 0.5);
        }
        return float4(c, a);
    }
    """
}

/// What the two heroes share: the camera, hover and pick, the scan ring, the box + record uniforms.
@MainActor
class APSceneView: APHeroMetalView {
    var onHover: ((Int?) -> Void)?
    var onPick: ((String) -> Void)?
    private(set) var hovered: Int?
    var hovS = 0.0
    var flow = 0.0, scan = 0.0
    var beam: (target: SIMD3<Float>, rgb: SIMD3<Float>, strength: Float)?
    var scanRGB = SIMD3<Float>(0.5, 0.8, 1)

    /// Camera elevation of the two heroes: flatter than the shared 0.80 so the round subject is wide and short, like the scene box.
    nonisolated static let elev = 0.85
    var wideScale: CGFloat { 0.37 }
    /// Points per world unit, from the subject (radius ~1.25 plus its towers / needles), not the platter (1.43, which may run off the box).
    var R: CGFloat { wow.cam.radius(max(40, min(bounds.width * wideScale, bounds.height * (bounds.width < bounds.height * 1.8 ? 0.55 : 0.56)))) }
    var centre: CGPoint { wow.cam.centre(CGPoint(x: bounds.midX, y: bounds.height * 0.56), in: bounds.size) }


    override var shaderSource: String { MNHeroShaders.compose(scene: APShaders.common, elev: Self.elev) }
    override var uniformCount: Int { MNHeroCam.uniformCount }
    func currentBoxes() -> [MNHeroBox] { [] }
    /// The hover key (tower rank, domain) under a point; nil for none.
    func hoverKey(at p: NSPoint) -> Int? { nil }
    func pickID(at p: NSPoint) -> String? { nil }
    func hoverChanged() {}

    func setHovered(_ k: Int?) { guard k != hovered else { return }; hovered = k; hoverChanged(); recordsDirty = true; wake(0.6) }
    override func pointerMoved(_ p: NSPoint?) {
        let k = p.flatMap { hoverKey(at: $0) } ?? wow.pinned
        guard k != hovered else { return }
        hovered = k; hoverChanged(); recordsDirty = true; wake(0.6); onHover?(k)
    }
    override func pointerClicked(_ p: NSPoint) { if let id = pickID(at: p) { onPick?(id) } }

    override func settleScene() { hovS = hovered == nil ? 0 : 1 }
    override func stepScene(dt: Double, ambient: Double) {
        hovS += ((hovered == nil ? 0 : 1) - hovS) * min(1, dt * 11)
        flow += dt * ambient; scan = (scan + dt * ambient / 7.5).truncatingRemainder(dividingBy: 1)
    }
    override var sceneFlow: Bool { true }
    override var sceneParticles: Bool { false }

    override func fillUniforms(_ u: inout [Float], width: Int, height: Int, scale s: Float) {
        let boxes = currentBoxes()
        MNHeroCam.header(&u, width: width, height: height, ctr: centre, R: R, scale: s, t: t, dark: dark, hov: hovered.map { Self.boxKind($0) } ?? -1, hovS: hovS, boxes: boxes)
        u[11] = Float(flow.truncatingRemainder(dividingBy: 1000))
        let b = beam
        u[12] = b?.strength ?? 0; u[13] = b?.target.x ?? 0; u[14] = b?.target.y ?? 0; u[15] = b?.target.z ?? 0
        u[16] = b?.rgb.x ?? 0; u[17] = b?.rgb.y ?? 0; u[18] = b?.rgb.z ?? 0
        u[19] = motion == .still ? -1 : Float(scan); u[20] = scanRGB.x; u[21] = scanRGB.y; u[22] = scanRGB.z
        u[36] = 0.0; u[37] = 0.35; u[38] = 0.55; u[39] = 0.95; u[50] = 3.6
        for i in 0..<MNHeroCam.maxTraces { MNHeroCam.trace(&u, i, a: .zero, b: .zero, kind: -9, strength: 0) }
    }
    /// The box `kind` used for the shader's hover dimming (identity by default).
    static func boxKind(_ k: Int) -> Int { k }
    func project(_ p: SIMD3<Double>) -> CGPoint { let o = MNHeroCam.project(p, R: Double(R), elev: Self.elev); return CGPoint(x: centre.x + o.x, y: centre.y + o.y) }
}
