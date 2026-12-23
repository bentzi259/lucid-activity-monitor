import Foundation
import simd

/// One glass box of a hero scene (world units: the platter radius is about 1). `sinRot` tilts it about the X axis around its centre.
struct MNHeroBox: Equatable {
    var c: SIMD3<Float>, h: SIMD3<Float>, rgb: SIMD3<Float>
    var alpha: Float = 0.5, glow: Float = 0, kind: Float = -1, style: Float = 0, sinRot: Float = 0
}

/// The same tilted camera as the Storage disc, as plain functions (the shader has its own copy): used for the pointer and the labels.
enum MNHeroCam {
    static let elev = StorageDiscMap.elev, camD = StorageDiscMap.camD
    static let boxBase = 64, boxStride = 14, maxBoxes = 36
    static let traceBase = boxBase + boxStride * maxBoxes, traceStride = 8, maxTraces = 16
    static let uniformCount = traceBase + traceStride * maxTraces

    /// Screen offset (points, y down, from the platter centre) of a world point; R = points per world unit.
    static func project(_ p: SIMD3<Double>, R: Double, elev: Double = elev) -> CGPoint {
        let se = sin(elev), ce = cos(elev)
        let c = SIMD3(0, camD * se, camD * ce), fwd = SIMD3(0, -se, -ce), up = SIMD3(0, ce, -se)
        let v = p - c, dep = simd_dot(v, fwd), f = R * camD
        return CGPoint(x: v.x * f / dep, y: -simd_dot(v, up) * f / dep)
    }
    /// The ray through a screen offset.
    static func ray(dx: Double, dy: Double, R: Double, elev: Double = elev) -> (o: SIMD3<Double>, d: SIMD3<Double>) {
        let se = sin(elev), ce = cos(elev)
        let c = SIMD3(0, camD * se, camD * ce), fwd = SIMD3(0, -se, -ce), up = SIMD3(0, ce, -se)
        return (c, simd_normalize(fwd * (R * camD) + SIMD3(dx, 0, 0) - up * dy))
    }
    /// Nearest entry distance of a ray into an (un-tilted) box, nil when it misses.
    static func hit(_ b: MNHeroBox, o: SIMD3<Double>, d: SIMD3<Double>) -> Double? {
        let c = SIMD3<Double>(b.c), h = SIMD3<Double>(b.h)
        let inv = 1 / (d + SIMD3(repeating: 1e-9))
        let a = (c - h - o) * inv, bb = (c + h - o) * inv
        let mn = simd_min(a, bb), mx = simd_max(a, bb)
        let t0 = max(mn.x, mn.y, mn.z), t1 = min(mx.x, mx.y, mx.z)
        return t1 >= max(t0, 0) && t0 > 0 ? t0 : nil
    }

    /// Header of the uniform array shared by the heroes (see the shader prelude).
    static func header(_ u: inout [Float], width: Int, height: Int, ctr: CGPoint, R: CGFloat, scale s: Float, t: Double, dark: Bool, hov: Int, hovS: Double, boxes: [MNHeroBox]) {
        u[0] = Float(width); u[1] = Float(height); u[2] = Float(ctr.x) * s; u[3] = Float(ctr.y) * s; u[4] = Float(R) * s
        u[5] = Float(t.truncatingRemainder(dividingBy: 6000)); u[6] = dark ? 1 : 0; u[7] = s; u[8] = Float(hov); u[9] = Float(hovS)
        let n = min(boxes.count, maxBoxes); u[10] = Float(n)
        for i in 0..<n {
            let b = boxes[i], o = boxBase + boxStride * i
            u[o] = b.c.x; u[o + 1] = b.c.y; u[o + 2] = b.c.z; u[o + 3] = b.h.x; u[o + 4] = b.h.y; u[o + 5] = b.h.z
            u[o + 6] = b.rgb.x; u[o + 7] = b.rgb.y; u[o + 8] = b.rgb.z
            u[o + 9] = b.alpha; u[o + 10] = b.glow; u[o + 11] = b.kind; u[o + 12] = b.style; u[o + 13] = b.sinRot
        }
    }
    static func trace(_ u: inout [Float], _ i: Int, a: SIMD3<Float>, b: SIMD3<Float>, kind: Float, strength: Float) {
        guard i < maxTraces else { return }
        let o = traceBase + traceStride * i
        u[o] = a.x; u[o + 1] = a.y; u[o + 2] = a.z; u[o + 3] = b.x; u[o + 4] = b.y; u[o + 5] = b.z; u[o + 6] = kind; u[o + 7] = strength
    }
}

