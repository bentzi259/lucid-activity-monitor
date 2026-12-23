import Foundation

/// The MSL shared by the Energy, Fans and Battery heroes (same craft as the Storage disc: one analytic full-screen pass that ray-casts
/// a tilted crystal platter and glass objects, plus one point pass for particles; the CPU only writes a uniform array per frame).
/// A scene supplies `sceneObjects`, `planeLayer` and the particle vertex function `hp_vs`; this file supplies the rest.
/// Header of the uniform array (scene data starts at 16): 0 resX 1 resY 2 centreX 3 centreY (screen px of the plane origin) 4 R (px per unit)
/// 5 time 6 dark 7 dpr 8 hovered slot (-1) 9 hover strength 10 platter half width 11 platter half depth.
enum HeroShaderKit {
    static let uniformCount = 128
    static let elev = 0.86, camD = 6.5
    static let prelude = """
    #include <metal_stdlib>
    using namespace metal;
    constant float TAU = 6.2831853;
    constant float SE = \(sin(elev));
    constant float CE = \(cos(elev));
    constant float CD = \(camD);
    constant float TK = 0.09;
    constant float FY = -0.24;
    struct VO { float4 pos [[position]]; };
    vertex VO h_vs(uint vid [[vertex_id]]) {
        float2 p = float2((vid << 1) & 2, vid & 2);
        VO o; o.pos = float4(p * 2.0 - 1.0, 0, 1); return o;
    }
    float h21(float2 p) { p = fract(p * float2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
    float h11(float x) { return fract(sin(x * 91.3458) * 47453.5453); }
    inline float2 projP(float3 P, constant float *u) {
        float3 C = float3(0, CD * SE, CD * CE); float3 fwd = float3(0, -SE, -CE), up = float3(0, CE, -SE);
        float3 v = P - C; float dep = dot(v, fwd); float f = u[4] * CD;
        return float2(u[2] + v.x * f / dep, u[3] - dot(v, up) * f / dep);
    }
    float sdRR(float2 p, float2 h, float r) { float2 q = abs(p) - h + r; return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r; }
    inline float dimK(constant float *u, int slot) {
        int hv = int(u[8]); float hs = u[9]; if (hv < 0) return 1.0;
        return slot == hv ? 1.0 + 0.30 * hs : 1.0 - 0.42 * hs;
    }
    inline float4 dimC(float4 c, float k) { return float4(c.rgb * k, c.a); }
    inline float4 over(float4 a, float4 b) { return float4(a.rgb + b.rgb * (1.0 - a.a), a.a + b.a * (1.0 - a.a)); }
    inline float3 hue(float x) { return 0.5 + 0.5 * float3(sin(x), sin(x + 2.1), sin(x + 4.2)); }

    struct Poly { float4 p[6]; int n; };
    inline Poly boxPoly(float3 c, float3 h) {
        Poly q; q.n = 6;
        q.p[0] = float4(1, 0, 0, c.x + h.x); q.p[1] = float4(-1, 0, 0, -(c.x - h.x));
        q.p[2] = float4(0, 1, 0, c.y + h.y); q.p[3] = float4(0, -1, 0, -(c.y - h.y));
        q.p[4] = float4(0, 0, 1, c.z + h.z); q.p[5] = float4(0, 0, -1, -(c.z - h.z));
        return q;
    }
    inline bool polyRay(Poly q, float3 ro, float3 rd, thread float &t0, thread float &t1, thread float3 &n0, thread float3 &n1) {
        t0 = -1e9; t1 = 1e9; n0 = float3(0, 1, 0); n1 = float3(0, 1, 0);
        for (int i = 0; i < q.n; i++) {
            float3 n = q.p[i].xyz; float den = dot(n, rd); float num = q.p[i].w - dot(n, ro);
            if (fabs(den) < 1e-7) { if (num < 0.0) return false; continue; }
            float t = num / den;
            if (den < 0.0) { if (t > t0) { t0 = t; n0 = n; } } else { if (t < t1) { t1 = t; n1 = n; } }
        }
        return t1 > max(t0, 0.0);
    }
    inline float polyEdge(Poly q, float3 P, constant float *u) {
        float m1 = 1e9, m2 = 1e9;
        for (int i = 0; i < q.n; i++) { float s = max(q.p[i].w - dot(q.p[i].xyz, P), 0.0); if (s < m1) { m2 = m1; m1 = s; } else if (s < m2) m2 = s; }
        return smoothstep(1.6, 0.2, m2 * u[4] / u[7]);
    }
    inline float4 faceShade(constant float *u, Poly q, float3 P, float3 n, float3 rd, float3 tint, float solid, float glow, float rainbow) {
        float dark = u[6];
        float3 L = normalize(float3(-0.45, 0.85, 0.35));
        float edge = polyEdge(q, P, u);
        float fr = pow(1.0 - fabs(dot(n, rd)), 2.5);
        float lam = 0.5 + 0.5 * dot(n, L);
        float3 col = tint * (0.30 + 0.55 * lam) + tint * glow;
        col += rainbow * hue(P.x * 4.0 + P.y * 3.0 + P.z) * (0.12 + 0.5 * fr + 0.3 * lam);
        col = mix(col, dark > 0.5 ? float3(1.0) : tint * 0.6, 0.25 * fr + 0.6 * edge);
        float a = clamp(solid * (0.35 + 0.45 * lam) + 0.38 * fr + 0.55 * edge + glow * 0.5, 0.0, 1.0);
        return float4(col * a, a);
    }
    float4 glassPoly(constant float *u, Poly q, float3 ro, float3 rd, float3 tint, float solid, float glow, float rainbow, float tmax, thread float &th) {
        float t0, t1; float3 n0, n1;
        if (!polyRay(q, ro, rd, t0, t1, n0, n1) || t0 > tmax) return float4(0);
        th = max(t0, 0.0);
        float4 F = faceShade(u, q, ro + rd * max(t0, 0.0), n0, rd, tint, solid, glow, rainbow);
        float4 B = faceShade(u, q, ro + rd * t1, -n1, rd, tint, solid * 0.6, glow * 0.6, rainbow) * 0.75;
        return float4(F.rgb + B.rgb * (1.0 - F.a), F.a + B.a * (1.0 - F.a));
    }
    float4 glassBox(constant float *u, float3 ro, float3 rd, float3 c, float3 h, float3 tint, float solid, float glow, float tmax, thread float &th) {
        return glassPoly(u, boxPoly(c, h), ro, rd, tint, solid, glow, 0.0, tmax, th);
    }
    // a short vertical cylinder (base centre c, radius r, height hh): glass wall, glowing top
    float4 glassCyl(constant float *u, float3 ro, float3 rd, float3 c, float r, float hh, float3 tint, float glow, float tmax, thread float &th) {
        float dark = u[6];
        float2 o = ro.xz - c.xz; float a = dot(rd.xz, rd.xz), b = dot(o, rd.xz), cc = dot(o, o) - r * r;
        float disc = b * b - a * cc;
        float ts = 1e9, tb = 1e9, tt = 1e9;
        if (disc > 0.0 && a > 1e-8) {
            float sq = sqrt(disc);
            float t1 = (-b - sq) / a, t2 = (-b + sq) / a;
            float y1 = ro.y + rd.y * t1, y2 = ro.y + rd.y * t2;
            if (t1 > 0.0 && y1 >= c.y && y1 <= c.y + hh) ts = t1;
            if (t2 > 0.0 && y2 >= c.y && y2 <= c.y + hh) tb = t2;
        }
        float tc = (c.y + hh - ro.y) / rd.y;
        if (tc > 0.0 && length((ro + rd * tc).xz - c.xz) < r) tt = tc;
        float te = min(ts, tt);
        if (te > 1e8 || te > tmax) return float4(0);
        th = te;
        float3 P = ro + rd * te; float4 F;
        if (tt < ts) {
            float rr = length(P.xz - c.xz) / r;
            float rim = smoothstep(0.86, 0.97, rr) * smoothstep(1.02, 0.97, rr);
            float3 col = mix(tint * (0.5 + 0.6 * glow), float3(1.0), smoothstep(0.55, 0.0, rr) * 0.8 * glow + rim * 0.6);
            float al = clamp(0.55 + 0.35 * glow + rim * 0.4, 0.0, 1.0);
            F = float4(col * al, al);
        } else {
            float3 n = normalize(float3(P.x - c.x, 0, P.z - c.z));
            float fr = pow(1.0 - fabs(dot(n, rd)), 2.0); float lam = 0.5 + 0.5 * dot(n, normalize(float3(-0.45, 0.85, 0.35)));
            float topE = smoothstep(0.03, 0.0, (c.y + hh) - P.y) * 0.8; float botE = smoothstep(0.03, 0.0, P.y - c.y) * 0.4;
            float3 col = mix(tint * (0.30 + 0.5 * lam), dark > 0.5 ? float3(1.0) : tint * 0.6, 0.3 * fr + topE + botE);
            float al = clamp(0.30 + 0.35 * fr + topE + botE, 0.0, 1.0);
            F = float4(col * al, al);
        }
        float4 B = float4(0);
        if (tb < 1e8) { float al = 0.22; B = float4(tint * 0.35 * al, al); }
        return float4(F.rgb + B.rgb * (1.0 - F.a), F.a + B.a * (1.0 - F.a));
    }
    inline float4 compose(thread float4 *c, thread float *t, int n) {
        for (int i = 1; i < n; i++) { float4 cc = c[i]; float tt = t[i]; int j = i - 1; while (j >= 0 && t[j] > tt) { c[j + 1] = c[j]; t[j + 1] = t[j]; j--; } c[j + 1] = cc; t[j + 1] = tt; }
        float4 acc = float4(0);
        for (int i = 0; i < n; i++) { acc.rgb += c[i].rgb * (1.0 - acc.a); acc.a += c[i].a * (1.0 - acc.a); }
        return acc;
    }
    #define PUSH(col, tt) { float4 _c = (col); if (_c.a > 0.002) { cs[n] = _c; ts[n] = (tt); n++; } }

    struct PV { float4 pos [[position]]; float4 col; float sz [[point_size]]; };
    inline PV mkP(constant float *u, float3 p, float3 col, float a, float sz) {
        PV o; float2 px = projP(p, u);
        o.pos = float4(px.x / u[0] * 2.0 - 1.0, 1.0 - px.y / u[1] * 2.0, 0, 1);
        float dep = dot(p - float3(0, CD * SE, CD * CE), float3(0, -SE, -CE));
        o.col = float4(col, a); o.sz = sz * u[7] * CD / dep;
        float edge = smoothstep(4.0 * u[7], 40.0 * u[7], px.y) * smoothstep(4.0 * u[7], 40.0 * u[7], u[1] - px.y);
        o.col.a *= edge;
        if (a <= 0.001) { o.pos = float4(2, 2, 2, 1); o.sz = 0; }
        return o;
    }
    """

