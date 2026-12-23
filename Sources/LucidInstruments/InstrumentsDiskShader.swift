import Foundation

/// The disk instrument: the Storage page's crystal platter (DiscShaders), ported to the Glass instruments pipeline: one analytic quad plus the read and write particles.
enum InstrumentsDiskShader {
    static let source = #"""
constant int DK_NP = 80;
constant float DK_BIN = 0.40, DK_BOUT = 0.93, DK_SE = 0.548024, DK_CE = 0.836463, DK_CD = 6.0, DK_SH = 0.09, DK_LY = 0.22, DK_TK = 0.085, DK_FY = -0.2;

    struct dk_VO { float4 pos [[position]]; };
    vertex dk_VO disk_vs(uint vid [[vertex_id]], constant float *u [[buffer(2)]]) {
        float2 c = float2(float(vid & 1), float(vid >> 1));
        float R = u[4];
        float2 p = float2(u[2] + (c.x * 2.0 - 1.0) * 1.5 * R, u[3] + mix(-0.85, 1.45, c.y) * R);
        dk_VO o; o.pos = float4(p.x / u[0] * 2.0 - 1.0, 1.0 - p.y / u[1] * 2.0, 0, 1); return o;
    }
    float dk_h11(float x) { return fract(sin(x * 91.3458) * 47453.5453); }
    inline float3 dk_tint(constant float *u, int i) { return float3(u[48 + 4 * i], u[49 + 4 * i], u[50 + 4 * i]); }
    inline float dk_wrapA(float a) { return a - TAU * floor(a / TAU); }
    inline float dk_angOf(float3 P, float spin) { return dk_wrapA(atan2(P.x, -P.z) - spin); }
    inline int dk_secAt(constant float *u, float a) { int si = -1; for (int i = 0; i < 8; i++) { if (u[17 + 4 * i] > u[16 + 4 * i] && a >= u[16 + 4 * i] && a < u[17 + 4 * i]) si = i; } return si; }
    inline float dk_slabBot(float lift) { return lift * DK_LY; }
    inline float dk_slabTop(float lift, int i) { return dk_slabBot(lift) + (i == 6 ? DK_SH * 0.5 : DK_SH) + lift * 0.03; }
    inline bool dk_inSec(constant float *u, float3 P, int i, float spin, thread float &r, thread float &a) {
        r = length(P.xz); if (r < DK_BIN || r > DK_BOUT) return false;
        a = dk_angOf(P, spin); return a >= u[16 + 4 * i] && a < u[17 + 4 * i];
    }
    inline float2 dk_proj(float3 P, float2 ctr, float R) {
        float3 C = float3(0, DK_CD * DK_SE, DK_CD * DK_CE); float3 fwd = float3(0, -DK_SE, -DK_CE), up = float3(0, DK_CE, -DK_SE);
        float3 v = P - C; float dep = dot(v, fwd); float f = R * DK_CD;
        return float2(ctr.x + v.x * f / dep, ctr.y - dot(v, up) * f / dep);
    }

