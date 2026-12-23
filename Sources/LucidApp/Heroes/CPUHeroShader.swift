import Foundation

/// The CPU hero's scene: the chip package from straight above (elevation 1.10 rad, 9 radii away) on the glass floor. No platter rim, no engraved
/// text: every word on the page is a 2D label drawn by SwiftUI over this picture (CPUOverlay.swift), placed with the same projection.
/// Each core is a flat glass cell about 66 x 60 pt; its load is the fill level of the cell (blue under 50%, cyan under 85%, amber above) and
/// a low extrusion that never rises above 0.05 radii. Uniforms (floats):
///  0 resX 1 resY 2 centreX 3 centreY (screen point of the platter origin) 4 platter radius px 5 time 6 dark 7 dpr 8 total load 9 packet phase
///  10 packet density 11 hovered cluster (-1) 12 hover strength 13 clusters 14 cores 15 hovered core (-1)
///  16+8i cluster i (x0 x1 z0 z1 avg lift l2z0 l2z1), 6 clusters; 64+4k core k (x z load cluster), 32 cores.
enum CPUHeroShader {
    static let uniformCount = 192
    static let source = HeroShaders.prelude(elev: CPUGeometry.elev, camD: CPUGeometry.camD) + """
    constant float SY0 = 0.015, SY1 = 0.06, CHH = \(CPULayout.cellHalf), CHZ = \(CPULayout.cellHalfZ), HOTAT = \(CPUTier.hotAt);

    // blue under 50%, cyan under 85%, amber above
    inline float3 tierCol(float l, float dark) {
        l = saturate(l);
        float3 a = float3(0.22, 0.50, 1.0), b = float3(0.08, 0.80, 0.96), c = float3(1.0, 0.66, 0.20);
        float3 r = mix(mix(a, b, smoothstep(0.46, 0.54, l)), c, smoothstep(0.845, 0.855, l));
        return dark > 0.5 ? r : r * 0.82;
    }
    inline float colH(float load) { return 0.006 + 0.044 * pow(saturate(load), 0.85); }

    // a packet's place on its way from a cluster to the memory side of the package: out the front of the cluster, onto the trunk, along it
    inline float2 packetPos(float cx, float dir, float s) {
        float feeder = 0.08, trunk = max(0.05, 0.60 - abs(cx));
        float d = s * (feeder + trunk);
        return d < feeder ? float2(cx, 0.17 + d) : float2(cx + dir * (d - feeder), 0.25);
    }

    float4 subTop(float3 P, constant float *u) {
        float R = u[4], t = u[5], dark = u[6], dens = u[10]; float pxu = 1.0 / R; int nc = int(u[13]), nk = int(u[14]); int hov = int(u[11]); float hovS = u[12];
        float3 base = dark > 0.5 ? float3(0.040, 0.068, 0.165) : float3(0.84, 0.87, 0.97);
        float3 hi = dark > 0.5 ? float3(0.55, 0.72, 1.0) : float3(0.14, 0.20, 0.58);
        float2 g = abs(fract(P.xz / 0.05 + 0.5) - 0.5) * 0.05;
        base = mix(base, hi, smoothstep(0.9 * pxu, 0.1 * pxu, min(g.x, g.y)) * 0.05);
        base = mix(base, hi, smoothstep(1.6 * pxu, 0.2 * pxu, min(0.64 - abs(P.x), min(P.z + 0.34, 0.32 - P.z))) * 0.7);
        // the die
        float dd = min(0.60 - abs(P.x), min(P.z + 0.32, 0.30 - P.z));
        float3 dieC = dark > 0.5 ? float3(0.022, 0.040, 0.110) : float3(0.76, 0.81, 0.95);
        base = mix(base, dieC, smoothstep(-0.5 * pxu, 0.5 * pxu, dd) * 0.94);
        base = mix(base, hi, smoothstep(1.4 * pxu, 0.1 * pxu, abs(dd)) * 0.45);
        for (int i = 0; i < 6; i++) {
            if (i >= nc) break;
            int o = 16 + 8 * i; float x0 = u[o], x1 = u[o + 1], z0 = u[o + 2], z1 = u[o + 3], avg = u[o + 4], l2a = u[o + 6], l2b = u[o + 7];
            float dim = 1.0 - 0.5 * hovS * ((hov >= 0 && hov != i) ? 1.0 : 0.0);
            float hv = (hov == i) ? hovS : 0.0;
            float cd = min(min(P.x - (x0 - 0.012), (x1 + 0.012) - P.x), min(P.z - (z0 - 0.034), (l2b + 0.014) - P.z));
            if (cd > -2.0 * pxu) {
                float3 rc = tierCol(avg, dark);
                float3 pc = mix(dieC, rc, 0.07 + 0.10 * avg + 0.20 * hv);
                base = mix(base, pc, smoothstep(-0.5 * pxu, 0.5 * pxu, cd) * 0.95 * dim);
                float ln = smoothstep(1.3 * pxu, 0.1 * pxu, abs(cd));
                base = mix(base, mix(hi, float3(1.0), 0.3 * hv), ln * (0.40 + 0.45 * hv) * dim);
                // the L2 slab: fine vertical hatching like SRAM banks
                float l2d = min(min(P.x - x0, x1 - P.x), min(P.z - l2a, l2b - P.z));
                if (l2d > 0.0) {
                    float hatch = smoothstep(0.7 * pxu, 0.1 * pxu, abs(fract(P.x / 0.018) - 0.5) * 0.018 - 0.0055) * 0.5;
                    base = mix(base, rc, (0.06 + 0.04 * avg) * dim);
                    base += hi * hatch * 0.05 * dim;
                    base = mix(base, hi, smoothstep(1.2 * pxu, 0.1 * pxu, l2d) * 0.25 * dim);
                }
            }
        }
        // the footprint of every core: a recessed pad (the cell itself stands on it)
        for (int k = 0; k < 32; k++) {
            if (k >= nk) break;
            float cx = u[64 + 4 * k], cz = u[65 + 4 * k], load = u[66 + 4 * k]; int cl = int(u[67 + 4 * k]);
            float2 q = abs(P.xz - float2(cx, cz));
            float pd = min(CHH + 0.005 - q.x, CHZ + 0.005 - q.y);
            if (pd > -2.0 * pxu) {
                float dim = 1.0 - 0.5 * hovS * ((hov >= 0 && hov != cl) ? 1.0 : 0.0);
                float3 rc = tierCol(load, dark);
                float3 pc = dark > 0.5 ? float3(0.015, 0.030, 0.085) : float3(0.68, 0.74, 0.92);
                base = mix(base, pc, smoothstep(-0.5 * pxu, 0.5 * pxu, pd) * dim);
                base = mix(base, rc, smoothstep(1.2 * pxu, 0.1 * pxu, abs(pd)) * (0.25 + 0.5 * load) * dim);
            }
        }
        return float4(base, dark > 0.5 ? 0.95 : 0.96);
    }

    float4 cpuObjs(float3 ro, float3 rd, constant float *u) {
        float R = u[4], dark = u[6]; float pxu = 1.0 / R; int nc = int(u[13]), nk = int(u[14]); int hov = int(u[11]); float hovS = u[12]; int hcore = int(u[15]);
        float4 res = float4(0);
        float ta, tb; float3 n;
        if (boxHit(ro, rd, float3(0, 0.5 * (SY0 + SY1), -0.01), float3(0.64, 0.5 * (SY1 - SY0), 0.33), ta, tb, n) && ta > 0.0) {
            float3 P = ro + rd * ta;
            if (n.y > 0.5) { float4 s = subTop(P, u); res = float4(s.rgb * s.a, s.a); }
            else {
                float v = saturate((P.y - SY0) / (SY1 - SY0));
                float3 sc = dark > 0.5 ? mix(float3(0.05, 0.08, 0.19), float3(0.22, 0.34, 0.66), v) : mix(float3(0.64, 0.69, 0.88), float3(0.84, 0.88, 0.98), v);
                sc += (dark > 0.5 ? float3(0.6, 0.78, 1.0) : float3(0.2, 0.2, 0.4)) * smoothstep(0.82, 1.0, v) * 0.4;
                res = float4(sc * 0.95, 0.95);
            }
        }
        // the cells: low glass blocks, filled to their load
        float bestT = 1e9; int bid = -1; float3 bn = float3(0), bc = float3(0), bh = float3(0);
        float qa, qb; float3 qn;
        if (boxHit(ro, rd, float3(0, 0.12, 0.03), float3(0.62, 0.08, 0.32), qa, qb, qn)) {
            for (int k = 0; k < 32; k++) {
                if (k >= nk) break;
                float load = u[66 + 4 * k]; float H = colH(load);
                float lift = (k == hcore) ? 0.014 * hovS : 0.0;
                float3 c = float3(u[64 + 4 * k], SY1 + lift + 0.5 * H, u[65 + 4 * k]); float3 h = float3(CHH, 0.5 * H, CHZ);
                if (boxHit(ro, rd, c, h, ta, tb, n) && ta > 0.0 && ta < bestT) { bestT = ta; bid = k; bn = n; bc = c; bh = h; }
            }
        }
        if (bid >= 0) {
            float3 P = ro + rd * bestT; float ed = edgeD(P, bc, bh, bn) / pxu;
            float rim = smoothstep(1.6, 0.2, ed);
            int k = bid; float load = u[66 + 4 * k]; int cl = int(u[67 + 4 * k]);
            float3 rc = tierCol(load, dark);
            float dim = 1.0 - 0.5 * hovS * ((hov >= 0 && hov != cl) ? 1.0 : 0.0);
            float lit = (k == hcore) ? hovS : 0.0;
            float3 c3; float a3;
            if (bn.y > 0.5) {
                // the top face is the gauge: filled from the near edge up to the load
                float v = saturate((bc.z + CHZ - P.z) / (2.0 * CHZ));
                float cov = smoothstep(load + 0.015, load - 0.015, v) * step(0.004, load);
                float3 empty = dark > 0.5 ? float3(0.045, 0.085, 0.20) : float3(0.82, 0.87, 0.97);
                float3 fill = dark > 0.5 ? rc * (0.50 + 0.12 * (1.0 - v / max(load, 0.05))) : mix(float3(1.0), rc, 0.62);
                c3 = mix(empty, fill, cov);
                float lv = smoothstep(2.2 * pxu, 0.2 * pxu, abs(v - load) * 2.0 * CHZ) * step(0.004, load);
                c3 = mix(c3, dark > 0.5 ? mix(rc, float3(1.0), 0.45) : rc * 0.9, lv * 0.85);
                c3 = mix(c3, dark > 0.5 ? mix(rc, float3(1.0), 0.5) : rc * 0.8, rim * (0.55 + 0.3 * lit));
                c3 += lit * 0.10;
                a3 = 0.96;
            } else {
                float v = saturate((P.y - SY1) / max(0.012, 2.0 * bh.y));
                c3 = rc * (0.25 + 0.55 * v) * (0.6 + 0.5 * load);
                c3 = mix(c3, float3(1.0), rim * 0.55);
                if (dark < 0.5) c3 = mix(c3, rc * 0.9, 0.5);
                a3 = 0.55 + 0.3 * v + 0.2 * rim;
            }
            c3 *= dim;
            res = over(float4(c3 * a3, a3), res);
        }
        return res;
    }

    fragment float4 h_fs(VO in [[stage_in]], constant float *u [[buffer(0)]], texture2d<float> atl [[texture(0)]], sampler sm [[sampler(0)]]) {
        float2 ctr = float2(u[2], u[3]); float R = u[4]; float dark = u[6];
        float2 s = in.pos.xy - ctr;
        float3 C = float3(0, CD * SE, CD * CE); float3 fwd = float3(0, -SE, -CE), up = float3(0, CE, -SE);
        float3 rd = normalize(fwd * (R * CD) + float3(s.x, 0, 0) - up * s.y);
        float3 ro = C;
        float4 ob = cpuObjs(ro, rd, u);
        float4 fl = float4(0);
        if (rd.y < -1e-4) {
            float t0 = -ro.y / rd.y; float3 P0 = ro + rd * t0; float r0 = length(P0.xz);
            float3 deep = dark > 0.5 ? float3(0.030, 0.045, 0.110) : float3(0.80, 0.83, 0.94);
            float3 mid = dark > 0.5 ? float3(0.060, 0.095, 0.200) : float3(0.88, 0.90, 0.98);
            float3 base = mix(deep, mid, smoothstep(1.2, 0.2, r0));
            // contact shadow / glow under the package
            float2 q = abs(P0.xz - float2(0, -0.01)) - float2(0.64, 0.33); float sd = max(0.0, length(max(q, 0.0)) + min(max(q.x, q.y), 0.0));
            base += (dark > 0.5 ? float3(0.10, 0.22, 0.55) * 0.22 * exp(-sd * 7.0) * (0.4 + u[8]) : float3(-0.25) * exp(-sd * 14.0));
            float a = smoothstep(1.7, 0.9, r0) * (dark > 0.5 ? 0.80 : 0.90) * smoothstep(30.0 * u[7], 62.0 * u[7], in.pos.y);   // the card's label row stays clear of the floor
            fl = float4(base * a, a);
        }
        float4 o = over(ob, fl);
        if (o.a <= 0.001) return float4(0);
        return float4(saturate(o.rgb), saturate(o.a));
    }
    """
}
