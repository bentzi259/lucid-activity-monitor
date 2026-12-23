import Foundation

/// The GPU hero's scene: app windows floating above the shader-core array, the light they send down, the frame that leaves for the display, the
/// graphics-memory reservoir. Uniforms (floats):
///  0 resX 1 resY 2 centreX 3 centreY 4 platter radius px 5 time 6 dark 7 dpr 8 busy 0...1 9 frame-flow phase 10 flow density 11 hovered window (-1)
///  12 hover strength 13 windows 14 cores 15 clock phase 16 memory fill 17 refresh (Hz / 120) 18 columns 19 rows 20 screen sweep
///  24+8i window i (r g b share lift 0 0 0), 5 windows; 64+4k tile k (brightness, owner window, 0, 0), 32 tiles.
/// Atlas bands: 0...4 window names, 5 display, 6 memory, 7 cores.
enum GPUHeroShader {
    static let uniformCount = 200
    static let bands: [SIMD4<Int>] = (0..<5).map { SIMD4(0, $0 * 64, 640, 64) } + (5..<8).map { SIMD4(0, $0 * 64, 640, 64) }
    /// A steeper, closer camera than the shared disc view: the scene is wider than tall, so looking down more lets it fill the box.
    static let elev = 1.00, camD = 8.0
    static let source = HeroShaders.prelude(elev: elev, camD: camD) + """
    constant float GR = 3.2;   // the glass floor is much wider than the scene, so its rim is out of view
    constant float AX = -0.06, AZ = 0.20, PITCH = 0.083, TY = 0.045;
    constant float3 TANK = float3(-0.60, 0.15, 0.20);
    constant float3 PANEL = float3(0.62, 0.31, -0.02);

    inline float4 bandOf(int i) { return float4(0, i * 64, 640, 64); }
    inline float sheetY(int i, int n, float lift) { return 0.36 + (n > 1 ? min(0.13, 0.36 / float(n - 1)) : 0.0) * float(n - 1 - i) + 0.06 * lift; }
    inline float3 sheetCol(constant float *u, int i) { return float3(u[24 + 8 * i], u[25 + 8 * i], u[26 + 8 * i]); }
    inline float2 tilePos(int k, int cols, int rows) { int c = k % cols, r = k / cols; return float2(AX + (float(c) - 0.5 * float(cols - 1)) * PITCH, AZ + (float(r) - 0.5 * float(rows - 1)) * PITCH); }
    inline float pgl(float3 ro, float3 rd, float3 P, float rad) {
        float3 v = P - ro; float tt = dot(v, rd); if (tt < 0.0) return 0.0;
        float d = length(v - rd * tt); return exp(-(d * d) / (rad * rad));
    }
    // a beam whose light travels along it: modulate by a bright dot at height yd
    inline float gbeam(float3 ro, float3 rd, float2 axis, float y0, float y1, float rad, float yd) {
        float2 o = ro.xz - axis; float2 d = rd.xz; float a = dot(d, d);
        if (a < 1e-7) return 0.0;
        float tc = -dot(o, d) / a; if (tc < 0.0) return 0.0;
        float dist = length(o + d * tc); if (dist > rad) return 0.0;
        float chord = 2.0 * sqrt(max(0.0, rad * rad - dist * dist));
        float ym = ro.y + rd.y * tc;
        float vy = smoothstep(y0 - 0.02, y0 + 0.07, ym) * smoothstep(y1 + 0.02, y1 - 0.07, ym);
        // gaussian across the beam (zero at the edge of the volume, so there is no hard line), a wide soft pulse along it
        float g = dist / rad;
        float prof = max(0.0, exp(-3.6 * g * g) - 0.027) * 1.03;
        float dd = (ym - yd) / 0.16;
        return prof * chord / rad * vy * (0.42 + 0.50 * exp(-dd * dd));
    }
    // the screen: the composed frame, one window per app, a refresh sweep
    float3 screenCol(constant float *u, float2 uv, float t, float dark, int n) {
        float3 bg = dark > 0.5 ? float3(0.03, 0.05, 0.12) : float3(0.74, 0.79, 0.94);
        float3 c = bg;
        for (int i = n - 1; i >= 0; i--) {
            float sh = u[27 + 8 * i];
            float s = 0.42 + 0.9 * sqrt(max(sh, 0.02));
            float2 ctr = float2(0.34 + 0.30 * fract(0.37 * float(i) + 0.1), 0.52 + 0.14 * (float(i % 3) - 1.0));
            float2 half2 = float2(0.30, 0.24) * min(1.0, s);
            float2 q = abs(uv - ctr) - half2;
            float inside = step(max(q.x, q.y), 0.0);
            if (inside > 0.0) {
                float3 wc = sheetCol(u, i);
                float bar = step(ctr.y + half2.y - 0.07, uv.y);
                c = mix(c, wc * (dark > 0.5 ? 0.55 : 0.8), 0.50 + 0.2 * bar);
                float ln = step(0.5, fract((uv.y - ctr.y) * 18.0)) * step(uv.y, ctr.y + half2.y - 0.09) * 0.06;
                c += float3(1.0) * ln * (dark > 0.5 ? 1.0 : -0.5);
            }
            c = mix(c, wc_edge(u, i), smoothstep(0.008, 0.0, abs(max(q.x, q.y))) * 0.8);
        }
        return c;
    }
    """.replacingOccurrences(of: "wc_edge(u, i)", with: "sheetCol(u, i)") + """

    float4 gpuObjs(float3 ro, float3 rd, constant float *u, texture2d<float> atl, sampler sm, bool refl) {
        float R = u[4], t = u[5], dark = u[6]; float pxu = 1.0 / R;
        float busy = u[8]; int hov = int(u[11]); float hovS = u[12]; int ns = int(u[13]), nk = int(u[14]);
        int cols = int(u[18]), rows = int(u[19]);
        float4 res = float4(0);
        float ta, tb; float3 n;
        // the slab under the tiles
        float3 hs = float3(0.5 * float(cols) * PITCH + 0.02, 0.02, 0.5 * float(rows) * PITCH + 0.02);
        if (!refl && boxHit(ro, rd, float3(AX, 0.02, AZ), hs, ta, tb, n) && ta > 0.0) {
            float3 P = ro + rd * ta;
            if (n.y > 0.5) {
                float3 base = dark > 0.5 ? float3(0.035, 0.065, 0.16) : float3(0.80, 0.85, 0.96);
                float ed = edgeD(P, float3(AX, 0.02, AZ), hs, n) / pxu;
                base = mix(base, dark > 0.5 ? float3(0.5, 0.8, 0.95) : float3(0.1, 0.25, 0.5), smoothstep(1.6, 0.2, ed) * 0.8);
                res = float4(base * 0.94, 0.94);
            } else {
                float v = saturate(P.y / 0.04);
                float3 sc = dark > 0.5 ? mix(float3(0.05, 0.10, 0.22), float3(0.22, 0.45, 0.65), v) : mix(float3(0.62, 0.70, 0.88), float3(0.84, 0.90, 0.98), v);
                res = float4(sc * 0.94, 0.94);
            }
        }
        // front hits: tiles, the display, the foot
        float bestT = 1e9; int bid = -1; float3 bn = float3(0), bc = float3(0), bh = float3(0);
        float qa, qb; float3 qn;
        if (boxHit(ro, rd, float3(AX, 0.1, AZ), float3(hs.x, 0.1, hs.z), qa, qb, qn)) {
            for (int k = 0; k < 32; k++) {
                if (k >= nk) break;
                float b = u[64 + 4 * k]; float hh = 0.010 + 0.030 * b;
                float2 pp = tilePos(k, cols, rows);
                float3 c = float3(pp.x, 2.0 * 0.02 + hh, pp.y); float3 h = float3(0.034, hh, 0.034);
                if (boxHit(ro, rd, c, h, ta, tb, n) && ta > 0.0 && ta < bestT) { bestT = ta; bid = k; bn = n; bc = c; bh = h; }
            }
        }
        float3 pc = PANEL, ph = float3(0.25, 0.18, 0.012);
        if (boxHit(ro, rd, pc, ph, ta, tb, n) && ta > 0.0 && ta < bestT) { bestT = ta; bid = 200; bn = n; bc = pc; bh = ph; }
        if (boxHit(ro, rd, float3(PANEL.x, 0.065, PANEL.z), float3(0.05, 0.065, 0.014), ta, tb, n) && ta > 0.0 && ta < bestT) { bestT = ta; bid = 201; bn = n; bc = float3(PANEL.x, 0.065, PANEL.z); bh = float3(0.05, 0.065, 0.014); }
        // the reservoir: liquid first, its glass over it
        float fill = u[16]; float fh = 0.012 + 0.27 * fill;
        {
            float3 lc = float3(TANK.x, 0.006 + fh * 0.5, TANK.z), lh = float3(0.105, fh * 0.5, 0.185);
            if (boxHit(ro, rd, lc, lh, ta, tb, n) && ta > 0.0) {
                float3 P = ro + rd * ta; float3 g = dark > 0.5 ? float3(0.12, 0.88, 0.62) : float3(0.05, 0.62, 0.42);
                float wave = 0.5 + 0.5 * sin(P.x * 24.0 + P.z * 15.0 - t * 1.6 + vnoise(P.xz * 9.0) * 3.0);
                float ed = edgeD(P, lc, lh, n) / pxu;
                float3 c3 = g * (n.y > 0.5 ? (0.65 + 0.35 * wave) : (0.18 + 0.50 * saturate((P.y) / max(fh, 0.02)))) ;
                c3 = mix(c3, float3(1.0), smoothstep(1.4, 0.2, ed) * (n.y > 0.5 ? 0.6 : 0.25));
                float a3 = n.y > 0.5 ? 0.92 : 0.72;
                res = over(float4(c3 * a3, a3), res);
            }
            float3 gc = TANK, gh = float3(0.12, 0.15, 0.20);
            if (boxHit(ro, rd, gc, gh, ta, tb, n) && ta > 0.0) {
                float3 P = ro + rd * ta; float ed = edgeD(P, gc, gh, n) / pxu;
                float rim = smoothstep(1.6, 0.2, ed);
                float3 c3 = (dark > 0.5 ? float3(0.55, 0.78, 1.0) : float3(0.12, 0.25, 0.6)) * (rim * 0.9 + 0.05) + float3(1.0) * pow(0.5 + 0.5 * cos((P.x * 2.0 + P.y * 3.0) * 2.4 - t * 0.3), 16.0) * 0.06;
                float a3 = 0.05 + 0.85 * rim;
                res = over(float4(c3 * a3, a3), res);
            }
        }
        if (bid >= 0) {
            float3 P = ro + rd * bestT; float ed = edgeD(P, bc, bh, bn) / pxu; float rim = smoothstep(1.6, 0.2, ed);
            float4 fr;
            if (bid < 100) {
                int k = bid; float b = u[64 + 4 * k]; int o = int(u[65 + 4 * k]);
                float3 oc = o >= 0 ? sheetCol(u, o) : float3(0.2, 0.4, 0.9);
                float dim = 1.0 - 0.55 * hovS * ((hov >= 0 && o != hov) ? 1.0 : 0.0);
                float3 base = dark > 0.5 ? float3(0.05, 0.10, 0.22) : float3(0.62, 0.70, 0.90);
                float pulse = 0.82 + 0.18 * sin(u[15] - P.x * 7.0);
                float3 c3 = mix(base, oc * (0.8 + 0.5 * pulse) + float3(1.0) * 0.12 * (dark > 0.5 ? 1.0 : 0.3), b);
                if (bn.y < 0.5) c3 *= 0.55 + 0.5 * saturate((P.y - 0.04) / max(0.01, 2.0 * bh.y));
                c3 = mix(c3, float3(1.0), rim * (0.25 + 0.4 * b));
                c3 *= dim;
                float a3 = 0.9;
                fr = float4(c3 * a3, a3);
            } else if (bid == 200) {
                if (bn.z > 0.5) {
                    float2 uv = float2((P.x - (bc.x - bh.x)) / (2.0 * bh.x), (P.y - (bc.y - bh.y)) / (2.0 * bh.y));
                    float3 c3 = dark > 0.5 ? float3(0.07, 0.11, 0.24) : float3(0.55, 0.62, 0.86);
                    if (uv.x > 0.05 && uv.x < 0.95 && uv.y > 0.22 && uv.y < 0.95) {
                        float2 sv = float2((uv.x - 0.05) / 0.90, (uv.y - 0.22) / 0.73);
                        c3 = screenCol(u, sv, t, dark, ns);
                        float sweep = smoothstep(0.05, 0.0, abs(sv.y - u[20])) * 0.22 * (0.4 + busy);
                        c3 += float3(1.0) * sweep * (dark > 0.5 ? 1.0 : 0.3);
                        c3 *= 0.9 + 0.1 * sin(sv.y * 140.0);
                        c3 = mix(c3, float3(1.0), smoothstep(1.4, 0.2, ed) * 0.6);
                    } else {
                        c3 = mix(c3, dark > 0.5 ? float3(0.7, 0.85, 1.0) : float3(0.1, 0.2, 0.5), smoothstep(1.4, 0.2, ed) * 0.8);
                        float lc = refl ? 0.0 : labV(atl, sm, bandOf(5), float4(bc.x - 0.20, bc.x + 0.20, bc.y - bh.y + 0.004, bc.y - bh.y + 0.056), P.xy, pxu);
                        c3 = mix(c3, dark > 0.5 ? float3(0.85, 0.93, 1.0) : float3(0.1, 0.15, 0.45), lc * 0.85);
                    }
                    fr = float4(c3, 1.0);
                } else {
                    float3 c3 = (dark > 0.5 ? float3(0.12, 0.2, 0.42) : float3(0.6, 0.66, 0.88)) + float3(1.0) * rim * 0.4;
                    fr = float4(c3 * 0.95, 0.95);
                }
            } else {
                float3 c3 = (dark > 0.5 ? float3(0.10, 0.18, 0.38) : float3(0.6, 0.67, 0.88)) + float3(1.0) * rim * 0.3;
                fr = float4(c3 * 0.9, 0.9);
            }
            res = over(fr, res);
        }
        // light (under the sheets, so no window title is ever washed out): beams from each lit tile up to its window, with a dot of light running down them; the frame leaving for the display
        float4 gl = float4(0);
        for (int k = 0; k < 32; k++) {
            if (k >= nk) break;
            float b = u[64 + 4 * k]; int o = int(u[65 + 4 * k]); if (b < 0.01 || o < 0) continue;
            float2 pp = tilePos(k, cols, rows);
            float yTop = sheetY(o, ns, u[28 + 8 * o]);
            float yd = mix(yTop, 0.06, fract(t * 0.30 + h11(float(k) * 3.1)));
            float bb = gbeam(ro, rd, pp, 0.06, yTop, 0.052, yd);
            float dim = 1.0 - 0.6 * hovS * ((hov >= 0 && o != hov) ? 1.0 : 0.0);
            gl += glowOf(sheetCol(u, o), bb * smoothstep(0.0, 0.25, b) * b * 0.30 * dim, dark);
        }
        res = res + gl * (dark > 0.5 ? 1.0 : (1.0 - res.a));
        // the window sheets, lowest first so each lies over the ones below it
        for (int i = 4; i >= 0; i--) {
            if (i >= ns || refl) continue;
            float lift = u[28 + 8 * i]; float sh = u[27 + 8 * i];
            float y = sheetY(i, ns, lift);
            float3 c = float3(AX + 0.035 * (float(i) - 0.5 * float(ns - 1)), y, AZ - 0.02);
            float2 hx = float2(0.37, 0.19);
            float tt = (y - ro.y) / rd.y; if (tt <= 0.0) continue;
            float3 P = ro + rd * tt; float2 q = P.xz - c.xz;
            float2 d2 = abs(q) - (hx - 0.03); float sd = length(max(d2, 0.0)) + min(max(d2.x, d2.y), 0.0) - 0.03;
            if (sd > 0.0) continue;
            float3 wc = sheetCol(u, i);
            float dim = 1.0 - 0.5 * hovS * ((hov >= 0 && hov != i) ? 1.0 : 0.0);
            float hv = (hov == i) ? hovS : 0.0;
            float rim = smoothstep(1.6 * pxu, 0.2 * pxu, -sd);
            float bar = smoothstep(-hx.y + 0.062, -hx.y + 0.058, q.y);
            float3 col = wc * (dark > 0.5 ? 0.12 + 0.30 * sqrt(sh) + 0.20 * hv : 0.55 + 0.35 * sqrt(sh) + 0.1 * hv);
            float a = (dark > 0.5 ? 0.16 : 0.22) + 0.22 * sqrt(sh) + 0.10 * hv;
            // the window's content: faint lines of text
            float ly = (q.y + hx.y) / 0.034; float li = floor(ly);
            float ll = step(0.55, h21(float2(li, float(i) * 3.7))) * step(0.25, fract(ly)) * step(fract(ly), 0.55) * step(q.y, hx.y - 0.05) * step(hx.y * 0.0 - 0.14, q.y + 0.14) * step(-hx.y + 0.075, q.y);
            float len = 0.35 + 0.55 * h21(float2(li, float(i) + 9.0));
            ll *= step(q.x + hx.x - 0.07, len * (2.0 * hx.x - 0.14)) * step(0.0, q.x + hx.x - 0.07);
            col += wc * ll * 0.22; a += ll * 0.08;
            col += wc * bar * 0.35; a += bar * 0.22;
            float lc = lab(atl, sm, bandOf(i), float4(q.x * 0 + c.x - 0.27, c.x + 0.27, c.z - hx.y + 0.006, c.z - hx.y + 0.056), P, pxu);
            col = mix(col, float3(1.0), lc * 0.9 * (dark > 0.5 ? 1.0 : 0.0)) ; if (dark < 0.5) col = mix(col, float3(0.08, 0.10, 0.30), lc * 0.9);
            a = max(a, lc * 0.9);
            float sw = pow(0.5 + 0.5 * cos((q.x * 2.2 + q.y * 1.4) * 3.0 - t * 0.45 + float(i)), 4.0);
            col += float3(1.0) * sw * 0.07; a += sw * 0.03;
            col = mix(col, mix(wc, float3(1.0), 0.45), rim * (0.80 + 0.2 * hv));
            a = max(a, rim * 0.92);
            col *= dim; a *= (0.6 + 0.4 * dim);
            res = over(float4(col * saturate(a) * (dark > 0.5 ? 1.0 : 0.9), saturate(a)), res);
        }
        float4 fl = float4(0);
        float dens = u[10];
        for (int i = 0; i < 28; i++) {
            float s = float(i) / 27.0;
            float3 p = float3(mix(AX + 0.40, PANEL.x - 0.10, s), 0.05 + 0.07 * s, mix(AZ - 0.02, PANEL.z + 0.14, ease(s)));
            fl += glowOf(float3(0.5, 0.85, 1.0), pgl(ro, rd, p, 0.012) * 0.08, dark);
        }
        for (int j = 0; j < 7; j++) {
            for (int tr = 0; tr < 3; tr++) {
                float s = fract(u[9] * (0.6 + 0.4 * u[17]) + float(j) / 7.0 - float(tr) * 0.022); if (float(j) / 7.0 > dens + 0.15) continue;
                float3 p = float3(mix(AX + 0.40, PANEL.x - 0.10, s), 0.05 + 0.07 * s, mix(AZ - 0.02, PANEL.z + 0.14, ease(s)));
                fl += glowOf(mix(float3(0.5, 0.9, 1.0), float3(1.0), 0.5), pgl(ro, rd, p, 0.020 - 0.003 * float(tr)) * (tr == 0 ? 0.9 : (tr == 1 ? 0.45 : 0.2)) * smoothstep(0.0, 0.08, s) * smoothstep(1.0, 0.9, s), dark);
            }
        }
        res = res + fl * (dark > 0.5 ? 1.0 : (1.0 - res.a));
        return res;
    }

    fragment float4 h_fs(VO in [[stage_in]], constant float *u [[buffer(0)]], texture2d<float> atl [[texture(0)]], sampler sm [[sampler(0)]]) {
        float2 ctr = float2(u[2], u[3]); float R = u[4]; float t = u[5]; float dark = u[6]; float dpr = u[7];
        float2 s = in.pos.xy - ctr;
        if (s.y < -1.15 * R || s.y > 1.45 * R || abs(s.x) > 1.5 * R) return float4(0);
        float edgeK = smoothstep(0.0, 70.0 * dpr, in.pos.x) * smoothstep(0.0, 70.0 * dpr, u[0] - in.pos.x) * smoothstep(0.0, 60.0 * dpr, u[1] - in.pos.y);
        float3 C = float3(0, CD * SE, CD * CE); float3 fwd = float3(0, -SE, -CE), up = float3(0, CE, -SE);
        float3 rd = normalize(fwd * (R * CD) + float3(s.x, 0, 0) - up * s.y);
        float3 ro = C;
        float pxu = 1.0 / R;
        float4 ob = gpuObjs(ro, rd, u, atl, sm, false);
        float4 fl = float4(0);
        float t0 = -ro.y / rd.y; float3 P0 = ro + rd * t0; float r0 = length(P0.xz) / GR;
        if (r0 <= 1.0) {
            float pulse = fract(t * 0.07);
            float3 base = discBase(P0 / GR, rd, t, dark, R * GR, dpr, pulse, float3(0.2, 0.9, 0.7) * (0.3 + u[8]));
            // floor labels
            float lm = lab(atl, sm, bandOf(6), float4(-0.72, -0.44, 0.500, 0.542), P0, pxu);
            float lk = lab(atl, sm, bandOf(7), float4(AX - 0.16, AX + 0.16, 0.455, 0.495), P0, pxu);
            float3 ink = dark > 0.5 ? float3(0.70, 0.85, 1.0) : float3(0.10, 0.16, 0.48);
            base = mix(base, ink, max(lm, lk) * 0.6);
            float4 rf = gpuObjs(P0, float3(rd.x, -rd.y, rd.z), u, atl, sm, true);
            float fade = (dark > 0.5 ? 0.34 : 0.22) * smoothstep(1.0, 0.8, r0);
            base = base * (1.0 - rf.a * fade) + rf.rgb * fade;
            float2 q = abs(P0.xz - float2(AX, AZ)) - float2(0.5, 0.25); float sd = max(0.0, length(max(q, 0.0)) + min(max(q.x, q.y), 0.0));
            base += (dark > 0.5 ? float3(0.05, 0.30, 0.45) * 0.20 * exp(-sd * 8.0) * (0.3 + u[8]) : float3(-0.2) * exp(-sd * 14.0));
            fl = float4(base, 1.0);
        } else {
            float4 w = discWall(ro, rd, dark, R);
            if (w.a > 0.0) fl = w;
            else {
                float tf = (FY - ro.y) / rd.y; float3 F = ro + rd * tf; float rF = length(F.xz);
                float halo = smoothstep(1.55, 0.95, rF);
                float3 hc = dark > 0.5 ? float3(0.20, 0.28, 0.65) * 0.07 * halo : float3(0.30, 0.30, 0.50) * 0.4;
                float ha = (dark > 0.5 ? 0.07 * halo : 0.16 * halo) * edgeK;
                fl = float4(hc * ha, ha);
            }
        }
        { float2 nn = abs(in.pos.xy / float2(u[0], u[1]) * 2.0 - 1.0); fl *= 1.0 - smoothstep(0.78, 1.0, max(nn.x, nn.y)); }   // the glass floor is clear well inside the scene edges
        float4 o = over(ob, fl);
        if (o.a <= 0.001) return float4(0);
        return float4(saturate(o.rgb), saturate(o.a));
    }
    """
}
