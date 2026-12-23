import Foundation

/// Metal Shading Language source, compiled at run time (the Command Line Tools have no metal compiler).
/// The "Glass instruments" look: sapphire dials with titanium bezels, woven fibres, a sharp background neural net, bloom 0.13. Design space is 1280 x 720; `U.a.w` (K) maps it to points.
enum InstrumentsShaders {
    static let source = #"""
#include <metal_stdlib>
using namespace metal;

/// smoothstep that tolerates reversed edges (the built-in is undefined there)
inline float sst(float a, float b, float x) { float t = clamp((x - a) / (b - a), 0.0, 1.0); return t * t * (3.0 - 2.0 * t); }
inline float glmod(float x, float y) { return x - y * floor(x / y); }

// a: res.x res.y dpr K | b: vc.x vc.y par.x par.y | c: flow nt time grain | d: light.x light.y bloom 0
struct U { float4 a; float4 b; float4 c; float4 d; };
constexpr sampler S(filter::linear, address::clamp_to_edge);

inline float2 resCss(constant U& u) { return u.a.xy / u.a.z; }
inline float2 toClip(constant U& u, float2 w) {
    float2 s = u.b.xy + (w - float2(640., 360.)) * u.a.w; float2 r = resCss(u);
    return float2(s.x / r.x * 2. - 1., 1. - s.y / r.y * 2.);
}
inline float2 toWorld(constant U& u, float2 sp) { return (sp - u.b.xy) / u.a.w + float2(640., 360.); }
inline float h21(float2 p) { p = fract(p * float2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
inline float vn(float2 p) { float2 i = floor(p), f = fract(p); f = f * f * (3. - 2. * f);
    return mix(mix(h21(i), h21(i + float2(1, 0)), f.x), mix(h21(i + float2(0, 1)), h21(i + float2(1, 1)), f.x), f.y); }

struct FSQ { float4 pos [[position]]; float2 uv; };
vertex FSQ fsq_vs(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    FSQ o; o.pos = float4(p * 2. - 1., 0., 1.); o.uv = float2(p.x, 1. - p.y); return o;
}

// ---------- fibres ----------
struct Fib { float4 p01; float4 p23; float4 st; float4 col; };
inline float2 bez(Fib f, float t) { float u = 1. - t; return u*u*u*f.p01.xy + 3.*u*u*t*f.p01.zw + 3.*u*t*t*f.p23.xy + t*t*t*f.p23.zw; }
inline float2 dbez(Fib f, float t) { float u = 1. - t; return 3.*u*u*(f.p01.zw - f.p01.xy) + 6.*u*t*(f.p23.xy - f.p01.zw) + 3.*t*t*(f.p23.zw - f.p23.xy); }
inline float2 sagOff(constant U& u, float t, float kind) { float a = (kind > .5) ? 20. : 11.; return -u.b.zw * a * pow(sin(3.14159265 * clamp(t, 0., 1.)), 1.5); }

struct RibOut { float4 pos [[position]]; float2 uv; float4 st; float4 col; float hw; };
// k.x = mode (0 halo, 1 core, 2 cut), k.y = first fibre index
vertex RibOut rib_vs(uint vid [[vertex_id]], uint iid [[instance_id]], constant U& u [[buffer(0)]], constant float4& k [[buffer(1)]], constant Fib* fibs [[buffer(2)]]) {
    Fib f = fibs[int(k.y) + int(iid)];
    float j = float(vid >> 1) / 48.; float side = ((vid & 1) == 0) ? -1. : 1.;
    float2 b = bez(f, j); float2 d = dbez(f, j); float2 n = normalize(float2(-d.y, d.x) + 1e-5);
    float w = f.st.x; float hw; int mode = int(k.x + 0.5);
    if (mode == 0) hw = w * 0.5 * 1.3 + 3.5; else if (mode == 2) hw = w * 0.5 + 4.2; else hw = w * 0.5 + 0.6;
    hw *= mix(0.55, 1., sst(0., 0.07, j));
    float tot = hw + 1.2;
    float2 pos = b + n * side * tot + sagOff(u, j, f.st.w);
    RibOut o; o.pos = float4(toClip(u, pos), 0., 1.); o.uv = float2(side, j); o.st = f.st; o.col = float4(f.col.rgb, tot); o.hw = hw; return o;
}
fragment float4 rib_fs(RibOut in [[stage_in]], constant U& u [[buffer(0)]], constant float4& k [[buffer(1)]]) {
    int mode = int(k.x + 0.5);
    float tot = in.col.a; float dpx = abs(in.uv.x) * tot; float t = in.uv.y;
    float kind = in.st.w; float inten = in.st.y;
    float fade = sst(0., 0.06, t);
    float f = fract(t * 1.7 - u.c.x * 0.085 + in.st.z); float pk = exp(-pow((f - 0.5) / 0.13, 2.));
    float3 c;
    if (mode == 2) { float m = sst(1., 0.45, abs(in.uv.x)) * min(1., inten * 1.6 + 0.2) * sst(0.03, 0.12, t) * 0.92 * (kind > .5 ? 0. : 1.); return float4(float3(m), 1.); }
    if (mode == 0) {
        float g = exp(-pow(in.uv.x, 2.) * 3.4);
        c = in.col.rgb * g * 0.020 * inten * (0.7 + 0.5 * pk);
    } else {
        float core = sst(in.hw + 0.7, in.hw - 0.7, dpx);
        float hot = exp(-pow(dpx / (in.hw * 0.42 + 0.45), 2.));
        float base = (kind > .5) ? 0.30 : 0.62;
        float pulse = (kind > .5) ? (0.4 + 0.6 * pk) : (base + 0.7 * pk);
        c = core * (in.col.rgb * (0.40 + 0.30 * hot) * pulse + float3(1.) * hot * 0.04 * pulse) * inten * 0.85;
        if (kind > .5) c *= 0.4;
    }
    c *= fade * (1. + 1.8 * exp(-t * 38.) * (kind > .5 ? 0. : 1.));
    return float4(c, 1.);
}
struct PhoOut { float4 pos [[position]]; float ps [[point_size]]; float4 col; float a; };
vertex PhoOut pho_vs(uint vid [[vertex_id]], constant U& u [[buffer(0)]], constant float4& k [[buffer(1)]], constant Fib* fibs [[buffer(2)]]) {
    Fib f = fibs[int(k.y)];
    float kk = float(vid); float t = fract(f.st.z * 3. + kk * 0.1 + u.c.x * 0.2);
    float2 b = bez(f, t) + sagOff(u, t, f.st.w);
    float hw = f.st.x * 0.5; float sz = clamp(hw * 1.3 + 4.0, 4., 20.);
    PhoOut o; o.ps = sz * u.a.z * u.a.w; o.pos = float4(toClip(u, b), 0., 1.); o.col = f.col;
    o.a = f.st.y * pow(sin(3.14159265 * t), 0.5) * sst(0., 0.04, t); return o;
}
fragment float4 pho_fs(PhoOut in [[stage_in]], float2 pc [[point_coord]]) {
    float2 p = pc * 2. - 1.; float d = dot(p, p); if (d > 1.) discard_fragment();
    float g = exp(-d * 5.5); float3 c = in.col.rgb * g * 0.55 + float3(1.) * exp(-d * 22.) * 0.30; return float4(c * in.a, 1.);
}

// ---------- bokeh ----------
struct BokOut { float4 pos [[position]]; float ps [[point_size]]; float4 c; };
vertex BokOut bok_vs(uint vid [[vertex_id]], constant U& u [[buffer(0)]], constant float4& k [[buffer(1)]], constant float4* bk [[buffer(2)]]) {
    float4 a = bk[int(k.x) + int(vid) * 2], c = bk[int(k.x) + int(vid) * 2 + 1];
    float2 w = a.xy + u.b.zw * a.w * -1. + float2(sin(u.c.x * 0.05 + c.a * 9.), cos(u.c.x * 0.043 + c.a * 7.)) * 6.;
    BokOut o; o.pos = float4(toClip(u, w), 0., 1.); o.ps = a.z * u.a.z * u.a.w; o.c = c; return o;
}
fragment float4 bok_fs(BokOut in [[stage_in]], float2 pc [[point_coord]]) {
    float2 p = pc * 2. - 1.; float d = length(p); if (d > 1.) discard_fragment();
    float disc = sst(1., .92, d); float ring = sst(.7, .97, d);
    return float4(in.c.rgb * (disc * (0.55 + 0.9 * ring)), 1.);
}

// ---------- blur ----------
fragment float4 blur_fs(FSQ in [[stage_in]], texture2d<float> t [[texture(0)]], constant float4& k [[buffer(1)]]) {
    float2 dir = k.xy;
    float3 c = t.sample(S, in.uv).rgb * 0.2270270270;
    c += (t.sample(S, in.uv + dir * 1.3846153846).rgb + t.sample(S, in.uv - dir * 1.3846153846).rgb) * 0.3162162162;
    c += (t.sample(S, in.uv + dir * 3.2307692308).rgb + t.sample(S, in.uv - dir * 3.2307692308).rgb) * 0.0702702703;
    return float4(c, 1.);
}

// ---------- compose: background + depth-of-field mix ----------
fragment float4 comp_fs(FSQ in [[stage_in]], constant U& u [[buffer(0)]], constant float4* d0 [[buffer(2)]], texture2d<float> ta [[texture(0)]], texture2d<float> tb [[texture(1)]]) {
    float2 sp = in.pos.xy / u.a.z; float2 w = toWorld(u, sp);
    float md = 1e9; for (int i = 0; i < 4; i++) { md = min(md, length(w - d0[i].xy) - d0[i].z); }
    float k = 0.20 + 0.62 * sst(25., 230., md);
    k *= 1. - 0.85 * sst(540., 612., w.y);
    float3 a = ta.sample(S, in.uv).rgb, b = tb.sample(S, in.uv).rgb;
    float2 rc = resCss(u);
    float2 g = (sp / rc) - float2(0.5, 0.46);
    float vg = exp(-dot(g * float2(1.1, 1.5), g * float2(1.1, 1.5)) * 3.2);
    float3 bg = float3(0.0035, 0.0042, 0.0068) + float3(0.0045, 0.0062, 0.011) * vg + float3(0.0016, 0.0010, 0.0006) * sst(0.55, 1.0, sp.y / rc.y);
    return float4(bg + mix(a, b, k), 1.);
}

// ---------- background neural network ----------
inline float2 npos(constant U& u, float2 b, float ph, float depth) {
    float k = 0.6 + abs(depth); float nt = u.c.y;
    return b + float2(sin(nt * 0.12 + ph * 6.283), cos(nt * 0.10 + ph * 5.1)) * 4. * k - u.b.zw * depth * 26.;
}
struct NodeOut { float4 pos [[position]]; float ps [[point_size]]; float4 c; float f; float soft; };
vertex NodeOut neun_vs(uint vid [[vertex_id]], constant U& u [[buffer(0)]], constant float4* nb [[buffer(2)]]) {
    float4 n = nb[vid * 3], c = nb[vid * 3 + 1], f = nb[vid * 3 + 2];
    float ph = c.a; float2 w = npos(u, n.xy, ph, n.w); float fire = f.x; float br = 0.85 + 0.15 * sin(u.c.y * 0.5 + ph * 6.283);
    NodeOut o; o.pos = float4(toClip(u, w), 0., 1.); o.ps = (n.z * (1. + fire * 1.6) + 3.) * u.a.z * u.a.w;
    o.c = float4(c.rgb * br * (1. + fire * 5.), 1.); o.f = fire; o.soft = n.w < -0.5 ? 1. : 0.; return o;
}
fragment float4 neun_fs(NodeOut in [[stage_in]], float2 pc [[point_coord]]) {
    float2 p = pc * 2. - 1.; float d = length(p); if (d > 1.) discard_fragment();
    float core = sst(0.50, 0.36, d); float halo = exp(-d * d * 7.) * in.f * 0.55;
    float soft = exp(-d * d * 4.) * 0.7; float a = mix(core, soft, in.soft * 0.6) + halo; return float4(in.c.rgb * a, 1.);
}
struct LinkOut { float4 pos [[position]]; float3 c; float2 uv; float3 s; float len; };
vertex LinkOut neul_vs(uint vid [[vertex_id]], uint iid [[instance_id]], constant U& u [[buffer(0)]], constant float4* lb [[buffer(2)]]) {
    float4 a = lb[iid * 4], b = lb[iid * 4 + 1], c = lb[iid * 4 + 2], s = lb[iid * 4 + 3];
    float uu = float(vid >> 1); float side = ((vid & 1) == 0) ? -1. : 1.;
    float depth = a.w; float2 p0 = npos(u, a.xy, a.z, depth), p1 = npos(u, b.xy, b.z, depth);
    float2 d = p1 - p0; float len = length(d); float2 n = normalize(float2(-d.y, d.x) + 1e-5); float2 w = mix(p0, p1, uu) + n * side * b.w;
    LinkOut o; o.pos = float4(toClip(u, w), 0., 1.); o.uv = float2(side, uu); o.len = len; o.s = s.xyz; o.c = c.rgb; return o;
}
fragment float4 neul_fs(LinkOut in [[stage_in]]) {
    float aa = sst(1., 0.25, abs(in.uv.x)); float uu = in.uv.y;
    float line = aa * in.s.z; float f = in.s.x; float sig = 0.;
    if (f >= 0.) { float dd = (uu - f) * in.len; sig = (dd <= 0.) ? exp(dd / 26.) : exp(-dd * dd / 16.); sig *= in.s.y * sst(0., 0.04, f) * sst(1., 0.96, f); }
    return float4(in.c * (line * 0.55 + aa * in.s.z * sig * 7.0), 1.);
}

// ---------- dials ----------
struct DialU { float4 d0[5]; float4 d1[5]; float4 d2[5]; float4 seg[40]; float4 port[40]; float4 cores[8]; float4 theme[5]; };
constant float A0 = 2.35619449, SWP = 4.71238898, TAU = 6.28318531;
inline float sweepPos(float2 q) { return glmod(atan2(q.y, q.x) - A0, TAU) / SWP; }
inline float sdNeedle(float2 p, float ang, float L, float tail, float w0, float w1) {
    float2 n = float2(cos(ang), sin(ang)); float u = dot(p, n); float w = abs(dot(p, float2(-n.y, n.x)));
    float t = clamp(u / L, 0., 1.); float hw = mix(w0, w1, t); hw = u < 0. ? w0 * (1. - 0.18 * clamp(-u / tail, 0., 1.)) : hw;
    float d = w - hw; d = max(d, u - L); d = max(d, -tail - u); return d;
}
inline float3 envMap(float3 R, float3 L) {
    float up = -R.y;
    float3 c = float3(0.006, 0.007, 0.010) + float3(0.20, 0.25, 0.34) * sst(0.2, 0.95, up) * 0.40;
    c += float3(0.22, 0.12, 0.07) * sst(0.1, 0.95, R.y) * 0.45;
    float sb = exp(-pow(length(R.xy - float2(-0.52, -0.62)) / 0.34, 2.));
    c += float3(2.6, 2.5, 2.35) * sb;
    float st = exp(-pow((R.x - 0.78) / 0.05, 2.)) * sst(-0.8, 0.4, up);
    c += float3(0.45, 0.65, 1.2) * st * 1.4;
    float pl = max(dot(R, L), 0.); c += float3(1.0, 0.97, 0.92) * (pow(pl, 90.) * 7. + pow(pl, 10.) * 0.55);
    return c;
}
float3 faceAt(constant DialU& D, int d, float2 qs, float2 ldir2, float2 par) {
    float4 D1 = D.d1[d]; float4 D2 = D.d2[d]; int ty = int(D.d0[d].w + .5);
    float v = D1.x, sub = D1.y, hov = D1.z; float3 th = D.theme[d].xyz;
    float r = length(qs); float2 dir = r > 1e-4 ? qs / r : float2(1., 0.);
    float sun = vn(dir * 55. + r * 3.5);
    float3 col = float3(0.005, 0.0055, 0.007) + float3(0.009, 0.010, 0.013) * sun * sst(0.08, 0.4, r) + float3(0.010, 0.011, 0.015) * sst(0.3, 0.9, r);
    col += 0.0035 * sin(r * 310.) * float3(1., 1., 1.2) * sst(0.1, 0.3, r);
    float sw = sweepPos(qs); float ins = sw <= 1. ? 1. : 0.;
    // progress track, coloured by app share
    float rp = sst(0.492, 0.505, r) * sst(0.598, 0.585, r);
    float cell = fract(sw * 90.); float gp = sst(0., 0.12, cell) * sst(1., 0.88, cell);
    float groove = sst(0.484, 0.497, r) * sst(0.606, 0.593, r) * ins; col *= 1. - 0.55 * groove;
    float lit = sst(v + 0.003, v - 0.003, sw) * ins;
    float3 sc = D.seg[d * 8 + 7].xyz; float tr = sw / max(v, 1e-4);
    for (int k = 0; k < 8; k++) { float4 sg = D.seg[d * 8 + k]; if (tr < sg.w) { sc = sg.xyz; break; } }
    float tip = sst(v - 0.14, v, sw) * lit;
    float tm = rp * gp * ins;
    col = mix(col, float3(0.027, 0.031, 0.04), tm * (1. - lit) * 0.95);
    float3 scs = pow(sc, float3(1.35)); col += scs * lit * tm * (0.55 + 0.30 * tip) + sc * exp(-pow((sw - v) / 0.004, 2.)) * rp * ins * 0.25 * step(0.002, v);
    // thin inner arc
    if (ty == 1 || ty == 3) {
        float rp2 = sst(0.438, 0.447, r) * sst(0.482, 0.473, r) * ins;
        float fa = D2.y, fw = D2.z, fc = D2.w; float3 c2 = float3(0.); float m2 = 0.;
        if (sw < fa) { c2 = (ty == 1) ? float3(0.35, 0.65, 1.0) : float3(0.4, 0.95, 1.0); m2 = 1.; }
        else if (sw < fa + fw) { c2 = (ty == 1) ? float3(1.0, 0.55, 0.25) : float3(1.0, 0.62, 0.3); m2 = 1.; }
        else if (sw < fa + fw + fc) { c2 = float3(0.72, 0.45, 1.0); m2 = 1.; }
        float g2 = sst(0., 0.1, fract(sw * 60.)) * sst(1., 0.9, fract(sw * 60.));
        col = mix(col, float3(0.02, 0.022, 0.03), rp2 * (1. - m2)); col += c2 * m2 * rp2 * g2 * 0.5;
    }
    // ticks (engraved) and lume dots
    float tc = fract(sw * 40. + 0.5) - 0.5; float isM = step(abs(fract(sw * 4. + 0.5) - 0.5), 0.0125);
    float tdist = abs(tc) * (SWP / 40.) * r;
    float tw = mix(0.0034, 0.0075, isM); float tl0 = mix(0.775, 0.752, isM);
    float tick = sst(tw, tw * 0.45, tdist) * sst(tl0 - 0.004, tl0, r) * sst(0.822, 0.812, r) * ins;
    float passed = sst(v + 0.01, v - 0.01, sw);
    col += float3(0.55, 0.60, 0.68) * tick * mix(1.0, 2.0, isM) * (0.8 + 0.6 * passed);
    { float mc = fract(sw * 4. + 0.5) - 0.5; float dd = length(float2(mc * (SWP / 4.) * 0.708, r - 0.708));
      float dt_ = sst(0.016, 0.009, dd) * ins; col += th * (0.9 + 0.5 * passed) * dt_ * step(0.0, sw) + th * exp(-dd * 55.) * 0.015 * ins; }
    // sub-dial
    float2 sc2 = float2(0., -0.27); float rs = 0.19; float2 ps = qs - sc2; float rr = length(ps);
    if (rr < rs + 0.012) {
        float inside = sst(rs, rs - 0.004, rr); float3 sd = col * 0.5 + float3(0.0035, 0.004, 0.006);
        float2 pd = rr > 1e-4 ? ps / rr : float2(1., 0.);
        float bev = sst(rs - 0.022, rs - 0.002, rr); sd += float3(0.07, 0.075, 0.085) * bev * (0.5 - 0.5 * dot(pd, ldir2)) + float3(0.02) * bev * (0.5 + 0.5 * dot(pd, ldir2)) * 0.3;
        sd *= 1. - 0.35 * sst(rs - 0.05, rs - 0.02, rr) * (0.5 + 0.5 * dot(pd, ldir2));
        float sw2 = sweepPos(ps); float tc2 = fract(sw2 * 10. + 0.5) - 0.5; float td2 = abs(tc2) * (SWP / 10.) * rr;
        float tick2 = sst(0.0036, 0.0016, td2) * sst(0.113, 0.118, rr) * sst(0.158, 0.152, rr) * step(sw2, 1.);
        sd += float3(0.30, 0.32, 0.36) * tick2;
        float a2 = A0 + sub * SWP; float2 ps2 = ps - par * 0.02;
        float dsh = sdNeedle(ps2 - float2(0.012, 0.02) - ldir2 * (-0.02), a2, 0.15, 0.04, 0.0105, 0.0035); sd *= 1. - 0.6 * sst(0.012, -0.004, dsh);
        float dn = sdNeedle(ps2, a2, 0.15, 0.04, 0.0105, 0.0035);
        float nb = sst(0.0012, -0.0012, dn); float3 nc = th * (1.6 + hov * 0.6); sd = mix(sd, nc, nb);
        sd += th * exp(-max(dn, 0.) * 90.) * 0.04;
        float hub2 = sst(0.016, 0.013, rr); sd = mix(sd, float3(0.5, 0.52, 0.56) * (0.6 + 0.4 * dot(pd, ldir2)), hub2);
        col = mix(col, sd, inside);
    }
    // main needle
    float2 qn = qs - par * 0.034; float ang = A0 + v * SWP;
    float2 sOff = -ldir2 * 0.05 + float2(0.012, 0.022);
    float ds = sdNeedle(qn - sOff, ang, 0.78, 0.17, 0.034, 0.009);
    col *= 1. - 0.66 * sst(0.034, -0.012, ds);
    float dn = sdNeedle(qn, ang, 0.78, 0.17, 0.034, 0.009);
    float2 nd = float2(cos(ang), sin(ang)); float nu = dot(qn, nd); float nw = dot(qn, float2(-nd.y, nd.x));
    float body = sst(0.0015, -0.0015, dn);
    float3 metal = float3(0.36, 0.37, 0.40) * (0.45 + 0.9 * pow(0.5 + 0.5 * dot(float2(-nd.y, nd.x), ldir2) * sign(nw), 2.));
    float3 needle = metal;
    float inl = sst(0.001, -0.001, dn + 0.0085) * step(0.10, nu) * sst(0.76, 0.70, nu);
    float hotc = exp(-pow(nw / 0.007, 2.));
    float3 lume = th * (1.3 + hov * 0.5) + float3(1.) * hotc * 0.6 * (1.0 + hov * 0.4);
    needle = mix(needle, lume, inl);
    col = mix(col, needle, body);
    col += th * exp(-max(dn, 0.) * 38.) * 0.05 * (1. + hov * 0.6) * (1. - body);
    { float dtl = length(qn - nd * (-0.105)); float cwm = sst(0.024, 0.021, dtl); col = mix(col, th * 2.0, cwm * 0.9); }
    // hub
    float hr = length(qn); float2 hd = hr > 1e-4 ? qn / hr : float2(1., 0.);
    float hubm = sst(0.085, 0.082, hr);
    float3 hubc = float3(0.50, 0.51, 0.55) * (0.35 + 0.85 * pow(0.5 + 0.5 * dot(hd, ldir2), 2.)) * (0.8 + 0.2 * sin(hr * 500.)) + float3(0.8) * pow(max(dot(hd, ldir2), 0.), 20.) * sst(0.03, 0.08, hr) * 0.5;
    hubc = mix(hubc, float3(0.03, 0.032, 0.04), sst(0.034, 0.030, hr));
    hubc += float3(0.9) * exp(-pow((hr - 0.05) / 0.004, 2.)) * 0.15;
    col *= 1. - 0.5 * sst(0.12, 0.082, hr) * (1. - hubm);
    col = mix(col, hubc, hubm);
    col *= 1. - 0.40 * sst(0.62, 0.84, r);
    return col;
}
float3 titanium(float r, float2 dir, float2 ldir2, float seed, thread float& spec) {
    float3 L = normalize(float3(ldir2 * 0.95, 0.7)); float3 V = float3(0., 0., 1.); float3 H = normalize(L + V);
    float2 T = float2(-dir.y, dir.x);
    float tdh = dot(T, H.xy); float sinth = sqrt(max(1. - tdh * tdh, 0.));
    float br = vn(float2(r * 520., seed)) * 0.6 + vn(float2(r * 1900., seed * 3.)) * 0.4;
    float asp = pow(sinth, 40.) * (0.5 + 0.8 * br);
    float3 L2 = normalize(float3(-0.55, -0.6, 0.58)); float3 H2 = normalize(L2 + V); float sinth2 = sqrt(max(1. - pow(dot(T, H2.xy), 2.), 0.));
    float asp2 = pow(sinth2, 28.) * (0.5 + 0.8 * br);
    spec = asp;
    float3 base = float3(0.50, 0.49, 0.48) * (0.55 + 0.55 * br);
    return base * (0.10 + 0.22 * max(dot(float3(0., 0., 1.), L), 0.)) + float3(1.0, 0.97, 0.92) * asp * 0.65 + float3(0.85, 0.9, 1.0) * asp2 * 0.22;
}

// one quad per dial; k.x = dial index
struct DialOut { float4 pos [[position]]; };
vertex DialOut dial_vs(uint vid [[vertex_id]], constant U& u [[buffer(0)]], constant float4& k [[buffer(1)]], constant DialU& D [[buffer(2)]]) {
    float4 d0 = D.d0[int(k.x + 0.5)]; float2 c = float2(float(vid & 1), float(vid >> 1)) * 2. - 1.;
    DialOut o; o.pos = float4(toClip(u, d0.xy + c * d0.z * 1.62), 0., 1.); return o;
}
fragment float4 dial_fs(DialOut in [[stage_in]], constant U& u [[buffer(0)]], constant float4& kk [[buffer(1)]], constant DialU& D [[buffer(2)]]) {
    int d = int(kk.x + 0.5);
    float2 sp = in.pos.xy / u.a.z; float2 w = toWorld(u, sp);
    float pxw = 1. / (u.a.z * u.a.w);
    float2 par = u.b.zw; float2 light = u.d.xy;
    float4 D0 = D.d0[d]; float2 q = (w - D0.xy) / D0.z; float r = length(q);
    if (r > 1.6) return float4(0.);
    float R = D0.z; float px = pxw / R;
    float2 ldir2 = light - D0.xy; float ll = length(ldir2); ldir2 = ll > 1e-3 ? ldir2 / ll : float2(0., -1.); ldir2 *= clamp(ll / (R * 2.4), 0.25, 1.);
    float2 ldn = normalize(ldir2 + 1e-5);
    float2 so = float2(0.045, 0.1) + (-ldn) * 0.03; float rs2 = length(q - so);
    float sh = 0.72 * (1. - sst(0.82, 1.34, rs2)); sh = sh * sh * (1.4 - 0.4 * sh);
    float ao = 0.45 * exp(-max(r - 1., 0.) * 16.);
    float shadow = clamp(max(sh * step(1., r) * 0.9, ao) * step(0.97, r), 0., 0.88);
    float3 spill = float3(0.); float an = atan2(q.y, q.x);
    for (int k = 0; k < 8; k++) { float4 pt = D.port[d * 8 + k]; float da = abs(glmod(an - pt.x + 3.14159265, TAU) - 3.14159265);
        float g = exp(-da * da / (2. * 0.075 * 0.075)); spill += pt.yzw * g; }
    if (r >= 1.) { float3 add = spill * exp(-(r - 1.) * 16.) * 0.16; return float4(add, shadow); }
    float aa = sst(1., 1. - 1.5 * px, r);
    float3 c; float2 dir = r > 1e-4 ? q / r : float2(1., 0.);
    float seed = float(d) * 7.13;
    float3 th = D.theme[d].xyz; float hovv = D.d1[d].z;
    if (r < 0.845) {
        float rn = min(r / 0.845, 1.);
        float2 qs = q * (1. - 0.075 * rn * rn);
        // One face evaluation per pixel: the colour fringe a 3x evaluation would add is under half a pixel at panel sizes.
        float3 f = faceAt(D, d, qs, ldn, par);
        float lip = sst(0.7, 0.845, r);
        float3 n = normalize(float3(q * (0.8 + 2.2 * lip * lip), 1.));
        float3 Rv = float3(0., 0., -1.) + 2. * n.z * n;
        float3 Lv = normalize(float3(ldir2 * 1.3, 0.6));
        float F = 0.018 + 0.9 * pow(1. - n.z, 3.);
        float3 refl = envMap(Rv, Lv) * F * float3(0.92, 0.96, 1.12);
        float2 bd = normalize(float2(0.82, -0.58)); float bc = dot(ldir2, bd) * 0.55; float bpos = dot(q, bd);
        float glare = exp(-pow((bpos - bc) / 0.07, 2.)) * 0.040 + exp(-pow((bpos - bc - 0.19) / 0.022, 2.)) * 0.05;
        glare *= sst(0.84, 0.5, r) * (0.55 + 0.45 * clamp(dot(dir, ldn) * 0.5 + 0.7, 0., 1.));
        float lipHL = exp(-pow((r - 0.828) / 0.011, 2.)) * (0.15 + 0.85 * pow(max(dot(dir, ldn), 0.), 2.)) * 0.9 + exp(-pow((r - 0.84) / 0.006, 2.)) * 0.25;
        c = f * (1. - 0.18 * F) + refl + float3(0.85, 0.95, 1.1) * glare + float3(0.9, 0.95, 1.05) * lipHL * float3(1., 1., 1.1);
        c *= 1. - 0.5 * sst(0.8, 0.845, r) * 0.7;
    } else if (r < 0.868) {
        float t = (r - 0.845) / 0.023; c = float3(0.002, 0.0022, 0.003);
        c += th * hovv * 0.9 * exp(-pow((t - 0.5) / 0.35, 2.));
    } else if (r < 0.935) {
        float t = (r - 0.868) / 0.067;
        float3 n = normalize(float3(-dir * (0.78 - 0.25 * t), 0.62 + 0.2 * t));
        float3 Rv = float3(0., 0., -1.) + 2. * n.z * n; float3 Lv = normalize(float3(ldir2 * 1.3, 0.55));
        c = float3(0.82, 0.81, 0.80) * envMap(Rv, Lv) * 0.9 + float3(0.01);
        c += float3(0.9) * exp(-pow((r - 0.868) / 0.0025, 2.)) * 0.35 + float3(1.) * exp(-pow((r - 0.935) / 0.003, 2.)) * 0.55 * (0.4 + 0.6 * max(dot(dir, ldn), 0.));
    } else if (r < 0.976) {
        float t = (r - 0.935) / 0.041; float ty = D.d0[d].w;
        c = float3(0.0075, 0.0082, 0.0105) * (0.7 + 0.5 * t);
        float ang01 = glmod(an + 1.5707963, TAU) / TAU;
        if (ty < 0.5) {
            float ncores = max(D.theme[0].w, 1.);
            float cl = ang01 * ncores; int ci = int(floor(cl)); float lc = fract(cl) - 0.5;
            int cidx = clamp(ci, 0, 31); float load = D.cores[cidx >> 2][cidx & 3];
            float dm = sst(0.25, 0.19, abs(lc)) * sst(0.0, 0.2, t) * sst(1., 0.8, t);
            float3 hot = mix(float3(0.3, 0.85, 1.), float3(1., 0.9, 0.7), sst(0.55, 1., load));
            c = mix(c, float3(0.02, 0.026, 0.035), dm * 0.9);
            c += hot * dm * (0.08 + 0.9 * load * load + 0.3 * load);
        } else if (ty < 1.5) {
            float s3 = sweepPos(q); float zone = floor(clamp(s3 * 3., 0., 2.99)); float zl = fract(s3 * 3.);
            float inz = sst(0., 0.035, zl) * sst(1., 0.965, zl) * step(s3, 1.) * sst(0.0, 0.2, t) * sst(1., 0.8, t);
            float3 zc = zone < 0.5 ? float3(0.35, 1.0, 0.55) : zone < 1.5 ? float3(1.0, 0.72, 0.2) : float3(1.0, 0.28, 0.2);
            float lev = D.d2[d].x; float act = exp(-pow(lev - zone, 2.) * 3.5);
            c = mix(c, zc * 0.03, inz);
            c += zc * inz * (0.04 + 0.8 * act);
            float mpos = (clamp(lev, 0., 2.) + 0.5) / 3.; float md = abs(s3 - mpos) * SWP * 0.96;
            c += float3(1.) * exp(-pow(md / 0.012, 2.)) * exp(-pow((t - 0.5) / 0.3, 2.)) * 0.5 * step(s3, 1.);
        } else {
            float s3 = sweepPos(q); float cm = fract(s3 * 60.);
            float tk = sst(0.06, 0.0, abs(cm - 0.5) - 0.40) * step(s3, 1.);
            c += float3(0.18, 0.2, 0.24) * tk * sst(0.1, 0.3, t) * sst(0.9, 0.7, t);
            float v = D.d1[d].x; c += th * 0.35 * tk * step(s3, v) * sst(0.1, 0.3, t) * sst(0.9, 0.7, t);
        }
        c *= 1. - 0.3 * exp(-t * 9.) - 0.3 * exp(-(1. - t) * 9.);
    } else {
        float t = (r - 0.976) / 0.024; float sp1;
        c = titanium(r, dir, ldn, seed, sp1);
        float kn = fract((an / TAU) * 132.); float kz = sin(kn * TAU);
        c *= 1. + 0.28 * kz * (0.5 + 0.5 * dot(dir, ldn)) * sst(0.0, 0.3, t) * sst(0.7, 0.4, t);
        float fl = sst(0.55, 1., t);
        float3 n = normalize(float3(dir * fl * 0.95, 1. - 0.4 * fl)); float3 Rv = float3(0., 0., -1.) + 2. * n.z * n; float3 Lv = normalize(float3(ldir2 * 1.3, 0.55));
        c = mix(c, float3(0.85, 0.84, 0.82) * envMap(Rv, Lv) * 0.75, fl * 0.8);
        c += float3(1.) * exp(-pow((r - 0.9975) / 0.0035, 2.)) * 0.5 * (0.3 + 0.7 * max(dot(dir, ldn), 0.));
    }
    c += spill * sst(0.86, 1., r) * 0.28;
    c += th * hovv * 0.2 * exp(-pow((r - 0.985) / 0.012, 2.));
    return float4(c * aa, aa);
}

// ---------- fan module: twin glass rotors (one per fan) under a glass dome, and the airflow leaving them ----------
// FanU: f0 = centre.xy rotorR visibility | f1 = separation, rotors (1|2), air phase, effort | f2 = tint rgb | f3, f4 = per rotor: angle, effort, blur (blade pitches), target
struct FanU { float4 f0; float4 f1; float4 f2; float4 f3; float4 f4; };
inline float hsh1(float x) { return fract(sin(x * 127.1 + 311.7) * 43758.5453); }

vertex DialOut fan_vs(uint vid [[vertex_id]], constant U& u [[buffer(0)]], constant FanU& F [[buffer(2)]]) {
    float2 c = float2(float(vid & 1), float(vid >> 1)) * 2. - 1.;
    float Rc = F.f0.z * 1.16;
    DialOut o; o.pos = float4(toClip(u, F.f0.xy + c * float2(F.f1.x + Rc * 2.6, Rc * 2.6)), 0., 1.); return o;
}

// One rotor, q in rotor radii (y down). Blades are swept, thin, and motion-blurred ANALYTICALLY: the blade profile (a rectangle in angle)
// is averaged over the angle one exposure sweeps (`blur` blade pitches), which is a closed-form overlap. Past one pitch the pattern
// becomes the soft mean disc with only a faint stroboscopic shimmer left.
inline float3 fanRotor(float2 q, float4 P, float3 th, float2 ld, float px) {
    float ph = P.x, eff = P.y, blur = P.z, tgt = P.w;
    float r = length(q); float a = atan2(q.y, q.x);
    float3 c = float3(0.005, 0.007, 0.012) + float3(0.010, 0.014, 0.024) * sst(1.0, 0.15, r);
    // faint concentric machining on the floor
    c += float3(0.010, 0.013, 0.020) * (0.5 + 0.5 * sin(r * 90.)) * sst(0.9, 0.3, r) * 0.35;
    // effort ring: 36 cells over 270 degrees from the idle speed (start) to the top speed (end); lit up to the effort, a notch at the target
    float sw = sweepPos(q); float ins = sw <= 1. ? 1. : 0.;
    float ringM = sst(0.865 - px, 0.865 + px, r) * sst(0.975 + px, 0.975 - px, r) * ins;
    float cell = fract(sw * 36.); float gp = sst(0., 0.18, cell) * sst(1., 0.82, cell);
    float e2 = max(eff, 0.02);
    float lit = sst(e2 + 0.006, e2 - 0.006, sw);
    c += float3(0.030, 0.036, 0.050) * ringM * gp * (1. - lit);
    c += th * ringM * gp * lit * (0.30 + 0.50 * sst(e2 - 0.25, e2, sw));
    c += th * exp(-pow((sw - e2) / 0.018, 2.)) * ringM * 0.6;
    float tickW = 1.4 * px / max(r, 0.2) / SWP * 1.0;
    float rTick = sst(0.80, 0.83, r) * sst(0.995, 0.97, r);
    float tMin = exp(-pow((sw) / (0.012 + tickW), 2.)) * ins, tMax = exp(-pow((sw - 1.) / (0.012 + tickW), 2.)) * ins;
    c += float3(0.55, 0.62, 0.72) * (tMin + tMax) * rTick * 0.55;
    float tg = exp(-pow((sw - tgt) / (0.010 + tickW), 2.)) * ins * sst(0.012, 0.05, abs(tgt - e2));
    c += (float3(0.9, 0.97, 1.0) * 0.7 + th * 0.5) * tg * sst(0.76, 0.80, r) * sst(1.0, 0.975, r);
    // collar groove between the ring and the blades
    c *= 1. - 0.5 * exp(-pow((r - 0.845) / 0.012, 2.));
    // blades
    const float NB = 9.; float Pt = TAU / NB;
    float rr = sst(0.14, 0.19, r) * (1. - sst(0.795, 0.83, r));
    float sweep = 1.20 * pow(max(r, 0.), 0.85);
    float x = glmod(a - ph + sweep + Pt * 0.5, Pt) - Pt * 0.5;
    float chord = 0.040 + 0.115 * pow(sin(3.14159265 * clamp((r - 0.13) / 0.72, 0., 1.)), 0.8);
    float hw = chord / (2. * max(r, 0.08));
    float D = max(blur * Pt, 1.4 * px / max(r, 0.1));
    float ov = clamp(max(0., min(hw, x + D * 0.5) - max(-hw, x - D * 0.5)) / D, 0., 1.);
    float mean = clamp(2. * hw / Pt, 0., 1.);
    float strobe = sst(0.75, 1.25, blur);
    float cov = mix(ov, mean * 0.88 + ov * 0.22, strobe);
    float edge = clamp(x / hw, -1., 1.);
    float la = atan2(ld.y, ld.x);
    float sp = pow(max(cos(a - x - la), 0.), 5.);                 // a glint when a blade's face turns to the light
    float3 steel = mix(float3(0.26, 0.31, 0.40), th * 0.9, 0.40);
    float rad = 0.62 + 0.55 * sst(0.15, 0.8, r);
    float3 bc = steel * (0.22 + 0.22 * edge * (1. - strobe) + 0.9 * sp) * rad + th * (0.05 + 0.10 * eff);
    bc += float3(0.9, 0.97, 1.0) * 0.30 * sp * (1. - strobe * 0.6);
    c = mix(c, bc, cov * rr);
    // blur veil: the swept disc carries a little tint glow
    c += th * 0.16 * rr * cov * sst(0.25, 1.0, blur) * (0.5 + eff);
    // hub: a domed titanium cap with a bevel, a knurled rim and a centre screw
    float hr = 0.185;
    float2 hq = q / hr;
    float hub = sst(1. + px / hr, 1. - px / hr, length(hq));
    float hl = 0.5 + 0.5 * dot(length(hq) > 1e-3 ? hq / length(hq) : float2(0.), ld);
    float3 hc = float3(0.40, 0.42, 0.47) * (0.35 + 0.85 * hl * sst(0., 1., length(hq)) + 0.35 * (1. - length(hq)));
    hc *= 1. - 0.45 * sst(0.62, 0.78, length(hq)) * (1. - sst(0.86, 1., length(hq)));
    hc += float3(0.8) * exp(-pow((length(hq) - 0.97) / 0.05, 2.)) * (0.2 + 0.8 * hl);
    hc *= 0.9 + 0.1 * cos((a - ph) * 9.) * sst(0.55, 0.8, length(hq)) * (1. - strobe);
    hc *= 1. - 0.7 * exp(-pow(length(hq) / 0.16, 2.));
    c = mix(c, hc, hub);
    c += float3(0.02) * exp(-r * r * 40.);
    // inner shade toward the wall of the housing
    c *= 1. - 0.28 * sst(0.7, 1.05, r);
    return c;
}

fragment float4 fan_fs(DialOut in [[stage_in]], constant U& u [[buffer(0)]], constant FanU& F [[buffer(2)]]) {
    float2 sp = in.pos.xy / u.a.z; float2 w = toWorld(u, sp);
    float R = F.f0.z, Rc = R * 1.16; float sep = F.f1.x; float vis = F.f0.w; float eff = F.f1.w;
    float3 th = F.f2.xyz;
    float pxw = 1. / (u.a.z * u.a.w);
    float2 p = w - F.f0.xy;
    float2 sg = float2(clamp(p.x, -sep, sep), 0.);
    float2 dv = p - sg; float dC = length(dv) - Rc;
    if (dC > Rc * 2.0 || vis < 0.002) return float4(0.);
    float aa = sst(pxw, -pxw, dC);
    float2 nrm = length(dv) > 1e-4 ? dv / length(dv) : float2(0., -1.);
    float2 ld = u.d.xy - F.f0.xy; ld = ld / max(length(ld), 1e-3);
    float lightSide = 0.5 + 0.5 * dot(nrm, ld);
    float bw = R * 0.15;
    float3 c = float3(0.);
    if (dC < -bw) {
        // interior: one rotor per fan
        float px = pxw / R;
        float2 q0 = (p - float2(-sep, 0.)) / R, q1 = (p - float2(sep, 0.)) / R;
        float side = F.f1.y > 1.5 ? (p.x < 0. ? 0. : 1.) : 0.;
        float2 q = side < 0.5 ? q0 : q1;
        if (F.f1.y < 1.5) q = p / R;
        float4 PR = side < 0.5 ? F.f3 : F.f4;
        c = fanRotor(q, PR, th, ld, px);
        // the divider between the two rotors: a slim titanium web with a highlight
        if (F.f1.y > 1.5) {
            float wd = abs(p.x) / R;
            float web = sst(0.06 + px, 0.06 - px, wd) * sst(1.0, 0.7, abs(p.y) / (Rc));
            c = mix(c, float3(0.15, 0.155, 0.17) * (0.5 + 0.5 * lightSide), web);
            c += float3(0.4) * exp(-pow((wd - 0.055) / 0.012, 2.)) * 0.3 * (0.3 + 0.7 * lightSide) * step(0.05, 1. - abs(p.y) / Rc);
        }
        // glass dome: a soft diagonal reflection, a fresnel rim just inside the bezel, a little shade under the bezel
        float2 pn = p / R;
        float diag = dot(pn, normalize(float2(-0.55, -0.85)));
        float streak = exp(-pow((diag + 0.42) / 0.20, 2.)) * sst(-0.2, 0.9, dot(pn, float2(-0.45, -0.9)) + 0.5);
        c += float3(0.60, 0.74, 0.90) * streak * 0.060;
        c += float3(0.30, 0.45, 0.60) * exp(-pow((diag - 0.62) / 0.12, 2.)) * 0.022;
        float fres = sst(-bw * 2.4, -bw, dC);
        c += float3(0.45, 0.62, 0.80) * fres * 0.10 * (0.3 + 0.7 * lightSide);
        c *= 1. - 0.45 * sst(-bw * 1.8, -bw, dC) * 0.5;
        c += th * 0.020 * eff;
    } else if (dC < 0.) {
        // bezel: titanium lip, brighter on the side facing the light, a fine inner chamfer and a hairline of the module's colour
        float t = (dC + bw) / bw;
        c = float3(0.17, 0.175, 0.19) * (0.30 + 0.70 * lightSide) * (1. - 0.30 * t)
          + float3(0.50) * exp(-pow((dC + bw * 0.04) / (bw * 0.10), 2.)) * (0.18 + 0.82 * lightSide)
          + float3(0.20) * exp(-pow((dC + bw * 0.52) / (bw * 0.20), 2.)) * (0.1 + 0.9 * lightSide);
        c *= 1. - 0.6 * exp(-pow((dC + bw * 0.96) / (bw * 0.07), 2.));
        c += th * 0.10 * exp(-pow((dC + bw * 0.88) / (bw * 0.06), 2.)) * (0.4 + eff);
        c += float3(0.002);
    }
    // halo in the module's colour, stronger the harder the fans work; and a contact shadow so the module sits on the glass
    float halo = exp(-max(dC, 0.) / (R * 0.28)) * (0.012 + 0.07 * eff);
    float2 ps = p - float2(0., R * 0.22); float2 ds = ps - float2(clamp(ps.x, -sep, sep), 0.);
    float sh = 0.42 * exp(-max(length(ds) - Rc, 0.) / (R * 0.30));
    float outA = max(aa, sh * step(0., dC));
    float3 rgb = c * aa + th * halo * (1. - aa);
    return float4(rgb * vis, outA * vis);
}

// The airflow: fine laminar streamlines leave the module along the normals of its capsule (an ellipse-polar field, split in three
// layers so the density holds with distance) and curl gently; pulses travel along them at a speed that follows the fan effort.
// Faint at idle, denser and brighter as effort rises, warm only near the top.
vertex DialOut air_vs(uint vid [[vertex_id]], constant U& u [[buffer(0)]], constant FanU& F [[buffer(2)]]) {
    float2 c = float2(float(vid & 1), float(vid >> 1)) * 2. - 1.;
    DialOut o; o.pos = float4(toClip(u, F.f0.xy + float2(0., 40.) + c * float2(360., 190.)), 0., 1.); return o;
}
fragment float4 air_fs(DialOut in [[stage_in]], constant U& u [[buffer(0)]], constant FanU& F [[buffer(2)]]) {
    float2 sp = in.pos.xy / u.a.z; float2 w = toWorld(u, sp);
    float R = F.f0.z, Rc = R * 1.16; float sep = F.f1.x; float vis = F.f0.w; float eff = F.f1.w; float ap = F.f1.z;
    float3 th = F.f2.xyz;
    float pxw = 1. / (u.a.z * u.a.w);
    float2 p = w - F.f0.xy;
    float2 dv = p - float2(clamp(p.x, -sep, sep), 0.); float dC = length(dv) - Rc;
    if (dC < 0. || dC > 340.) return float4(0.);
    float2 pe = p / float2(1. + sep / Rc * 0.7, 1.);            // an ellipse about the capsule
    float len = length(pe);
    float ang = atan2(pe.y, pe.x);
    float swirl = 0.0042 * dC;                                   // a gentle curl, the same sense everywhere
    float fadeR = sst(4., 44., dC) * exp(-dC / (90. + 150. * eff));
    float dens = mix(0.30, 1.0, sst(0., 0.85, eff));
    float3 acc = float3(0.);
    for (int k = 0; k < 3; k++) {
        float N = 56. * float(1 << k);
        float inK = k == 0 ? 1. : sst(40. + 70. * float(k), 100. + 90. * float(k), dC);
        float am = (ang + swirl + 0.06 * sin(dC * 0.016 + ang * 3.)) / TAU * N;
        float cellI = floor(am); float f = fract(am) - 0.5;
        float h = hsh1(cellI + float(k) * 31.7);
        float on = step(h, dens * 0.92 + 0.08 * float(k == 0));
        float dpx = abs(f) * (TAU / N) * max(len, Rc) / pxw;       // distance to the line centre, in pixels
        float line = 1. - sst(0.20, 0.85, dpx);
        // pulses travelling outward; wavelength and offset differ per line, so the field never pulses in step
        float L = 70. + 90. * hsh1(cellI * 1.7 + 4.);
        float tq = fract((dC - ap * (0.8 + 0.4 * hsh1(cellI + 9.))) / L + h * 3.1);
        float pulse = exp(-pow((tq - 0.5) / 0.10, 2.));
        float lum = line * on * inK * (0.05 + 0.95 * pulse) * (1.15 - 0.35 * float(k));
        acc += mix(th, float3(0.7, 0.92, 1.0), pulse * 0.35) * lum;
    }
    float amt = vis * (0.22 + 0.70 * eff) * fadeR * 0.7;
    return float4(acc * amt, 0.);
}

// ---------- bloom ----------
fragment float4 down_fs(FSQ in [[stage_in]], texture2d<float> t [[texture(0)]], constant float4& k [[buffer(1)]]) {
    float2 px = k.xy; float2 uv = in.uv;
#define SMP(x, y) t.sample(S, uv + float2(x, y) * px).rgb
    float3 a = SMP(-2,-2), b = SMP(0,-2), c = SMP(2,-2), d = SMP(-1,-1), e = SMP(1,-1), f = SMP(-2,0), g = SMP(0,0), h = SMP(2,0), i = SMP(-1,1), j = SMP(1,1), kk = SMP(-2,2), l = SMP(0,2), m = SMP(2,2);
#undef SMP
    float3 r;
    if (k.z > .5) {
        float3 g0 = (a + b + f + g) * 0.25, g1 = (b + c + g + h) * 0.25, g2 = (f + g + kk + l) * 0.25, g3 = (g + h + l + m) * 0.25, g4 = (d + e + i + j) * 0.25;
        float w0 = 1. / (1. + dot(g0, float3(0.2126, 0.7152, 0.0722))), w1 = 1. / (1. + dot(g1, float3(0.2126, 0.7152, 0.0722))), w2 = 1. / (1. + dot(g2, float3(0.2126, 0.7152, 0.0722))), w3 = 1. / (1. + dot(g3, float3(0.2126, 0.7152, 0.0722))), w4 = 1. / (1. + dot(g4, float3(0.2126, 0.7152, 0.0722)));
        r = g0 * 0.125 * w0 + g1 * 0.125 * w1 + g2 * 0.125 * w2 + g3 * 0.125 * w3 + g4 * 0.5 * w4;
        r /= 0.125 * (w0 + w1 + w2 + w3) + 0.5 * w4;
        float br = max(r.r, max(r.g, r.b)); float soft = clamp(br - 0.75, 0., 0.5); soft = soft * soft / 2.0 + max(br - 1.25, 0.);
        r *= max(soft, 0.) / max(br, 1e-4);
    } else {
        r = g * 0.125 + (d + e + i + j) * 0.125 + (a + b + f + g) * 0.03125 + (b + c + g + h) * 0.03125 + (f + g + kk + l) * 0.03125 + (g + h + l + m) * 0.03125;
    }
    return float4(r, 1.);
}
fragment float4 up_fs(FSQ in [[stage_in]], texture2d<float> t [[texture(0)]], constant float4& k [[buffer(1)]]) {
    float2 px = k.xy; float2 uv = in.uv; float3 c = float3(0.);
    c += t.sample(S, uv + float2(-1, -1) * px).rgb + t.sample(S, uv + float2(1, -1) * px).rgb + t.sample(S, uv + float2(-1, 1) * px).rgb + t.sample(S, uv + float2(1, 1) * px).rgb;
    c *= 0.0625;
    c += (t.sample(S, uv + float2(0, -1) * px).rgb + t.sample(S, uv + float2(-1, 0) * px).rgb + t.sample(S, uv + float2(1, 0) * px).rgb + t.sample(S, uv + float2(0, 1) * px).rgb) * 0.125 + t.sample(S, uv).rgb * 0.25;
    return float4(c * k.z, 1.);
}
inline float3 aces(float3 x) { return clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0., 1.); }
fragment float4 final_fs(FSQ in [[stage_in]], constant U& u [[buffer(0)]], texture2d<float> scene [[texture(0)]], texture2d<float> bloom [[texture(1)]]) {
    float2 g = in.uv - 0.5; float ca = dot(g, g) * 0.0042;
    float3 c = float3(scene.sample(S, in.uv + g * ca).r, scene.sample(S, in.uv).g, scene.sample(S, in.uv - g * ca).b);
    float3 b = bloom.sample(S, in.uv).rgb;
    c += b * u.d.z;
    float vg = 1. - sst(0.35, 1.05, length(g * float2(1.25, 1.)) * 1.45); c *= 0.50 + 0.50 * vg;
    c = aces(c * 1.08);
    c = pow(c, float3(0.95)); c += float3(0.0012, 0.0022, 0.005) * (1. - c);
    c = pow(c, float3(1. / 2.2));
    float gt = u.c.w;
    float n = h21(in.pos.xy + float2(gt * 61.7, gt * 37.3)) - 0.5; float n2 = h21(in.pos.xy * 1.7 + float2(gt * 13.1, gt * 91.3)) - 0.5;
    c += (n + n2) * 0.016 * (0.35 + 0.65 * (1. - dot(c, float3(0.33))));
    return float4(c, 1.);
}
"""#
}

/// The shader source the renderer compiles, for the launch prewarm (HeroPrewarm).
public enum InstrumentsPrewarm { public static var librarySource: String { InstrumentsShaders.source + InstrumentsDiskShader.source } }