    // the clear dk_crystal body: depth gradient, concentric grooves, faint stars that sit below the surface (parallax)
    float3 dk_crystal(constant float *u, float3 P, float3 rd, float r, float a, float t, float dark, float R, float dpr, float hov, float freeK) {
        float3 deep = dark > 0.5 ? float3(0.030, 0.040, 0.095) : float3(0.78, 0.81, 0.93);
        float3 mid  = dark > 0.5 ? float3(0.055, 0.085, 0.180) : float3(0.86, 0.88, 0.97);
        float3 edge = dark > 0.5 ? float3(0.150, 0.250, 0.520) : float3(0.70, 0.74, 0.92);
        float3 c = mix(deep, mid, sst(0.95, 0.15, r));
        c = mix(c, edge, sst(0.80, 1.0, r) * 0.6);
        float pxu = 1.0 / R;
        // a faint prism dk_tint turning slowly with the platter: cyan to violet to rose
        float hue = a * 2.0 + r * 3.0;
        c += float3(0.5 + 0.5 * sin(hue), 0.5 + 0.5 * sin(hue + 2.1), 0.5 + 0.5 * sin(hue + 4.2)) * sst(0.35, 0.95, r) * (dark > 0.5 ? 0.035 : 0.05);
        c *= 1.0 - (dark > 0.5 ? 0.0 : 0.10) * sst(0.3, 1.0, r);
        // fine grooves on the hub, crisp 1 px lines
        float hubK = sst(DK_BIN - 0.02, DK_BIN - 0.08, r) * sst(0.08, 0.14, r);
        float gr = abs(fract(r * 22.0) - 0.5) / 22.0;
        float gl = sst(1.1 * pxu, 0.2 * pxu, gr) * hubK;
        c += (dark > 0.5 ? float3(0.30, 0.38, 0.75) : float3(-0.14, -0.14, -0.05)) * gl * 0.16;
        // spindle ring
        float sp = sst(1.4 * pxu, 0.3 * pxu, abs(r - 0.075));
        c += (dark > 0.5 ? float3(0.6, 0.75, 1.0) : float3(-0.3, -0.3, -0.15)) * sp * 0.32;
        c *= 1.0 - 0.55 * sst(0.065, 0.02, r) * (dark > 0.5 ? 1.0 : 0.3);
        // ticks every 3 degrees on the outer lip, a longer one every 30
        float tr = (r - 0.955) / 0.03;
        if (tr > 0.0 && tr < 1.0) {
            float stepA = TAU / 120.0; float aa = a;
            float d1 = abs(fract(aa / stepA + 0.5) - 0.5) * stepA * r * R / dpr;
            float dm = abs(fract(aa / (stepA * 10.0) + 0.5) - 0.5) * stepA * 10.0 * r * R / dpr;
            bool major = dm < 0.9;
            float line = sst(0.8, 0.15, d1) * step(tr, major ? 1.0 : 0.5);
            c += (dark > 0.5 ? float3(0.55, 0.7, 1.0) : float3(-0.35, -0.35, -0.1)) * line * (major ? 0.5 : 0.26);
        }
        // stars under the glass
        float2 sp2 = P.xz + rd.xz / max(0.2, -rd.y) * 0.05;
        float cell = 0.05; float2 g = sp2 / cell; float2 id = floor(g); float2 f = fract(g);
        float h = h21(id + 3.0);
        if (h > 0.80) {
            float2 sc = float2(0.2 + 0.6 * h21(id + 7.7), 0.2 + 0.6 * h21(id + 3.1));
            float tw = 0.55 + 0.45 * sin(t * (0.8 + 1.4 * h) + h * 60.0);
            float d = length((f - sc) * cell) * R / dpr;
            float star = sst(1.15, 0.1, d) * tw * (0.5 + 0.5 * h21(id + 1.9));
            c += (dark > 0.5 ? float3(0.80, 0.88, 1.0) : float3(0.16, 0.18, 0.62)) * star * (dark > 0.5 ? 1.0 : 1.8) * (0.30 + 0.9 * freeK) * (1.0 + 0.8 * hov);
        }
        return c;
    }