/// MSL shared by both heroes, compiled at run time. Uniforms: 0 resX 1 resY 2 centreX 3 centreY 4 R(px per world unit) 5 time 6 dark 7 dpr 8 hovered kind 9 hover strength 10 box count;
/// 11...35 scene numbers; 36 ring fraction 37-39 ring rgb; 50 platter radius; boxes from 64 (14 floats each); traces from 568 (8 floats: a.xyz b.xyz kind strength).
enum MNHeroShaders {
    static func compose(scene: String, elev: Double = MNHeroCam.elev) -> String { prelude(elev: elev) + scene }
    static func prelude(elev: Double) -> String { """
    #include <metal_stdlib>
    using namespace metal;
    constant float TAU = 6.2831853;
    constant float SE = \(sin(elev));
    constant float CE = \(cos(elev));
    constant float CD = \(MNHeroCam.camD);
    constant int MAXB = \(MNHeroCam.maxBoxes);
    constant int BB = \(MNHeroCam.boxBase);
    constant int BS = \(MNHeroCam.boxStride);
    constant int TB = \(MNHeroCam.traceBase);
    constant int MAXT = \(MNHeroCam.maxTraces);
    constant float TK = 0.085;

    struct VO { float4 pos [[position]]; };
    vertex VO d_vs(uint vid [[vertex_id]]) {
        float2 p = float2((vid << 1) & 2, vid & 2);
        VO o; o.pos = float4(p * 2.0 - 1.0, 0, 1); return o;
    }
    float h21(float2 p) { p = fract(p * float2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
    float h11(float x) { return fract(sin(x * 91.3458) * 47453.5453); }
    inline float2 proj(float3 P, float2 ctr, float R) {
        float3 C = float3(0, CD * SE, CD * CE); float3 fwd = float3(0, -SE, -CE), up = float3(0, CE, -SE);
        float3 v = P - C; float dep = dot(v, fwd); float f = R * CD;
        return float2(ctr.x + v.x * f / dep, ctr.y - dot(v, up) * f / dep);
    }
    inline float bf(constant float *u, int i, int k) { return u[BB + BS * i + k]; }
    // closest approach of a ray to a segment: x = distance, y = parameter along the segment, z = ray distance
    inline float3 raySeg(float3 ro, float3 rd, float3 A, float3 B) {
        float3 q = A - ro, e = B - A; float ee = dot(e, e), de = dot(rd, e), dw = dot(rd, q), ew = dot(e, q);
        float s = clamp((de * dw - ew) / max(ee - de * de, 1e-6), 0.0, 1.0);
        float t = dw + de * s; return float3(length(q + e * s - rd * t), s, t);
    }
    inline float segDist2(float2 p, float2 a, float2 b, thread float &s) {
        float2 e = b - a; s = clamp(dot(p - a, e) / max(dot(e, e), 1e-6), 0.0, 1.0); return length(p - a - e * s);
    }

    // light etched on a surface at height y: traces of one kind; pulses travel along them (phase `ph`, density `den`)
    float3 traceGlow(constant float *u, float2 xz, float kindWant, float R, float dpr, float t, float ph, float den, float3 colr) {
        float3 acc = float3(0); float px = dpr / R;
        for (int i = 0; i < MAXT; i++) {
            int o = TB + 8 * i; if (abs(u[o + 6] - kindWant) > 0.1) continue;
            float s; float d = segDist2(xz, float2(u[o], u[o + 2]), float2(u[o + 3], u[o + 5]), s);
            float line = smoothstep(1.3 * px, 0.2 * px, d) * 0.30;
            float lane = h11(float(i) * 3.7);
            float f1 = fract(s * 1.0 * 2.0 - ph * (0.8 + 0.4 * lane) + lane);
            float f2 = fract(s * 2.0 + ph * (0.7 + 0.5 * lane) + lane * 2.0);
            float pulse = (exp(-f1 * 7.0) + exp(-f2 * 9.0)) * den;
            float glowK = smoothstep(7.0 * px, 0.0, d);
            acc += colr * (line * (0.55 + 0.45 * u[o + 7]) + glowK * pulse * 0.55 + line * pulse * 1.4);
        }
        return acc;
    }

    struct BH { bool ok; float t0, t1; float3 nw, nl, l0, l1; int ax1; };
    inline BH boxHit(constant float *u, int i, float3 ro, float3 rd) {
        BH r; r.ok = false; r.t0 = 0; r.t1 = 0; r.nw = float3(0); r.nl = float3(0); r.l0 = float3(0); r.l1 = float3(0); r.ax1 = 0;
        float3 c = float3(bf(u, i, 0), bf(u, i, 1), bf(u, i, 2)), h = float3(bf(u, i, 3), bf(u, i, 4), bf(u, i, 5));
        float sn = bf(u, i, 13), cs = sqrt(max(0.0, 1.0 - sn * sn));
        float3 o = ro - c;
        float3 oo = float3(o.x, cs * o.y + sn * o.z, -sn * o.y + cs * o.z);
        float3 dd = float3(rd.x, cs * rd.y + sn * rd.z, -sn * rd.y + cs * rd.z);
        float3 inv = 1.0 / (dd + float3(1e-7));
        float3 a = (-h - oo) * inv, b = (h - oo) * inv;
        float3 mn = min(a, b), mx = max(a, b);
        float t0 = max(max(mn.x, mn.y), mn.z), t1 = min(min(mx.x, mx.y), mx.z);
        if (t1 < t0 || t0 <= 0.0) return r;
        r.ok = true; r.t0 = t0; r.t1 = t1;
        float3 n = float3(0);
        if (mn.x >= mn.y && mn.x >= mn.z) n.x = -sign(dd.x); else if (mn.y >= mn.z) n.y = -sign(dd.y); else n.z = -sign(dd.z);
        r.nl = n; r.nw = float3(n.x, cs * n.y - sn * n.z, sn * n.y + cs * n.z);
        r.l0 = oo + dd * t0; r.l1 = oo + dd * t1;
        r.ax1 = (mx.x <= mx.y && mx.x <= mx.z) ? 0 : (mx.y <= mx.z ? 1 : 2);
        return r;
    }
    inline float edgeD(float3 l, float3 h, int ax) {
        float3 d = h - abs(l);
        return ax == 0 ? min(d.y, d.z) : (ax == 1 ? min(d.x, d.z) : min(d.x, d.y));
    }

    float4 shadeBox(constant float *u, int i, BH b, float t, float dark, float R, float dpr, int hov, float hovS, float3 ro, float3 rd) {
        if (int(round(bf(u, i, 12))) == 9) return float4(0);          // invisible footprint (only casts a contact shadow)
        float3 tint = float3(bf(u, i, 6), bf(u, i, 7), bf(u, i, 8)); float alpha = bf(u, i, 9), glow = bf(u, i, 10);
        int kind = int(round(bf(u, i, 11))), style = int(round(bf(u, i, 12)));
        float3 h = float3(bf(u, i, 3), bf(u, i, 4), bf(u, i, 5));
        int ax = abs(b.nl.x) > 0.5 ? 0 : (abs(b.nl.y) > 0.5 ? 1 : 2);
        float3 l = b.l0; float3 wp = ro + rd * b.t0;
        float de = edgeD(l, h, ax) * R / dpr;
        float de2 = edgeD(b.l1, h, b.ax1) * R / dpr;
        bool top = b.nw.y > 0.6, front = b.nw.z > 0.35;
        float light = top ? 1.0 : (front ? 0.66 : 0.46);
        float hv = (hov >= 0 && kind == hov) ? hovS : 0.0;
        float dim = (hov >= 0 && kind >= 0 && kind != hov) ? 1.0 - 0.5 * hovS : 1.0;
        float3 col = tint * (0.26 + 0.62 * light);
        float a = alpha; float3 add = float3(0); float addA = 0;
        float sw = pow(0.5 + 0.5 * cos((wp.x * 0.9 + wp.z * 0.5) * 3.4 - t * 0.32), 16.0);
        float rim = smoothstep(1.7, 0.25, de);
        float2 fc = ax == 0 ? l.zy : (ax == 1 ? l.xz : l.xy);     // face coordinates, world units
        if (style == 0 || style == 7) {
            if (!top) { float ln = pow(0.5 + 0.5 * cos(l.y * 290.0), 10.0); col += tint * ln * 0.30 + float3(ln * 0.05); }
            col += float3(1.0) * sw * (top ? 0.20 : 0.07);
        } else if (style == 1) {
            if (top) {
                float2 g = (fc + h.xz) / 0.085; float2 id = floor(g), f = fract(g); float hh = h21(id + 5.0);
                float gap = smoothstep(0.04, 0.10, min(min(f.x, 1.0 - f.x), min(f.y, 1.0 - f.y)));
                float3 tc = mix(float3(0.25, 0.55, 1.0), float3(0.70, 0.40, 1.0), hh);
                float hot = step(0.80, hh) * (0.5 + 0.5 * sin(t * (0.9 + 1.6 * hh) + hh * 50.0));
                float act = u[15];
                col = mix(col * 0.35, tc * (0.28 + 0.0 * hh), gap) + tc * hot * (0.35 + 0.9 * act) * gap;
                add += tc * hot * (0.15 + 0.5 * act) * gap;
                col += float3(1.0) * sw * 0.18;
            } else { col *= 0.8; }
        } else if (style == 2) {
            float2 g = (ax == 1 ? fc : float2(fc.x, fc.y - t * 0.03)) / 0.021; float2 id = floor(g), f = fract(g); float hh = h21(id + 2.0);
            float d = length(f - 0.5 + (hh - 0.5) * 0.45);
            float pt = smoothstep(0.34, 0.06, d) * (0.55 + 0.45 * sin(t * 2.2 + hh * 40.0));
            col = tint * (0.30 + 0.30 * light) + tint * pt * 1.1 + float3(1.0) * pt * 0.25;
            a = alpha * (0.62 + 0.38 * pt);
        } else if (style == 3) {
            col = tint * 0.5; a = alpha * (0.7 + 0.5 * sw * 3.0);
            if (!top) { float ln = pow(0.5 + 0.5 * cos((l.y + t * 0.02) * 190.0), 14.0); a += ln * 0.05; }
        } else if (style == 4) {
            if (top) {
                float2 pg = (fc + h.xz) / 0.07; float2 pf = fract(pg) - 0.5;
                col += tint * smoothstep(0.12, 0.03, length(pf)) * 0.30;
                col += traceGlow(u, wp.xz, 0.0, R, dpr, t, u[11], u[12], float3(u[16], u[17], u[18])) * 1.4;
            }
            col += float3(1.0) * sw * (top ? 0.12 : 0.05);
        } else if (style == 5) {
            if (b.nl.z > 0.5 && ax == 2) {
                float v = clamp((l.y + h.y) / (2.0 * h.y), 0.0, 1.0);
                float3 disp = mix(tint * 0.9, tint * 0.25 + float3(0.02, 0.05, 0.12), v) * (0.8 + 0.4 * sw) + float3(0.15, 0.35, 0.6) * pow(max(0.0, 1.0 - abs(v - 0.15) * 4.0), 2.0) * 0.4;
                disp += tint * (0.05 * sin(l.y * 700.0 + t * 2.0));
                float inside = smoothstep(4.5, 7.0, de);                         // a dark glass bezel round the lit display
                col = mix(float3(0.03, 0.05, 0.12) + tint * 0.05, disp, inside);
                a = 0.96;
            }
        } else if (style == 6) {
            float pulse = 0.65 + 0.35 * sin(t * 3.0 + float(i) * 1.7);
            col = tint * (0.5 + glow * pulse * 1.6); add += tint * glow * pulse * 0.6; a = 1.0;
        } else if (style == 8) {
            if (top) {
                float2 g = (fc + h.xz) / float2(0.10, 0.09); float2 id = floor(g), f = fract(g);
                float chip = step(0.12, f.x) * step(f.x, 0.88) * step(0.15, f.y) * step(f.y, 0.85) * step(0.2, h21(id + 9.0));
                col += tint * chip * 0.45; add += tint * chip * glow * 0.2;
            }
            col += float3(1.0) * sw * 0.10;
        }
        col += tint * glow * 0.5 + float3(1.0) * hv * 0.12;
        float3 rimC = mix(tint, float3(1.0), 0.72);
        col = mix(col, rimC, rim * (style == 6 ? 0.0 : (0.42 + 0.40 * hv + (style == 3 ? 0.15 : 0.0))));
        if (style == 3) a = max(a, rim * 0.55);
        float back = smoothstep(1.3, 0.2, de2) * 0.34 * (style == 3 ? 1.4 : 1.0);
        add += rimC * back * 0.5; addA += back * 0.22;
        a = clamp(a, 0.0, 1.0) * dim;
        return float4(col * a * dim + add * dim, saturate(a + addA * dim));
    }

    float4 boxLayer(constant float *u, float3 ro, float3 rd, float dark, float R, float dpr, int hov, float hovS) {
        int nb = int(u[10]); float tt[MAXB]; int ix[MAXB]; int n = 0;
        for (int i = 0; i < nb; i++) {
            BH b = boxHit(u, i, ro, rd); if (!b.ok) continue;
            int k = n; while (k > 0 && tt[k - 1] < b.t0) { tt[k] = tt[k - 1]; ix[k] = ix[k - 1]; k--; }
            tt[k] = b.t0; ix[k] = i; n++;
        }
        float4 o = float4(0);
        for (int k = 0; k < n; k++) {
            BH b = boxHit(u, ix[k], ro, rd);
            float4 f = shadeBox(u, ix[k], b, u[5], dark, R, dpr, hov, hovS, ro, rd);
            o = f + o * (1.0 - f.a);
        }
        return o;
    }

    float sdBox2(float2 p, float2 h) { float2 d = abs(p) - h; return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0); }

    // the crystal platter: glass top, depth, grooves, stars, a lit ring (fraction u[36] of the turn in colour u[37..39]), box reflections and light spilling from the boxes
    float4 floorLayer(constant float *u, float3 ro, float3 rd, float dark, float R, float dpr, int hov, float hovS, float edgeK) {
        float Rp = u[50]; float t = u[5];
        float px = dpr / R;
        float t0 = -ro.y / rd.y; float3 P0 = ro + rd * t0; float2 q = P0.xz / Rp; float r0 = length(q);
        if (r0 <= 1.0) {
            float a0 = atan2(q.x, -q.y); a0 = a0 - TAU * floor(a0 / TAU);
            float3 deep = dark > 0.5 ? float3(0.030, 0.040, 0.100) : float3(0.78, 0.81, 0.94);
            float3 mid  = dark > 0.5 ? float3(0.060, 0.090, 0.200) : float3(0.87, 0.89, 0.98);
            float3 edge = dark > 0.5 ? float3(0.150, 0.250, 0.540) : float3(0.70, 0.74, 0.93);
            float3 c = mix(deep, mid, smoothstep(0.95, 0.10, r0));
            c = mix(c, edge, smoothstep(0.80, 1.0, r0) * 0.6);
            float hue = a0 * 2.0 + r0 * 3.0;
            c += float3(0.5 + 0.5 * sin(hue), 0.5 + 0.5 * sin(hue + 2.1), 0.5 + 0.5 * sin(hue + 4.2)) * smoothstep(0.35, 0.95, r0) * (dark > 0.5 ? 0.035 : 0.05);
            c *= 1.0 - (dark > 0.5 ? 0.0 : 0.10) * smoothstep(0.3, 1.0, r0);
            // fine concentric grooves
            float gr = abs(fract(r0 * 14.0) - 0.5) / 14.0 * Rp;
            c += (dark > 0.5 ? float3(0.30, 0.38, 0.75) : float3(-0.14, -0.14, -0.05)) * smoothstep(1.1 * px, 0.2 * px, gr) * 0.075 * smoothstep(0.1, 0.4, r0);
            // ticks on the outer lip
            float tr = (r0 - 0.955) / 0.03;
            if (tr > 0.0 && tr < 1.0) {
                float stepA = TAU / 160.0; float d1 = abs(fract(a0 / stepA + 0.5) - 0.5) * stepA * r0 * Rp / px;
                float dm = abs(fract(a0 / (stepA * 8.0) + 0.5) - 0.5) * stepA * 8.0 * r0 * Rp / px;
                c += (dark > 0.5 ? float3(0.55, 0.7, 1.0) : float3(-0.35, -0.35, -0.1)) * smoothstep(0.8, 0.15, d1) * step(tr, dm < 0.9 ? 1.0 : 0.5) * (dm < 0.9 ? 0.5 : 0.26);
            }
            // stars under the glass
            float2 sp2 = P0.xz + rd.xz / max(0.2, -rd.y) * 0.05; float cell = 0.06; float2 g = sp2 / cell, id = floor(g), f = fract(g);
            float hh = h21(id + 3.0);
            if (hh > 0.82) {
                float2 sc = float2(0.2 + 0.6 * h21(id + 7.7), 0.2 + 0.6 * h21(id + 3.1));
                float tw = 0.55 + 0.45 * sin(t * (0.8 + 1.4 * hh) + hh * 60.0);
                float d = length((f - sc) * cell) * R / dpr;
                c += (dark > 0.5 ? float3(0.8, 0.88, 1.0) : float3(0.16, 0.18, 0.62)) * smoothstep(1.15, 0.1, d) * tw * (0.5 + 0.5 * h21(id + 1.9)) * (dark > 0.5 ? 0.9 : 1.6);
            }
            // light spilling from the boxes and their contact shadow
            int nb = int(u[10]);
            for (int i = 0; i < nb; i++) {
                float yb = bf(u, i, 1) - bf(u, i, 4); if (yb > 0.12 || bf(u, i, 12) > 5.5 && bf(u, i, 12) < 6.5) continue;
                float d = sdBox2(P0.xz - float2(bf(u, i, 0), bf(u, i, 2)), float2(bf(u, i, 3), bf(u, i, 5)));
                float3 tc = float3(bf(u, i, 6), bf(u, i, 7), bf(u, i, 8));
                if (bf(u, i, 12) > 2.5 && bf(u, i, 12) < 3.5) continue;
                float k = exp(-max(d, 0.0) * 11.0) * bf(u, i, 9);
                c = mix(c, c * (dark > 0.5 ? 0.55 : 0.80), k * 0.35 * smoothstep(0.0, 0.02, d + 0.02));
                c += tc * k * (0.05 + 0.10 * bf(u, i, 10)) * (dark > 0.5 ? 1.0 : 0.6);
            }
            c += traceGlow(u, P0.xz, 1.0, R, dpr, t, u[13], u[14], float3(u[19], u[20], u[21])) * (dark > 0.5 ? 1.0 : 0.8);
            // the ring
            float3 ringC = float3(u[37], u[38], u[39]);
            float rr = abs(r0 - 0.925) * Rp / px;
            float lit = a0 / TAU < u[36] ? 1.0 : 0.0;
            float head = exp(-fmod(a0 / TAU - t * 0.035 + 4.0, 1.0) * 14.0);
            float base = smoothstep(1.2, 0.2, rr);
            c += ringC * base * (0.10 + lit * (0.60 + 0.5 * head * (u[36] > 0.01 ? 1.0 : 0.0))) * (dark > 0.5 ? 1.0 : 0.85);
            c += ringC * smoothstep(7.0, 0.0, rr) * lit * 0.10;
            // bevel and a slow specular band
            float lip = smoothstep(1.6 * px / Rp, 0.2 * px / Rp, abs(r0 - 0.992));
            float lipS = 0.5 + 0.5 * dot(normalize(q + 1e-5), normalize(float2(-0.6, -0.8)));
            c += (dark > 0.5 ? float3(0.65, 0.8, 1.0) : float3(-0.25, -0.25, 0.0)) * lip * (0.25 + 0.5 * lipS);
            float spc = pow(0.5 + 0.5 * cos((P0.x * 0.9 + P0.z * 0.5) * 2.4 - t * 0.3), 22.0);
            c += (dark > 0.5 ? float3(0.55, 0.7, 1.0) : float3(1.0)) * spc * 0.10 * (1.0 - smoothstep(0.9, 1.0, r0));
            // reflection of the boxes in the glass
            float fres = pow(1.0 - abs(rd.y), 2.5) * 0.7 + 0.12;
            float4 rf = boxLayer(u, P0 + float3(0, 0.0005, 0), float3(rd.x, -rd.y, rd.z), dark, R, dpr, hov, hovS);
            c = c * (1.0 - rf.a * fres * 0.55) + rf.rgb * fres * (dark > 0.5 ? 0.45 : 0.32);
            return float4(saturate(c), 1.0);
        }
        // the side of the platter
        float A = dot(rd.xz, rd.xz), B = dot(ro.xz, rd.xz), Cc = dot(ro.xz, ro.xz) - Rp * Rp;
        float dis = B * B - A * Cc;
        if (dis > 0.0) {
            float tw = (-B - sqrt(dis)) / A; float3 Pw = ro + rd * tw;
            if (tw > 0.0 && Pw.y <= 0.0 && Pw.y >= -TK) {
                float v = clamp(-Pw.y / TK, 0.0, 1.0);
                float3 body = dark > 0.5 ? mix(float3(0.10, 0.16, 0.34), float3(0.03, 0.05, 0.12), v) : mix(float3(0.80, 0.84, 0.96), float3(0.62, 0.66, 0.84), v);
                body += (dark > 0.5 ? float3(0.55, 0.75, 1.0) : float3(1.0)) * smoothstep(0.16, 0.0, v) * 0.55;
                body += float3(1.0) * pow(max(0.0, 0.5 + 0.5 * dot(normalize(Pw.xz), normalize(float2(-0.7, 0.7)))), 6.0) * 0.14 * (1.0 - v);
                body += float3(u[37], u[38], u[39]) * (u[36] > 0.01 ? 0.10 : 0.0) * (1.0 - v);
                return float4(body, 1.0);
            }
        }
        // soft contact halo around the platter
        float tf = (-TK - 0.12 - ro.y) / rd.y; float3 F = ro + rd * tf; float rF = length(F.xz) / Rp;
        float halo = smoothstep(1.55, 0.98, rF);
        float3 hc = dark > 0.5 ? float3(0.20, 0.28, 0.65) * 0.07 * halo : float3(0.30, 0.30, 0.50) * 0.4;
        float ha = (dark > 0.5 ? 0.07 * halo : 0.16 * halo) * edgeK;
        return float4(hc * ha, ha);
    }

    float4 sceneFX(constant float *u, float3 ro, float3 rd, float dark, float R, float dpr, float4 base);
    fragment float4 d_fs(VO in [[stage_in]], constant float *u [[buffer(0)]]) {
        float2 ctr = float2(u[2], u[3]); float R = u[4]; float dark = u[6]; float dpr = u[7]; int hov = int(round(u[8]));
        float2 s = in.pos.xy - ctr; float Rp = u[50];
        if (s.y < -1.5 * R || s.y > 1.35 * Rp * R || abs(s.x) > 1.35 * Rp * R) return float4(0);
        float edgeK = smoothstep(0.0, 70.0 * dpr, in.pos.x) * smoothstep(0.0, 70.0 * dpr, u[0] - in.pos.x) * smoothstep(0.0, 60.0 * dpr, u[1] - in.pos.y)
            * smoothstep(1.32, 0.95, abs(s.x) / (Rp * R)) * smoothstep(1.30, 0.95, s.y / (Rp * R)) * smoothstep(-1.5, -1.0, s.y / R);
        float3 C = float3(0, CD * SE, CD * CE); float3 fwd = float3(0, -SE, -CE), up = float3(0, CE, -SE);
        float3 rd = normalize(fwd * (R * CD) + float3(s.x, 0, 0) - up * s.y);
        float4 fl = floorLayer(u, C, rd, dark, R, dpr, hov, u[9], edgeK);
        { float2 nn = abs(in.pos.xy / float2(u[0], u[1]) * 2.0 - 1.0); fl *= 1.0 - smoothstep(0.45, 0.85, max(nn.x, nn.y)); }   // the glass floor is clear well inside the scene edges
        float4 bx = boxLayer(u, C, rd, dark, R, dpr, hov, u[9]);
        float4 o = bx + fl * (1.0 - bx.a);
        o = sceneFX(u, C, rd, dark, R, dpr, o);
        float lum = max(o.r, max(o.g, o.b));
        return float4(saturate(o.rgb), saturate(max(o.a, lum * 0.7)));
    }

    struct PV { float4 pos [[position]]; float4 col; float sz [[point_size]]; };
    fragment float4 p_fs(PV in [[stage_in]], float2 pc [[point_coord]], constant float *u [[buffer(0)]]) {
        float d = length(pc - 0.5) * 2.0;
        float a = smoothstep(1.0, 0.35, d) * in.col.a;
        float3 c = mix(in.col.rgb, float3(1.0), 0.45 * smoothstep(0.5, 0.0, d)) * (u[6] > 0.5 ? 1.0 : 0.9);
        return float4(c * a, a);
    }
    inline float4 sprite(constant float *u, float3 p, float3 col, float alpha, float size) {
        float R = u[4]; float2 ctr = float2(u[2], u[3]); float dpr = u[7];
        float2 px = proj(p, ctr, R);
        float3 C = float3(0, CD * SE, CD * CE); float dep = dot(p - C, float3(0, -SE, -CE));
        float edgeFade = smoothstep(4.0 * dpr, 40.0 * dpr, px.y) * smoothstep(4.0 * dpr, 40.0 * dpr, u[1] - px.y);
        return float4(px.x / u[0] * 2.0 - 1.0, 1.0 - px.y / u[1] * 2.0, alpha * edgeFade, size * dpr * CD / dep);
    }
    """ }
}