    static let main = """
    fragment float4 h_fs(VO in [[stage_in]], constant float *u [[buffer(0)]]) {
        float2 ctr = float2(u[2], u[3]); float R = u[4]; float t = u[5]; float dark = u[6]; float dpr = u[7];
        float2 hx = float2(u[10], u[11]);
        float2 s = in.pos.xy - ctr;
        float3 C = float3(0, CD * SE, CD * CE); float3 fwd = float3(0, -SE, -CE), up = float3(0, CE, -SE);
        float3 rd = normalize(fwd * (R * CD) + float3(s.x, 0, 0) - up * s.y);
        float3 ro = C; float pxu = dpr / R;
        float tp = rd.y < -1e-4 ? -ro.y / rd.y : 1e9;
        float4 obj = sceneObjects(u, ro, rd, tp, false);
        float4 base = float4(0);
        float edgeK = smoothstep(0.0, 60.0 * dpr, in.pos.x) * smoothstep(0.0, 60.0 * dpr, u[0] - in.pos.x) * smoothstep(0.0, 50.0 * dpr, u[1] - in.pos.y);
        if (tp < 1e8) {
            float3 P = ro + rd * tp; float sd = sdRR(P.xz, hx, 0.30);
            if (sd < 0.0) {
                float inner = -sd;
                float3 deep = dark > 0.5 ? float3(0.030, 0.040, 0.100) : float3(0.78, 0.81, 0.93);
                float3 mid = dark > 0.5 ? float3(0.060, 0.090, 0.200) : float3(0.87, 0.89, 0.98);
                float3 edgeC = dark > 0.5 ? float3(0.150, 0.260, 0.560) : float3(0.70, 0.74, 0.93);
                float3 c = mix(edgeC, mix(mid, deep, smoothstep(0.2, 1.1, inner)), smoothstep(0.0, 0.34, inner));
                float hu = P.x * 1.1 + P.z * 0.8;
                c += hue(hu + t * 0.05) * smoothstep(0.7, 0.0, inner) * (dark > 0.5 ? 0.030 : 0.05);
                float lip = smoothstep(1.7 * pxu, 0.2 * pxu, fabs(sd + 0.004));
                float lipS = 0.45 + 0.55 * clamp(0.5 - 0.5 * P.x / hx.x + 0.2, 0.0, 1.0);
                c += (dark > 0.5 ? float3(0.55, 0.72, 1.0) : float3(-0.25, -0.25, 0.0)) * lip * (0.35 + 0.5 * lipS);
                float inset = smoothstep(1.4 * pxu, 0.2 * pxu, fabs(inner - 0.13));
                c += (dark > 0.5 ? float3(0.40, 0.55, 1.0) : float3(-0.2, -0.2, 0.0)) * inset * 0.20;
                // ticks along the front lip
                float tz = (inner < 0.11 && P.z > 0.0) ? 1.0 : 0.0;
                float tk = smoothstep(0.9 * pxu, 0.1 * pxu, fabs(fract(P.x * 9.0 + 0.5) - 0.5) / 9.0) * smoothstep(0.11, 0.03, inner) * tz;
                c += (dark > 0.5 ? float3(0.5, 0.65, 1.0) : float3(-0.3, -0.3, 0.0)) * tk * 0.25;
                // stars under the glass
                float cell = 0.07; float2 g = (P.xz + rd.xz / max(0.2, -rd.y) * 0.05) / cell; float2 id = floor(g), f = fract(g);
                float hh = h21(id + 3.0);
                if (hh > 0.82) {
                    float2 sc = float2(0.2 + 0.6 * h21(id + 7.7), 0.2 + 0.6 * h21(id + 3.1));
                    float tw = 0.55 + 0.45 * sin(t * (0.8 + 1.4 * hh) + hh * 60.0);
                    float d = length((f - sc) * cell) * R / dpr;
                    c += (dark > 0.5 ? float3(0.80, 0.88, 1.0) : float3(0.16, 0.18, 0.62)) * smoothstep(1.15, 0.1, d) * tw * (dark > 0.5 ? 0.9 : 1.6);
                }
                float sw = pow(0.5 + 0.5 * cos((P.x * 0.7 + P.z * 0.5) * 2.6 - t * 0.3), 22.0);
                c += (dark > 0.5 ? float3(0.55, 0.7, 1.0) : float3(1.0)) * sw * 0.10;
                base = float4(c, 1.0);
                float4 pl = planeLayer(u, P.xz, t, pxu);
                base = float4(pl.rgb + base.rgb * (1.0 - pl.a), 1.0);
                float4 rf = sceneObjects(u, float3(P.x, 0.0005, P.z), float3(rd.x, -rd.y, rd.z), 1e9, true);
                base.rgb = base.rgb * (1.0 - rf.a * 0.22) + rf.rgb * (dark > 0.5 ? 0.30 : 0.22);
            } else {
                float tw = (-TK - ro.y) / rd.y; float3 Q = ro + rd * tw; float sq = sdRR(Q.xz, hx, 0.30);
                if (sq < 0.0) {
                    float v = clamp(sd / (sd - sq), 0.0, 1.0);
                    float3 body = dark > 0.5 ? mix(float3(0.13, 0.20, 0.42), float3(0.03, 0.05, 0.12), v) : mix(float3(0.80, 0.84, 0.96), float3(0.62, 0.66, 0.84), v);
                    body += (dark > 0.5 ? float3(0.55, 0.75, 1.0) : float3(1.0)) * smoothstep(0.18, 0.0, v) * 0.55;
                    base = float4(body, 1.0);
                } else {
                    float tf = (FY - ro.y) / rd.y; float3 F = ro + rd * tf; float sf = sdRR(F.xz, hx, 0.30);
                    float ha = (dark > 0.5 ? 0.09 : 0.16) * exp(-max(sf, 0.0) * 2.2) * edgeK;
                    float3 hc = dark > 0.5 ? float3(0.20, 0.28, 0.65) : float3(0.30, 0.30, 0.50);
                    base = float4(hc * ha, ha);
                }
            }
        }
        float4 o = float4(obj.rgb + base.rgb * (1.0 - obj.a), obj.a + base.a * (1.0 - obj.a));
        return float4(saturate(o.rgb), saturate(o.a));
    }
    fragment float4 hp_fs(PV in [[stage_in]], float2 pc [[point_coord]], constant float *u [[buffer(0)]]) {
        float d = length(pc - 0.5) * 2.0;
        float a = smoothstep(1.0, 0.45, d) * in.col.a;
        float3 c = mix(in.col.rgb, float3(1.0), 0.35 * smoothstep(0.5, 0.0, d)) * (u[6] > 0.5 ? 1.0 : 0.9);
        return float4(c * a, a);
    }
    """

    static func assemble(scene: String) -> String { prelude + "\n" + scene + "\n" + main }
}