    fragment float4 disk_fs(dk_VO in [[stage_in]], constant float *u [[buffer(2)]]) {
        float2 ctr = float2(u[2], u[3]); float R = u[4]; float t = u[5]; float spin = u[6]; float dark = u[7];
        float dpr = u[14]; float hovS = u[15]; int hov = int(u[13]);
        float2 s = in.pos.xy - ctr;
        if (s.y < -0.85 * R || s.y > 1.45 * R || abs(s.x) > 1.5 * R) return float4(0);
        float edgeK = 1.0;
        float3 C = float3(0, DK_CD * DK_SE, DK_CD * DK_CE); float3 fwd = float3(0, -DK_SE, -DK_CE), up = float3(0, DK_CE, -DK_SE);
        float3 rd = normalize(fwd * (R * DK_CD) + float3(s.x, 0, 0) - up * s.y);
        float3 ro = C;
        float pxu = 1.0 / R;
        float3 L = normalize(float3(-0.45, 0.85, -0.35));
        float3 col = float3(0); float al = 0;
        float sweepPh = t * 0.32;
        // ---- the slabs
        float bestT = 1e9; int bkind = 0, bsi = -1; float3 bP = float3(0); float bfrac = 0; float br = 0, ba = 0;
        for (int i = 0; i < 7; i++) {
            if (u[17 + 4 * i] <= u[16 + 4 * i]) continue;
            float lift = u[18 + 4 * i];
            float yb = dk_slabBot(lift), yt = dk_slabTop(lift, i);
            float tt = (yt - ro.y) / rd.y; float3 Pt = ro + rd * tt; float r, a;
            bool topIn = dk_inSec(u, Pt, i, spin, r, a);
            if (topIn) { if (tt < bestT) { bestT = tt; bkind = 1; bsi = i; bP = Pt; br = r; ba = a; } continue; }
            float tb = (yb - ro.y) / rd.y; float3 Pb = ro + rd * tb;
            if (dk_inSec(u, Pb, i, spin, r, a)) {
                float lo = tt, hi = tb;
                for (int k = 0; k < 5; k++) { float m = 0.5 * (lo + hi); float r2, a2; if (dk_inSec(u, ro + rd * m, i, spin, r2, a2)) hi = m; else lo = m; }
                if (hi < bestT) { bestT = hi; bkind = 2; bsi = i; bP = ro + rd * hi; bfrac = clamp((bP.y - yb) / max(1e-4, yt - yb), 0.0, 1.0); br = length(bP.xz); ba = dk_angOf(bP, spin); }
            }
        }
        // ---- the platter plane
        float t0 = -ro.y / rd.y; float3 P0 = ro + rd * t0; float r0 = length(P0.xz);
        bool onTop = r0 <= 1.0;
        float3 baseC = float3(0); bool haveBase = false;
        if (onTop) {
            float a0 = dk_angOf(P0, spin); int s0 = dk_secAt(u, a0);
            float inBand = sst(DK_BIN - 0.01, DK_BIN + 0.01, r0) * sst(DK_BOUT + 0.01, DK_BOUT - 0.01, r0);
            float freeK = (s0 == 7 ? 1.0 : 0.0) * inBand;
            float hovFree = (hov == 7 ? hovS : 0.0) * freeK;
            baseC = dk_crystal(u, P0, rd, r0, a0, t, dark, R, dpr, hovFree, freeK);
            if (s0 == 7) baseC += (dark > 0.5 ? float3(0.045, 0.06, 0.14) : float3(-0.03, -0.03, 0.0)) * inBand * (1.0 + 1.5 * hovFree);
            // the socket of a lifted slab: dark, with its own colour spilling up
            if (s0 >= 0 && s0 < 7 && inBand > 0.0) {
                float lf = u[18 + 4 * s0];
                float3 tc = dk_tint(u, s0);
                baseC = mix(baseC, baseC * 0.45 + tc * 0.22 * (dark > 0.5 ? 1.0 : 0.6), inBand * 0.55 + lf * 0.35);
            }
            // outer bevel: a crisp bright lip
            float lip = sst(1.6 * pxu, 0.2 * pxu, abs(r0 - 0.992));
            float lipS = 0.5 + 0.5 * dot(normalize(P0.xz + 1e-5), normalize(float2(-0.6, -0.8)));
            baseC += (dark > 0.5 ? float3(0.65, 0.8, 1.0) : float3(-0.25, -0.25, 0.0) + 0.0) * lip * (0.25 + 0.5 * lipS);
            // inner lip of the band
            float lin = sst(1.4 * pxu, 0.2 * pxu, abs(r0 - (DK_BIN - 0.012)));
            baseC += (dark > 0.5 ? float3(0.5, 0.65, 1.0) : float3(-0.2, -0.2, 0.0)) * lin * 0.22;
            // a slow specular band sliding across the glass
            float sw = pow(0.5 + 0.5 * cos((P0.x * 0.9 + P0.z * 0.5) * 3.4 - sweepPh), 22.0);
            baseC += (dark > 0.5 ? float3(0.55, 0.7, 1.0) : float3(1.0, 1.0, 1.0)) * sw * 0.12 * (1.0 - sst(0.9, 1.0, r0));
            if (u[12] >= 0.0 && r0 < 0.99) {
                float behind = fmod(u[12] - a0 + 2.0 * TAU, TAU);
                float trail = exp(-behind * 2.6) * (0.2 + 0.8 * sst(0.1, 0.5, r0));
                float head = exp(-behind * 90.0);
                baseC += (dark > 0.5 ? float3(0.45, 0.8, 1.0) : float3(-0.1, 0.1, 0.5)) * (trail * 0.16 + head * 0.30);
            }
            haveBase = true;
        }
        if (bkind != 0) {
            int i = bsi; float lift = u[18 + 4 * i];
            float3 tc = dk_tint(u, i);
            float dim = 1.0 - 0.38 * hovS * (hov == i ? 0.0 : 1.0);
            float hv = (hov == i) ? hovS : 0.0;
            float tt = clamp((br - DK_BIN) / (DK_BOUT - DK_BIN), 0.0, 1.0);
            float3 c3; float a3 = 0.97;
            if (bkind == 1) {
                // top face: bright glass with fine radial layers, a crisp bevel and the sweeping specular
                float de = min(min(ba - u[16 + 4 * i], u[17 + 4 * i] - ba) * br, min(br - DK_BIN, DK_BOUT - br)) * R / dpr;   // pt to the nearest edge
                float layers = pow(0.5 + 0.5 * cos(br * 62.0), 6.0);
                float body = 0.62 + 0.30 * sin(tt * 3.14159) + 0.10 * layers;
                c3 = tc * body * (dark > 0.5 ? 1.0 : 0.96);
                if (i == 6) {                                                    // purgeable: shimmering, can vanish
                    float s2 = 0.5 + 0.5 * sin(ba * br * R / dpr * 0.5 + br * R / dpr * 0.3 - t * 1.4);
                    c3 *= 0.75 + 0.5 * s2; a3 = 0.40 + 0.40 * s2;
                }
                float sw = pow(0.5 + 0.5 * cos((bP.x * 0.9 + bP.z * 0.5) * 3.4 - sweepPh), 14.0);
                c3 += float3(1.0) * (sw * 0.22 + 0.06 * layers);
                float edge = sst(1.6, 0.3, de);
                c3 = mix(c3, float3(1.0), edge * (0.40 + 0.35 * hv));
                float dotk = sst(2.0, 0.6, abs(de - 4.5)) * 0.10;
                c3 += float3(1.0) * dotk;
                c3 += float3(1.0) * hv * 0.14 + tc * lift * 0.2;
                if (u[12] >= 0.0) { float behind = fmod(u[12] - ba - spin + 2.0 * TAU, TAU); c3 += float3(0.6, 0.85, 1.0) * (exp(-behind * 2.6) * 0.10 + exp(-behind * 90.0) * 0.30); }
            } else {
                // side wall: the layers seen from the side, a seam between two layers, a bright lip along the top
                float v = bfrac;
                c3 = tc * (0.38 + 0.34 * v);
                float seam = sst(0.05, 0.0, abs(v - 0.5));
                c3 += float3(1.0) * seam * 0.30;
                c3 += float3(1.0) * sst(0.88, 1.0, v) * 0.45;
                c3 += float3(1.0) * hv * 0.10 + tc * lift * 0.18;
                if (i == 6) a3 = 0.55;
            }
            if (dark < 0.5) c3 = mix(c3, c3 * 0.92, 0.5);
            c3 *= dim;
            float3 under = haveBase ? baseC : float3(0);
            col = mix(under, c3, a3); al = 1.0;
            if (!haveBase) { col = c3; al = a3; }
        } else if (onTop) {
            col = baseC; al = 1.0;
        } else {
            // platter edge: the side of the dk_crystal, tinted by the slab colours behind it
            float A = dot(rd.xz, rd.xz), B = dot(ro.xz, rd.xz), Cc = dot(ro.xz, ro.xz) - 1.0;
            float disc = B * B - A * Cc; bool wall = false;
            if (disc > 0.0) {
                float tw = (-B - sqrt(disc)) / A; float3 Pw = ro + rd * tw;
                if (tw > 0.0 && Pw.y <= 0.0 && Pw.y >= -DK_TK) {
                    wall = true;
                    float aw = dk_angOf(Pw, spin); int sw2 = dk_secAt(u, aw);
                    float v = clamp(-Pw.y / DK_TK, 0.0, 1.0);
                    float3 body = dark > 0.5 ? mix(float3(0.10, 0.16, 0.34), float3(0.03, 0.05, 0.12), v) : mix(float3(0.80, 0.84, 0.96), float3(0.62, 0.66, 0.84), v);
                    if (sw2 >= 0 && sw2 < 7) body = mix(body, dk_tint(u, sw2), 0.30 * (1.0 - 0.5 * v));
                    float lipw = sst(0.16, 0.0, v);
                    body += (dark > 0.5 ? float3(0.55, 0.75, 1.0) : float3(1.0, 1.0, 1.0)) * lipw * 0.55;
                    float spec = pow(max(0.0, 0.5 + 0.5 * dot(normalize(float2(Pw.x, Pw.z)), normalize(float2(-0.7, 0.7)))), 6.0);
                    body += float3(1.0) * spec * 0.14 * (1.0 - v);
                    float dimw = (hov >= 0 && hov < 7) ? 1.0 - 0.3 * hovS : 1.0;
                    col = body * dimw; al = 1.0;
                }
            }
            if (!wall) {
                // the floor: a soft contact glow (shadow in light mode) and the platter mirrored in it
                float tf = (DK_FY - ro.y) / rd.y; float3 F = ro + rd * tf; float rF = length(F.xz);
                float halo = sst(1.55, 0.95, rF);
                float bez = exp(-pow((rF - 1.10) / 0.014, 2.0));
                float3 hc = dark > 0.5 ? float3(0.20, 0.28, 0.65) * 0.07 * halo + float3(0.45, 0.65, 1.0) * 0.30 * bez : float3(0.30, 0.30, 0.50) * 0.4;
                float ha = ((dark > 0.5 ? 0.07 * halo : 0.16 * halo) + 0.30 * bez) * edgeK;
                float3 ro2 = float3(ro.x, 2.0 * DK_FY - ro.y, ro.z); float3 rd2 = float3(rd.x, -rd.y, rd.z);
                float t2 = (-DK_TK - ro2.y) / rd2.y; float3 Q = ro2 + rd2 * t2; float rq = length(Q.xz);
                float fade = exp(-(t2 - tf) * 1.35);
                float3 rc = float3(0); float ra = 0;
                if (rq <= 1.0 && t2 > 0.0) {
                    float aq = dk_angOf(Q, spin); int sq = dk_secAt(u, aq);
                    float3 deepc = dark > 0.5 ? float3(0.07, 0.11, 0.24) : float3(0.55, 0.58, 0.80);
                    float band = sst(DK_BIN - 0.01, DK_BIN + 0.01, rq) * sst(DK_BOUT + 0.01, DK_BOUT - 0.01, rq);
                    if (sq >= 0 && sq < 7) deepc = mix(deepc, dk_tint(u, sq), band * 0.55);
                    rc = deepc; ra = fade * (dark > 0.5 ? 0.6 : 0.34) * sst(1.0, 0.92, rq) * edgeK;
                }
                // pressure ring: a track on the floor around the platter, filled clockwise from 12 o'clock by the busy share, green / amber / red
                if (u[120] >= 0.0) {
                    float pw = 0.034; float rg = exp(-pow((rF - 1.10) / pw, 2.0)); float rk = sst(0.075, 0.0, abs(rF - 1.10));
                    float fa = dk_wrapA(atan2(F.x, -F.z)) / TAU; float fill = sst(u[120] + 0.004, u[120] - 0.004, fa) * (u[120] > 0.0 ? 1.0 : 0.0);
                    float tip = u[120] * TAU; float2 tp = 1.10 * float2(sin(tip), -cos(tip)); float knob = sst(0.05, 0.0, length(F.xz - tp));
                    float3 pc = float3(u[121], u[122], u[123]);
                    float track = rk * (dark > 0.5 ? 0.22 : 0.18), arc = rk * fill * 0.95 + knob * 0.9 * step(0.001, u[120]);
                    float3 add = pc * (arc + 0.35 * rg * fill) + (dark > 0.5 ? float3(0.45, 0.6, 1.0) : float3(0.3, 0.3, 0.5)) * track * (1.0 - fill);
                    float aadd = saturate(arc + track * (1.0 - fill)) * edgeK;
                    hc = mix(hc, add / max(aadd, 0.001), saturate(aadd)); ha = max(ha, aadd);
                }
                col = hc * ha + rc * ra; al = ha + ra * (1.0 - ha);
                col = hc * ha * (1.0 - ra) + rc * ra;
                if (al <= 0.001) return float4(0);
                return float4(col * al * u[15], al * u[15]);
            }
        }
        float aa = saturate(al) * u[15]; return float4(saturate(col) * aa, aa);
    }

