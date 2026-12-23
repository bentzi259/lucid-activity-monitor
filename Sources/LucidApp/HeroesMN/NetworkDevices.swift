import Foundation

/// The two devices of the Network scene (a MacBook-style laptop and a Wi-Fi 7 router) as small signed-distance models, ray-marched inside the scene shader.
/// Each device is bounded by an AABB, so pixels that miss it cost two multiplies. Silhouettes get analytic coverage (no aliased needles); materials are an
/// anisotropic brushed aluminium (laptop), matte plastic (router), baked AO from the SDF, a rim light and a small environment reflection.
/// World units match the platter (radius 1.5). Contact shadows on the platter come from the invisible footprint boxes (style 9) in `NetworkHeroMap.boxes`.
enum NetworkDevices {
    static let lidTilt = 0.314            // lid leans 18 degrees back from vertical: open 108 degrees
    static let msl = """
    constant float3 LH = float3(-0.82, 0.030, -0.082);          // hinge line of the laptop
    constant float3 LU = float3(0.0, \(cos(lidTilt)), \(-sin(lidTilt)));   // up along the lid
    constant float3 LN = float3(0.0, \(sin(lidTilt)), \(cos(lidTilt)));    // out of the screen
    constant float3 RC = float3(0.92, 0.03, -0.12);             // router body centre
    constant float3 LDIR = float3(-0.42, 0.74, 0.52);

    inline float sdRR(float2 p, float2 h, float r) { float2 d = abs(p) - (h - r); return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - r; }
    inline float slab(float d2, float z, float hz, float e) { float2 w = float2(d2 + e, abs(z) - hz + e); return length(max(w, 0.0)) + min(max(w.x, w.y), 0.0) - e; }
    inline float capsuleT(float3 p, float3 a, float3 b, float r1, float r2) { float3 pa = p - a, ba = b - a; float h = clamp(dot(pa, ba) / dot(ba, ba), 0.0, 1.0); return length(pa - ba * h) - mix(r1, r2, h); }

    float mapLaptop(float3 p, thread int &id) {
        float3 pb = p - float3(-0.82, 0.0135, 0.14);
        float dBase = slab(sdRR(pb.xz, float2(0.36, 0.225), 0.032), pb.y, 0.0135, 0.0095);
        float3 q = p - LH; float al = dot(q, LU), on = dot(q, LN);
        float dLid = slab(sdRR(float2(q.x, al - 0.234), float2(0.36, 0.234), 0.022), on + 0.004, 0.004, 0.0028);
        float dHinge = max(length(float2(p.y - 0.027, p.z + 0.080)) - 0.0062, abs(q.x) - 0.30);
        float d = dBase; id = 0;
        if (dLid < d) { d = dLid; id = 1; }
        if (dHinge < d) { d = dHinge; id = 2; }
        return d;
    }
    float3 antBase(int k) { float off = (float(k) - 1.5) * 0.14; return RC + float3(off * 1.35 - sign(off) * 0.0, 0.028, -0.085); }
    float3 antTip(int k) { float off = (float(k) - 1.5); float3 a = antBase(k); return a + normalize(float3(off * 0.045 + sign(off) * 0.02, 1.0, -0.12 + 0.03 * abs(off))) * 0.36; }
    float mapRouter(float3 p, thread int &id) {
        float3 pb = p - RC;
        float2 w = float2(0.27, 0.15) - 0.01 * smoothstep(0.0, 0.03, pb.y);
        float dBody = slab(sdRR(pb.xz, float2(0.27, 0.15), 0.055), pb.y, 0.030, 0.0155);
        float d = dBody; id = 3;
        for (int k = 0; k < 4; k++) {
            float3 a = antBase(k), b = antTip(k);
            float dA = capsuleT(p, a, b, 0.0105, 0.0052);
            float dS = length(p - a - float3(0, 0.002, 0)) - 0.0145;
            if (dA < d) { d = dA; id = 4 + k * 0; }
            if (dS < d) { d = dS; id = 5; }
        }
        return d;
    }
    inline float mapDev(int dev, float3 p, thread int &id) { return dev == 0 ? mapLaptop(p, id) : mapRouter(p, id); }
    float3 nrmDev(int dev, float3 p, float e) {
        int id; float2 k = float2(1, -1);
        return normalize(k.xyy * mapDev(dev, p + k.xyy * e, id) + k.yyx * mapDev(dev, p + k.yyx * e, id) + k.yxy * mapDev(dev, p + k.yxy * e, id) + k.xxx * mapDev(dev, p + k.xxx * e, id));
    }
    float aoDev(int dev, float3 p, float3 n) {
        int id; float occ = 0.0, sc = 1.0;
        for (int i = 1; i <= 4; i++) { float h = 0.010 * float(i); float d = mapDev(dev, p + n * h, id); occ += (h - d) * sc; sc *= 0.72; }
        return clamp(1.0 - 14.0 * occ, 0.15, 1.0);
    }
    float3 envC(float3 r, float dark) {
        float3 sky = dark > 0.5 ? float3(0.34, 0.44, 0.74) : float3(0.97, 0.98, 1.0);
        float3 hor = dark > 0.5 ? float3(0.09, 0.12, 0.24) : float3(0.78, 0.82, 0.92);
        float3 gnd = dark > 0.5 ? float3(0.02, 0.03, 0.08) : float3(0.50, 0.54, 0.68);
        float3 c = r.y > 0.0 ? mix(hor, sky, pow(r.y, 0.55)) : mix(hor, gnd, pow(-r.y, 0.5));
        float box = smoothstep(0.62, 0.0, length(r - normalize(LDIR)));                 // a soft box overhead on the left
        return c + (dark > 0.5 ? float3(0.55, 0.65, 0.95) : float3(0.5)) * box * 0.8;
    }
    float aniso(float3 n, float3 v, float3 L, float ax, float ay) {
        float3 T = normalize(float3(1, 0, 0) - n * n.x), B = cross(n, T), H = normalize(L + v);
        float nh = max(dot(n, H), 0.05); float hT = dot(H, T), hB = dot(H, B);
        return exp(-(hT * hT / (ax * ax) + hB * hB / (ay * ay)) / (nh * nh)) * max(dot(n, L), 0.0);
    }

    // what the screen shows: a wallpaper and a few windows (s in world units on the lid, centre 0)
    float3 screenCol(float2 s, float t, float dark, float aa) {
        float3 c0 = float3(0.035, 0.055, 0.20), c1 = float3(0.16, 0.36, 0.95);
        float3 col = mix(c0, c1, smoothstep(-0.22, 0.26, s.y + 0.35 * s.x));
        col += float3(0.55, 0.20, 0.80) * exp(-dot(s - float2(0.20, -0.12), s - float2(0.20, -0.12)) * 14.0) * 0.55;
        col += float3(0.15, 0.50, 0.9) * exp(-dot(s - float2(-0.28, 0.14), s - float2(-0.28, 0.14)) * 22.0) * 0.30;
        // window A: dark glass with text lines
        float2 pa = s - float2(-0.135, 0.015); float dA = sdRR(pa, float2(0.195, 0.125), 0.012);
        float3 wa = float3(0.07, 0.09, 0.17);
        float rowA = floor((pa.y + 0.10) / 0.0185); float inA = step(0.0, rowA) * step(rowA, 8.0);
        float lenA = 0.04 + 0.14 * fract(sin(rowA * 12.9) * 43758.5);
        float lineA = step(fract((pa.y + 0.10) / 0.0185), 0.40) * step(abs(pa.x + 0.178 - lenA * 0.5 - 0.0), lenA * 0.5) * inA * step(pa.y, 0.088);
        wa += float3(0.35, 0.55, 1.0) * lineA * (rowA == 3.0 ? 0.9 : 0.45);
        float tbA = smoothstep(aa, -aa, abs(pa.y - 0.1065) - 0.0185);
        wa = mix(wa, float3(0.13, 0.15, 0.26), tbA);
        float2 dots = pa - float2(-0.175, 0.1065);
        for (int k = 0; k < 3; k++) { float dd = length(dots - float2(float(k) * 0.0115, 0.0)) - 0.0034; wa = mix(wa, k == 0 ? float3(1.0, 0.38, 0.35) : (k == 1 ? float3(1.0, 0.78, 0.25) : float3(0.30, 0.85, 0.45)), smoothstep(aa, -aa, dd)); }
        col = mix(col, wa, smoothstep(aa, -aa, dA) * 0.93);
        // window B: a light window with a bar chart
        float2 pb = s - float2(0.16, -0.04); float dB = sdRR(pb, float2(0.155, 0.135), 0.012);
        float3 wb = float3(0.86, 0.89, 0.96);
        float tbB = smoothstep(aa, -aa, abs(pb.y - 0.1175) - 0.0175);
        wb = mix(wb, float3(0.74, 0.78, 0.90), tbB);
        for (int k = 0; k < 3; k++) { float dd = length(pb - float2(-0.13 + float(k) * 0.0115, 0.1175)) - 0.0034; wb = mix(wb, k == 0 ? float3(1.0, 0.38, 0.35) : (k == 1 ? float3(1.0, 0.78, 0.25) : float3(0.30, 0.85, 0.45)), smoothstep(aa, -aa, dd)); }
        float bi = floor((pb.x + 0.125) / 0.0225); float bh = 0.025 + 0.075 * fract(sin(bi * 7.7 + 1.0) * 913.1) + 0.012 * sin(t * 0.8 + bi);
        float inBar = step(0.0, bi) * step(bi, 10.0) * step(abs(fract((pb.x + 0.125) / 0.0225) - 0.5), 0.33) * step(pb.y, -0.085 + bh) * step(-0.085, pb.y);
        wb = mix(wb, mix(float3(0.20, 0.45, 0.98), float3(0.55, 0.35, 0.95), fract(bi * 0.37)), inBar);
        col = mix(col, wb, smoothstep(aa, -aa, dB));
        // window C: small terminal with a blinking cursor
        float2 pc = s - float2(-0.215, -0.115); float dC = sdRR(pc, float2(0.095, 0.052), 0.010);
        float3 wc = float3(0.02, 0.035, 0.06);
        float lc = step(fract((pc.y + 0.03) / 0.016), 0.45) * step(abs(pc.x + 0.02), 0.058 * fract(sin(floor((pc.y + 0.03) / 0.016) * 5.1) * 99.0)) * step(pc.y, 0.03) * step(-0.03, pc.y);
        wc += float3(0.25, 0.95, 0.65) * lc * 0.8;
        wc += float3(0.25, 0.95, 0.65) * smoothstep(aa, -aa, sdRR(pc - float2(-0.065, -0.040), float2(0.005, 0.0045), 0.0006)) * step(0.5, fract(t * 1.2));
        col = mix(col, wc, smoothstep(aa, -aa, dC) * 0.96);
        // menu bar and dock
        float mb = smoothstep(aa, -aa, s.y - (0.2245 - 0.0155));
        col = mix(col, float3(0.02, 0.03, 0.08), mb * 0.62);
        float pillM = step(fract((s.x + 0.346) / 0.034), 0.55) * step(s.x + 0.346, 0.16) * step(0.2245 - 0.0105, s.y + 0.0) * step(s.y, 0.2245 - 0.005);
        col += float3(0.6, 0.7, 1.0) * pillM * mb * 0.35;
        float dd = sdRR(s - float2(0.0, -0.196), float2(0.10, 0.0165), 0.0105);
        col = mix(col, float3(0.85, 0.9, 1.0), smoothstep(aa, -aa, dd) * 0.22);
        float ic = floor((s.x + 0.085) / 0.0215); float inI = step(0.0, ic) * step(ic, 7.0) * step(abs(fract((s.x + 0.085) / 0.0215) - 0.5), 0.30) * step(abs(s.y + 0.196), 0.0085);
        float3 icc = 0.5 + 0.5 * cos(6.2831 * (ic * 0.137 + float3(0.0, 0.33, 0.67)));
        col = mix(col, icc * 0.95 + 0.1, inI * 0.9);
        return col * 1.0;
    }

    float4 shadeDev(constant float *u, int dev, int id, float3 p, float3 rd, float dark, float R, float t, float tpx) {
        float3 n = nrmDev(dev, p, max(0.0012, 1.2 * tpx)); float3 v = -rd; float3 L = normalize(LDIR);
        float ao = aoDev(dev, p, n);
        float3 r = reflect(rd, n);
        float nv = max(dot(n, v), 0.0);
        float fres = pow(1.0 - nv, 4.0);
        float diff = max(dot(n, L), 0.0);
        float3 rimC = dark > 0.5 ? float3(0.35, 0.75, 1.0) : float3(0.25, 0.45, 0.95);
        float rim = pow(1.0 - nv, 2.6) * (0.35 + 0.65 * smoothstep(-0.3, 0.8, dot(n, normalize(float3(0.6, 0.5, 0.3)))));
        float3 col = float3(0);
        float aa = tpx;
        float wifiK = u[42], wiredK = u[43], act = min(1.0, u[46] + u[47]); float lk = max(wifiK, wiredK);
        if (dev == 0) {
            float3 alb = dark > 0.5 ? float3(0.56, 0.57, 0.61) : float3(0.80, 0.81, 0.84);
            float3 q = p - LH; float al = dot(q, LU), on = dot(q, LN);
            col = alb * (0.16 + 0.50 * diff) * ao + alb * envC(r, dark) * (0.50 + 0.6 * fres) * ao;
            float asp = aniso(n, v, L, 0.62, 0.10) * 0.55 + aniso(n, v, normalize(float3(0.3, 0.9, 0.2)), 0.5, 0.12) * 0.25;
            col += (dark > 0.5 ? float3(0.75, 0.85, 1.0) : float3(1.0)) * asp * 0.55;
            // brushed grain
            float grain = 0.5 + 0.5 * sin(p.z * 900.0 + sin(p.x * 70.0) * 2.0);
            col *= 0.97 + 0.03 * grain;
            bool onLidFront = id == 1 && dot(n, LN) > 0.7 && on > -0.002;
            if (id == 2) col = float3(0.025, 0.027, 0.032) * ao + envC(r, dark) * 0.05;
            if (onLidFront) {
                float2 sl = float2(q.x, al - 0.234);
                float sd = sdRR(sl, float2(0.346, 0.2245), 0.008);
                float inside = smoothstep(aa, -aa, sd);
                float3 bez = float3(0.010, 0.011, 0.014) + envC(r, dark) * 0.035;
                float3 sc = screenCol(sl, t, dark, max(aa, 0.0008));
                // notch with camera
                float nd = sdRR(sl - float2(0.0, 0.2245 - 0.0105), float2(0.040, 0.0125), 0.0075);
                float notch = smoothstep(aa, -aa, nd) * step(sl.y, 0.2245 + 0.01);
                sc = mix(sc, float3(0.004, 0.005, 0.008), notch);
                float lens = smoothstep(aa, -aa, length(sl - float2(0.0, 0.2245 - 0.0075)) - 0.0032);
                sc += float3(0.05, 0.12, 0.28) * lens * notch;
                float3 scr = sc * (0.95 + 0.30 * smoothstep(-0.2, 0.2, sl.y)) + (dark > 0.5 ? float3(0.0) : float3(0.0));
                // soft diagonal sheen on the glass
                scr += float3(0.8, 0.9, 1.0) * smoothstep(0.05, 0.0, abs(sl.x * 0.7 + sl.y + 0.05 - 0.10 * sin(t * 0.15))) * 0.045;
                col = mix(bez, scr, inside);
                col += rimC * smoothstep(0.012, 0.0, -sd) * (1.0 - inside) * 0.0;
            }
            // keyboard deck: a black key well with key caps, speaker grills and a large trackpad
            if (id == 0 && n.y > 0.8 && p.y > 0.0235) {
                float2 g = float2(p.x + 0.82, p.z);
                float kbd = sdRR(g - float2(0.0, 0.031), float2(0.332, 0.092), 0.006);
                float well = smoothstep(aa, -aa, kbd);
                float3 wcol = float3(0.012, 0.013, 0.017) + envC(r, dark) * 0.02;
                float rows = 6.0; float rh = 0.1840 / rows, cw = 0.664 / 15.0;
                float2 kq = (g - float2(-0.332, -0.061)); float row = floor(kq.y / rh);
                float colI = floor(kq.x / cw);
                float2 kc = float2((colI + 0.5) * cw, (row + 0.5) * rh);
                float2 kd = kq - kc; float2 kh = float2(cw * 0.5 - 0.0032, rh * 0.5 - 0.0032);
                if (row > 4.5 && abs(g.x + 0.82) < 0.176) { kd = float2(g.x + 0.82, kq.y - (row + 0.5) * rh); kh = float2(0.165, rh * 0.5 - 0.0032); }
                if (row < 0.5) kh.y = rh * 0.5 - 0.0042;
                float kk = sdRR(kd, kh, 0.0042);
                float cap = smoothstep(aa * 0.8, -aa * 0.8, kk) * step(0.0, row) * step(row, rows - 0.5) * step(0.0, colI) * step(colI, 14.5) * well;
                float3 ccol = float3(0.032, 0.034, 0.042) + float3(0.06, 0.07, 0.09) * smoothstep(0.0035, 0.0, abs(kk + 0.002)) * 0.9 + float3(0.22, 0.30, 0.45) * smoothstep(-0.003, 0.0, -kk) * 0.0;
                ccol += float3(0.30, 0.55, 1.0) * smoothstep(0.0022, 0.0, length(kd - float2(0.0, 0.0010))) * 0.28 * (row > 4.5 ? 0.0 : 1.0);       // legend pips
                ccol += envC(r, dark) * 0.045;
                float3 deck = mix(wcol, ccol, cap);
                col = mix(col, deck, well);
                // speaker grills
                float sg = step(0.335, abs(g.x)) * step(abs(g.x), 0.352) * step(abs(g.y - 0.02), 0.085);
                float sd2 = step(fract(g.y / 0.0075), 0.45);
                col = mix(col, col * 0.35, sg * sd2 * 0.8);
                // trackpad
                float tp = sdRR(g - float2(0.0, 0.2525), float2(0.122, 0.0775), 0.010);
                float tpi = smoothstep(aa, -aa, tp);
                float3 tcol = alb * 0.55 * (0.3 + 0.5 * diff) + envC(r, dark) * 0.16 + float3(0.1) * aniso(n, v, L, 0.8, 0.5) * 0.3;
                col = mix(col, tcol * ao, tpi * 0.72);
                col *= 1.0 - smoothstep(0.0035, 0.0, abs(tp)) * 0.55 * (1.0 - tpi * 0.0);
                // the screen lights the deck a little
                col += float3(0.10, 0.22, 0.50) * smoothstep(0.34, 0.0, p.z + 0.08) * 0.20 * (dark > 0.5 ? 1.0 : 0.4) * step(0.0, g.y + 0.08) * (1.0 - tpi);
            }
            col += rimC * rim * (dark > 0.5 ? 0.45 : 0.18) * (id == 2 ? 0.2 : 1.0);
        } else {
            float3 pb = p - RC;
            float3 alb = dark > 0.5 ? float3(0.52, 0.54, 0.60) : float3(0.90, 0.91, 0.94);
            if (id == 4 || id == 5) alb = dark > 0.5 ? float3(0.10, 0.11, 0.14) : float3(0.16, 0.17, 0.20);
            col = alb * (0.20 + 0.52 * diff) * ao + alb * envC(r, dark) * (0.20 + 0.45 * fres) * ao;
            col += (dark > 0.5 ? float3(0.6, 0.7, 1.0) : float3(1.0)) * pow(max(dot(r, L), 0.0), 18.0) * 0.12;
            if (id == 3) {
                float top = smoothstep(0.75, 0.9, n.y);
                // vents: rows of small rounded slots on the top
                float2 vg = pb.xz - float2(0.0, -0.065);
                float vm = smoothstep(aa, -aa, sdRR(vg, float2(0.185, 0.06), 0.012));
                float2 cell = float2(0.026, 0.0175); float2 cf = (vg + float2(0.185, 0.06)) / cell; float2 fi = fract(cf) - 0.5;
                float sl = smoothstep(aa / cell.x * 1.5, -aa / cell.x * 1.5, sdRR(fi * cell, float2(0.0095, 0.0036), 0.0034));
                float vok = step(0.0, cf.x) * step(cf.x, 14.0) * step(0.0, cf.y) * step(cf.y, 6.9);
                col = mix(col, col * 0.18, vm * sl * vok * top);
                // a recessed logo-free ring at the front of the top
                float ring = abs(length((pb.xz - float2(-0.17, 0.06)) * float2(1.0, 1.0)) - 0.020);
                col = mix(col, col * 0.45, smoothstep(aa, -aa, ring - 0.0022) * 0.0);
                // front face: status LEDs and ethernet ports
                if (n.z > 0.85) {
                    float fy = pb.y - 0.002;
                    for (int k = 0; k < 5; k++) {
                        float lx = pb.x + 0.215 - float(k) * 0.040;
                        float lit;
                        if (k == 0) lit = 1.0;                                                       // power
                        else if (k == 1 || k == 2) lit = wifiK * (k == 1 ? 1.0 : 0.85) + 0.12;       // 2.4 / 5 GHz
                        else if (k == 3) lit = lk > 0.1 ? 1.0 : 0.15;                                // internet
                        else lit = lk * step(fract(sin(floor(t * 9.0 + float(k) * 3.3) * 91.7) * 43758.5), 0.22 + 0.7 * act) + 0.06;   // activity blinks with traffic
                        float3 lc = k == 0 ? float3(0.95, 0.97, 1.0) : (k == 3 ? float3(0.30, 1.0, 0.55) : (k == 4 ? float3(0.40, 0.90, 1.0) : float3(0.35, 0.60, 1.0)));
                        float d = length(float2(pb.x + 0.215 - float(k) * 0.040 - 0.215 + 0.215 - 0.0, fy - 0.0) * 1.0) ;
                        d = length(float2(lx, fy));
                        float dot_ = smoothstep(aa, -aa, d - 0.0052);
                        col = mix(col * 0.6, lc * (0.25 + 1.1 * lit), dot_);
                        col += lc * smoothstep(0.022, 0.0, d) * lit * 0.55;
                    }
                    // ports
                    for (int k = 0; k < 4; k++) {
                        float2 pq = float2(pb.x - (0.04 + 0.055 * float(k) + 0.0), fy - 0.0);
                        float dp = sdRR(pq, float2(0.0215, 0.0125), 0.003);
                        float inside = smoothstep(aa, -aa, dp + 0.0025);
                        float3 pc = float3(0.015, 0.016, 0.02) + float3(0.5, 0.52, 0.56) * smoothstep(0.0013, 0.0, abs(dp + 0.0045)) * 0.5;
                        float pins = step(0.5, fract(pq.x / 0.0042)) * step(abs(pq.y + 0.004), 0.003) * step(abs(pq.x), 0.015);
                        pc += float3(0.7, 0.6, 0.3) * pins * 0.5;
                        col = mix(col, pc, inside);
                        col = mix(col, col * 0.4, smoothstep(0.006, 0.0, abs(dp)) * (1.0 - inside) * 0.5);
                        // link lights above the port
                        float lkk = (k == 1) ? wiredK : 0.0;
                        float blink = step(fract(sin(floor(t * 9.0 + float(k)) * 12.7) * 4375.5), 0.3 + 0.6 * act);
                        float d1 = length(pq - float2(-0.0095, 0.0195)), d2 = length(pq - float2(0.0095, 0.0195));
                        float3 gC = float3(0.3, 1.0, 0.5), aC = float3(1.0, 0.7, 0.2);
                        col = mix(col, gC * (0.2 + 1.1 * lkk), smoothstep(aa, -aa, d1 - 0.0028));
                        col = mix(col, aC * (0.15 + 1.0 * lkk * blink), smoothstep(aa, -aa, d2 - 0.0028));
                        col += gC * smoothstep(0.014, 0.0, d1) * lkk * 0.45 + aC * smoothstep(0.014, 0.0, d2) * lkk * blink * 0.35;
                    }
                }
            }
            if (id == 4 || id == 5) {
                // antenna tips glow with the Wi-Fi link
                float3 tip = antTip(int(clamp(round((p.x - RC.x) / 0.203 + 1.5), 0.0, 3.0)));
                float dt2 = length(p - tip);
                col += float3(0.35, 0.65, 1.0) * smoothstep(0.05, 0.0, dt2) * (0.10 + 0.7 * wifiK) * step(5.5, float(id) + 1.0 - 0.0) * 0.0;
                col += float3(0.35, 0.65, 1.0) * smoothstep(0.045, 0.0, dt2) * (0.12 + 0.7 * wifiK) * 0.6;
            }
            col += rimC * rim * (dark > 0.5 ? 0.40 : 0.14);
        }
        return float4(col, 1.0);
    }

    float4 deviceLayer(constant float *u, int dev, float3 ro, float3 rd, float dark, float R) {
        float3 bc = dev == 0 ? float3(-0.82, 0.25, 0.10) : float3(0.92, 0.19, -0.19);
        float3 bh = dev == 0 ? float3(0.40, 0.28, 0.36) : float3(0.34, 0.22, 0.22);
        float3 inv = 1.0 / (rd + float3(1e-7));
        float3 a = (bc - bh - ro) * inv, b = (bc + bh - ro) * inv, mn = min(a, b), mx = max(a, b);
        float t0 = max(max(mn.x, mn.y), mn.z), t1 = min(min(mx.x, mx.y), mx.z);
        if (t1 < max(t0, 0.0)) return float4(0);
        float t = max(t0, 0.0), kpx = 1.0 / (R * CD);
        float best = 1e3, tb = t; int id = 0, idb = 0; bool hit = false;
        for (int i = 0; i < 72; i++) {
            float3 p = ro + rd * t; float d = mapDev(dev, p, id); float tpx = t * kpx;
            if (d / tpx < best) { best = d / tpx; tb = t; idb = id; }
            if (d < 0.35 * tpx) { hit = true; tb = t; idb = id; break; }
            t += d * 0.85; if (t > t1) break;
        }
        float cov = hit ? 1.0 : saturate(1.0 - (best - 0.35) / 0.9);
        if (cov <= 0.0) return float4(0);
        float3 p = ro + rd * tb; int idn; mapDev(dev, p, idn);
        float4 s = shadeDev(u, dev, idn, p, rd, dark, R, u[5], tb * kpx);
        float ghost = u[49] * 0.30;
        return float4(s.rgb * cov * (1.0 - 0.5 * ghost), cov * (1.0 - ghost));
    }
    """
}
