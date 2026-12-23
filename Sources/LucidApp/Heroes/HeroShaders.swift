import Foundation

/// MSL shared by the heroes, compiled at run time (the command line tools have no metal compiler). One analytic full-screen pass per hero:
/// a tilted 3D crystal platter (the Storage disc's glass, its ticks, stars and rim) with the hero's own scene standing on it.
/// Colours are written for the dark card; light mode swaps the palette in a few places (`dark` < 0.5).
enum HeroShaders {
    static let elev = StorageDiscMap.elev, camD = StorageDiscMap.camD, thick = StorageDiscMap.thick, floorY = StorageDiscMap.floorY

    static let prelude = prelude(elev: elev, camD: camD)
    /// The shared MSL with its own camera (the CPU hero looks down at 1.10 rad from 9 radii).
    static func prelude(elev: Double, camD: Double) -> String { """
    #include <metal_stdlib>
    using namespace metal;
    constant float TAU = 6.2831853;
    constant float SE = \(sin(elev));
    constant float CE = \(cos(elev));
    constant float CD = \(camD);
    constant float TK = \(thick);
    constant float FY = \(floorY);
    constant float2 ATL = float2(\(HeroAtlas.width).0, \(HeroAtlas.height).0);

    struct VO { float4 pos [[position]]; };
    vertex VO h_vs(uint vid [[vertex_id]]) {
        float2 p = float2((vid << 1) & 2, vid & 2);
        VO o; o.pos = float4(p * 2.0 - 1.0, 0, 1); return o;
    }
    float h21(float2 p) { p = fract(p * float2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
    float h11(float x) { return fract(sin(x * 91.3458) * 47453.5453); }
    float vnoise(float2 p) {
        float2 i = floor(p), f = fract(p); f = f * f * (3.0 - 2.0 * f);
        return mix(mix(h21(i), h21(i + float2(1, 0)), f.x), mix(h21(i + float2(0, 1)), h21(i + float2(1, 1)), f.x), f.y);
    }
    inline float ease(float x) { x = saturate(x); return x * x * (3.0 - 2.0 * x); }

    // ray against a box: near and far distance, normal of the near face
    inline bool boxHit(float3 ro, float3 rd, float3 c, float3 h, thread float &t0, thread float &t1, thread float3 &n) {
        float3 inv = 1.0 / rd; float3 a = (c - h - ro) * inv, b = (c + h - ro) * inv;
        float3 mn = min(a, b), mx = max(a, b);
        t0 = max(max(mn.x, mn.y), mn.z); t1 = min(min(mx.x, mx.y), mx.z);
        if (t1 < max(t0, 0.0)) return false;
        n = (mn.x >= mn.y && mn.x >= mn.z) ? float3(-sign(rd.x), 0, 0) : (mn.y >= mn.z ? float3(0, -sign(rd.y), 0) : float3(0, 0, -sign(rd.z)));
        return true;
    }
    // distance (world units) from a point on a box face to the nearest edge of that face
    inline float edgeD(float3 p, float3 c, float3 h, float3 n) {
        float3 q = h - abs(p - c); float m = 1e3;
        if (abs(n.x) < 0.5) m = min(m, q.x);
        if (abs(n.y) < 0.5) m = min(m, q.y);
        if (abs(n.z) < 0.5) m = min(m, q.z);
        return m;
    }
    // coverage of a label of the atlas laid on the ground plane: band = (x, y, w, h) texels, rect = (x0, x1, z0, z1) world, z0 = far edge
    inline float lab(texture2d<float> tx, sampler sm, float4 band, float4 rect, float3 P, float pxu) {
        float2 uv = float2((P.x - rect.x) / (rect.y - rect.x), (P.z - rect.z) / (rect.w - rect.z));
        if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) return 0.0;
        float lod = log2(max(1.0, band.z / (rect.y - rect.x) * pxu));
        return tx.sample(sm, (band.xy + uv * band.zw) / ATL, level(lod)).r;
    }
    // the same for a label standing on a vertical plane facing +z: u along x, v along y (y0 = bottom)
    inline float labV(texture2d<float> tx, sampler sm, float4 band, float4 rect, float2 xy, float pxu) {
        float2 uv = float2((xy.x - rect.x) / (rect.y - rect.x), 1.0 - (xy.y - rect.z) / (rect.w - rect.z));
        if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) return 0.0;
        float lod = log2(max(1.0, band.z / (rect.y - rect.x) * pxu));
        return tx.sample(sm, (band.xy + uv * band.zw) / ATL, level(lod)).r;
    }
    // premultiplied "over"
    inline float4 over(float4 top, float4 bot) { return top + bot * (1.0 - top.a); }
    // light that adds (dark card) or tints (light card)
    inline float4 glowOf(float3 c, float g, float dark) { return dark > 0.5 ? float4(c * g, 0.0) : float4(c * g * 0.85, saturate(g) * 0.55); }
    // a vertical beam: closest approach of the ray to an axis, the chord through a soft cylinder, faded along its height
    inline float beam(float3 ro, float3 rd, float2 axis, float y0, float y1, float rad) {
        float2 o = ro.xz - axis; float2 d = rd.xz; float a = dot(d, d);
        if (a < 1e-7) return 0.0;
        float tc = -dot(o, d) / a; if (tc < 0.0) return 0.0;
        float dist = length(o + d * tc); if (dist > rad) return 0.0;
        float chord = sqrt(max(0.0, rad * rad - dist * dist)) / sqrt(a) * 2.0 * sqrt(a);   // length of the chord projected on the ground
        float ym = ro.y + rd.y * tc;
        float vy = smoothstep(y0 - 0.005, y0 + 0.04, ym) * smoothstep(y1, y1 - 0.18, ym);
        float prof = 1.0 - dist / rad;
        return prof * prof * chord / rad * vy;
    }

    // the crystal platter top, seen at P: depth gradient, hairlines, a prism tint, ticks on the lip, stars under the glass
    float3 discBase(float3 P, float3 rd, float t, float dark, float R, float dpr, float pulse, float3 pulseCol) {
        float r = length(P.xz); float a = atan2(P.x, -P.z); float pxu = 1.0 / R;
        float3 deep = dark > 0.5 ? float3(0.030, 0.040, 0.095) : float3(0.78, 0.81, 0.93);
        float3 mid  = dark > 0.5 ? float3(0.055, 0.085, 0.180) : float3(0.86, 0.88, 0.97);
        float3 edge = dark > 0.5 ? float3(0.150, 0.250, 0.520) : float3(0.70, 0.74, 0.92);
        float3 c = mix(deep, mid, smoothstep(0.95, 0.15, r));
        c = mix(c, edge, smoothstep(0.80, 1.0, r) * 0.6);
        float hue = a * 2.0 + r * 3.0 + t * 0.04;
        c += float3(0.5 + 0.5 * sin(hue), 0.5 + 0.5 * sin(hue + 2.1), 0.5 + 0.5 * sin(hue + 4.2)) * smoothstep(0.35, 0.95, r) * (dark > 0.5 ? 0.035 : 0.05);
        c *= 1.0 - (dark > 0.5 ? 0.0 : 0.10) * smoothstep(0.3, 1.0, r);
        float3 line = dark > 0.5 ? float3(0.30, 0.38, 0.75) : float3(-0.14, -0.14, -0.05);
        for (int i = 0; i < 3; i++) {
            float rr = 0.42 + 0.19 * float(i);
            c += line * smoothstep(1.1 * pxu, 0.2 * pxu, abs(r - rr)) * 0.10;
        }
        // ticks every 3 degrees on the outer lip, a longer one every 30
        float tr = (r - 0.955) / 0.03;
        if (tr > 0.0 && tr < 1.0) {
            float stepA = TAU / 120.0; float aa = a < 0.0 ? a + TAU : a;
            float d1 = abs(fract(aa / stepA + 0.5) - 0.5) * stepA * r * R / dpr;
            float dm = abs(fract(aa / (stepA * 10.0) + 0.5) - 0.5) * stepA * 10.0 * r * R / dpr;
            bool major = dm < 0.9;
            float ln = smoothstep(0.8, 0.15, d1) * step(tr, major ? 1.0 : 0.5);
            c += (dark > 0.5 ? float3(0.55, 0.7, 1.0) : float3(-0.35, -0.35, -0.1)) * ln * (major ? 0.5 : 0.26);
        }
        // lip
        float lip = smoothstep(1.6 * pxu, 0.2 * pxu, abs(r - 0.992));
        float lipS = 0.5 + 0.5 * dot(normalize(P.xz + 1e-5), normalize(float2(-0.6, -0.8)));
        c += (dark > 0.5 ? float3(0.65, 0.8, 1.0) : float3(-0.25, -0.25, 0.0)) * lip * (0.25 + 0.5 * lipS);
        // stars under the glass
        float2 sp2 = P.xz + rd.xz / max(0.2, -rd.y) * 0.05;
        float cell = 0.05; float2 g = sp2 / cell; float2 id = floor(g); float2 f = fract(g);
        float h = h21(id + 3.0);
        if (h > 0.80) {
            float2 sc = float2(0.2 + 0.6 * h21(id + 7.7), 0.2 + 0.6 * h21(id + 3.1));
            float tw = 0.55 + 0.45 * sin(t * (0.8 + 1.4 * h) + h * 60.0);
            float d = length((f - sc) * cell) * R / dpr;
            float star = smoothstep(1.15, 0.1, d) * tw * (0.5 + 0.5 * h21(id + 1.9));
            c += (dark > 0.5 ? float3(0.80, 0.88, 1.0) : float3(0.16, 0.18, 0.62)) * star * (dark > 0.5 ? 0.9 : 1.6) * (0.35 + 0.8 * smoothstep(0.3, 0.9, r));
        }
        // a slow specular band sliding across the glass
        float sw = pow(0.5 + 0.5 * cos((P.x * 0.9 + P.z * 0.5) * 3.4 - t * 0.32), 22.0);
        c += (dark > 0.5 ? float3(0.55, 0.7, 1.0) : float3(1.0)) * sw * 0.10 * (1.0 - smoothstep(0.9, 1.0, r));
        // a ring of light leaving the centre now and then
        float pr = abs(r - pulse); c += pulseCol * smoothstep(0.05, 0.0, pr) * (1.0 - pulse) * (1.0 - pulse) * (dark > 0.5 ? 0.16 : 0.10) * step(pulse, 0.98);
        return c;
    }
    // the platter's rim seen from the side
    float4 discWall(float3 ro, float3 rd, float dark, float R) {
        float A = dot(rd.xz, rd.xz), B = dot(ro.xz, rd.xz), Cc = dot(ro.xz, ro.xz) - 1.0;
        float disc = B * B - A * Cc;
        if (disc <= 0.0) return float4(0);
        float tw = (-B - sqrt(disc)) / A; float3 Pw = ro + rd * tw;
        if (tw <= 0.0 || Pw.y > 0.0 || Pw.y < -TK) return float4(0);
        float v = clamp(-Pw.y / TK, 0.0, 1.0);
        float3 body = dark > 0.5 ? mix(float3(0.10, 0.16, 0.34), float3(0.03, 0.05, 0.12), v) : mix(float3(0.80, 0.84, 0.96), float3(0.62, 0.66, 0.84), v);
        body += (dark > 0.5 ? float3(0.55, 0.75, 1.0) : float3(1.0)) * smoothstep(0.16, 0.0, v) * 0.55;
        float spec = pow(max(0.0, 0.5 + 0.5 * dot(normalize(Pw.xz), normalize(float2(-0.7, 0.7)))), 6.0);
        body += float3(1.0) * spec * 0.14 * (1.0 - v);
        return float4(body, 1.0);
    }
    """ }
}