    struct dk_PV { float4 pos [[position]]; float4 col; float sz [[point_size]]; };
    vertex dk_PV dkp_vs(uint vid [[vertex_id]], constant float *u [[buffer(2)]]) {
        uint stream = vid / uint(DK_NP * 3); uint rest = vid % uint(DK_NP * 3); uint pi = rest / 3; uint tl = rest % 3;
        float fi = float(pi) + 1.0 + 200.0 * float(stream);
        float h1 = dk_h11(fi * 1.37), h2 = dk_h11(fi * 2.71 + 9.3), h3 = dk_h11(fi * 3.31 + 4.1), h4 = dk_h11(fi * 5.17 + 1.3), h5 = dk_h11(fi * 7.77 + 2.2);
        float ph = stream == 0 ? u[8] : u[9]; float den = stream == 0 ? u[10] : u[11];
        float f = fract(h1 + ph) - float(tl) * 0.04;
        float alive = saturate((den - h2) * 12.0);
        float dpr = u[14]; float R = u[4]; float spin = u[6];
        float2 ctr = float2(u[2], u[3]);
        // six lanes per river so it reads as streams, not a cloud
        float lane = floor(h3 * 6.0); float lat = (h4 - 0.5) * 0.07;
        float fc = saturate(f);
        float3 p;
        if (stream == 0) {
            // reads: lift off the platter on its right and near side, climb to the top right
            float aa = 0.30 + 0.17 * lane + (h5 - 0.5) * 0.10; float rr = 0.50 + 0.38 * h2;
            float3 S = float3(rr * sin(aa), DK_SH, -rr * cos(aa));
            float e = pow(fc, 1.25);
            float3 D = float3(0.75, 0.80, -0.40);
            p = S + D * e + float3(0.0, 0.0, 0.0) + float3(lat, lat * 0.5, 0.0) * (0.3 + e) + float3(0.0, sin(e * 5.0 + lane) * 0.04, 0.0);
        } else {
            // writes: arrive from the top left and settle on the platter's left side
            float aa = -0.35 - 0.17 * lane + (h5 - 0.5) * 0.10; float rr = 0.50 + 0.38 * h2;
            float3 E = float3(rr * sin(aa), DK_SH, -rr * cos(aa));
            float3 S = E + float3(-0.80, 0.85, -0.35);
            float e = 1.0 - pow(1.0 - fc, 1.25);
            p = mix(S, E, e) + float3(lat, lat * 0.5, 0.0) * (1.0 - 0.7 * e) + float3(0.0, sin(e * 5.0 + lane) * 0.04, 0.0);
        }
        float fade = sst(0.0, 0.14, f) * sst(1.0, 0.72, f);
        float tail = tl == 0 ? 1.0 : (tl == 1 ? 0.55 : 0.28);
        float3 col = stream == 0 ? float3(u[112], u[113], u[114]) : float3(u[116], u[117], u[118]);
        float2 px = dk_proj(p, ctr, R);
        dk_PV o;
        o.pos = float4(px.x / u[0] * 2.0 - 1.0, 1.0 - px.y / u[1] * 2.0, 0, 1);
        float3 C = float3(0, DK_CD * DK_SE, DK_CD * DK_CE); float dep = dot(p - C, float3(0, -DK_SE, -DK_CE));
        float sc = DK_CD / dep;
        float edgeFade = u[15];
        o.col = float4(col, alive * fade * tail * edgeFade * (0.65 + 0.35 * h1));
        o.sz = (2.2 + 2.2 * h4) * dpr * sc * (tl == 0 ? 1.0 : (tl == 1 ? 0.8 : 0.6));
        if (alive <= 0.0 || f < 0.0) { o.pos = float4(2, 2, 2, 1); o.sz = 0; }
        return o;
    }
    fragment float4 dkp_fs(dk_PV in [[stage_in]], float2 pc [[point_coord]], constant float *u [[buffer(2)]]) {
        float d = length(pc - 0.5) * 2.0;
        float a = sst(1.0, 0.45, d) * in.col.a;
        float3 c = mix(in.col.rgb, float3(1.0), 0.35 * sst(0.5, 0.0, d)) * (u[7] > 0.5 ? 1.0 : 0.9);
        return float4(c * a, a);
    }
"""#
}
