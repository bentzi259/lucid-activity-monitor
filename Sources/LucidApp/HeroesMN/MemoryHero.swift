import AppKit
import SwiftUI
import Darwin
import LucidCore
import LucidDesign

// MARK: - numbers (pure, unit-tested)

/// What the Memory hero draws, all from verified counters: the vm_statistics categories, hw.memsize, swap, the pressure level and the
/// paging counters' deltas (page-ins and -outs, compressions and decompressions; swap-ins and -outs).
struct MemoryHeroInput: Equatable {
    var total: UInt64 = 0, wired: UInt64 = 0, app: UInt64 = 0, compressed: UInt64 = 0, cached: UInt64 = 0, free: UInt64 = 0
    var swapUsedMiB = 0.0, swapTotalMiB = 0.0
    var pressure = 1
    var busRate = 0.0       // pages per second moved by paging and the compressor
    var swapRate = 0.0      // pages per second moved to or from swap
    var rated = false       // false until two samples exist: no pulses are claimed before there is a number
    var chip = ""
    var topApps: [MemoryTopApp] = []
    var used: UInt64 { app + wired + compressed }
    init() {}
    init(_ m: SystemMemory) { total = m.total; wired = m.wired; app = m.app; compressed = m.compressed; cached = m.cached; free = m.free; swapUsedMiB = m.swapUsedMiB; swapTotalMiB = m.swapTotalMiB; pressure = m.pressureLevel }
}
struct MemoryTopApp: Equatable, Identifiable { var id: String; var name: String; var bytes: UInt64; var path: String? }

enum MemCat: Int, CaseIterable {
    case wired, app, compressed, cached, free
    var title: String { ["Wired", "App memory", "Compressed", "Cached files", "Free"][rawValue] }
    var tip: String { [
        "Memory the system keeps in place: kernel, drivers, graphics buffers. It cannot be compressed or swapped.",
        "Memory held by apps and their helpers.",
        "Memory the compressor holds in packed form instead of swapping it to the SSD. Drawn as dense particles.",
        "Files macOS keeps in memory so they open fast, and purgeable data. It is given back the moment an app needs room.",
        "Memory that nothing uses. Drawn as clear headroom."][rawValue] }
}

struct VMCounters: Equatable { var pageins: UInt64, pageouts: UInt64, swapins: UInt64, swapouts: UInt64, compressions: UInt64, decompressions: UInt64 }

enum MemoryHeroMap {
    static let boardY: Float = 0.06, moduleH: Float = 0.40, moduleHalf = SIMD2<Float>(0.17, 0.13)
    static let modules: [SIMD2<Float>] = [[-0.88, -0.33], [-0.88, 0.33], [0.88, -0.33], [0.88, 0.33]]   // a schematic of unified memory, not a count of chips
    static let dieHalf = SIMD3<Float>(0.42, 0.05, 0.26)
    static let platter: Float = 1.45
    static let slabZ: Float = 0.93

    static func fractions(_ i: MemoryHeroInput) -> [Double] {
        guard i.total > 0 else { return [0, 0, 0, 0, 1] }
        let t = Double(i.total)
        var f = [Double(i.wired) / t, Double(i.app) / t, Double(i.compressed) / t, Double(i.cached) / t]
        let s = f.reduce(0, +)
        if s > 1 { f = f.map { $0 / s } }
        return f + [max(0, 1 - f.reduce(0, +))]
    }
    /// Paging counters between two samples, pages per second: the bus (page-ins/outs + compressions/decompressions) and swap.
    static func rates(_ a: VMCounters, _ b: VMCounters, dt: Double) -> (bus: Double, swap: Double)? {
        guard dt > 0.2, dt < 8, b.pageins >= a.pageins, b.pageouts >= a.pageouts, b.compressions >= a.compressions, b.decompressions >= a.decompressions, b.swapins >= a.swapins, b.swapouts >= a.swapouts else { return nil }
        let bus = Double((b.pageins - a.pageins) + (b.pageouts - a.pageouts) + (b.compressions - a.compressions) + (b.decompressions - a.decompressions))
        let sw = Double((b.swapins - a.swapins) + (b.swapouts - a.swapouts))
        return (bus / dt, sw / dt)
    }
    /// Pulse density 0...1: nothing at zero, log scale, full at `full` pages/s.
    static func density(_ pagesPerSec: Double, full: Double) -> Double { pagesPerSec < 1 ? 0 : min(1, log10(1 + pagesPerSec) / log10(1 + full)) }
    /// The floor ring: how much of the turn is lit, from the pressure level (1 normal, 2 warning, 4 critical).
    static func ring(_ pressure: Int) -> Double { pressure >= 4 ? 1 : (pressure >= 2 ? 0.67 : 0.34) }
    /// Half width of the SSD slab: sized by the swap in use (a ghost sliver when none).
    static func slabHalf(_ swapUsedMiB: Double) -> Float { swapUsedMiB < 1 ? 0.10 : 0.14 + 0.34 * Float(min(1, (swapUsedMiB / 16384).squareRoot())) }

    /// All boxes of the scene. `frac` are the eased fractions, `lift` the hover lift per category, `breath` a 0...1 slow glow.
    static func boxes(frac: [Double], lift: [Double], tints: [SIMD3<Float>], slab: Float, slabGlow: Float, act: Float, dark: Bool) -> [MNHeroBox] {
        var out: [MNHeroBox] = []
        let bh = boardY / 2
        out.append(MNHeroBox(c: [0, bh, 0], h: [1.2, bh, 0.52], rgb: [0.20, 0.34, 0.78], alpha: dark ? 0.70 : 0.62, glow: 0.05, style: 4))
        out.append(MNHeroBox(c: [0, boardY + dieHalf.y, 0], h: dieHalf, rgb: [0.35, 0.55, 1.0], alpha: 0.86, glow: 0.08 + act * 0.25, style: 1))
        let styles: [Float] = [0, 0, 2, 0, 3], alphas: [Float] = [0.74, 0.66, 0.78, 0.52, 0.10]
        for m in modules {
            var y = boardY
            for k in 0..<5 {
                var hgt = Float(frac[k]) * moduleH
                if k == 4 { hgt = max(0.004, moduleH - (y - boardY)) } else if frac[k] > 0 { hgt = max(0.012, hgt) } else { continue }
                let l = Float(lift[k]) * 0.07
                out.append(MNHeroBox(c: [m.x, y + hgt / 2 + l, m.y], h: [moduleHalf.x, hgt / 2, moduleHalf.y], rgb: tints[k], alpha: alphas[k],
                                   glow: k == 4 ? 0 : 0.10 + act * 0.18, kind: Float(k), style: styles[k]))
                y += hgt
            }
        }
        out.append(MNHeroBox(c: [0, 0.022, slabZ], h: [slab, 0.022, 0.11], rgb: [1.0, 0.30, 0.36], alpha: 0.55, glow: slabGlow, style: 8))
        return out
    }
    /// The category under a screen offset from the platter centre (points), nil when none.
    static func hit(_ boxes: [MNHeroBox], dx: Double, dy: Double, R: Double) -> Int? {
        let r = MNHeroCam.ray(dx: dx, dy: dy, R: R)
        var best: (Double, Int)?
        for b in boxes where b.kind >= 0 { if let t = MNHeroCam.hit(b, o: r.o, d: r.d), best == nil || t < best!.0 { best = (t, Int(b.kind)) } }
        return best?.1
    }
}

/// vm_statistics64 paging counters (one host call, microseconds).
enum VMReader {
    static func counters() -> VMCounters {
        var cnt = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        var vs = vm_statistics64_data_t()
        _ = withUnsafeMutablePointer(to: &vs) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(cnt)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &cnt) } }
        return VMCounters(pageins: vs.pageins, pageouts: vs.pageouts, swapins: vs.swapins, swapouts: vs.swapouts, compressions: vs.compressions, decompressions: vs.decompressions)
    }
    /// The chip name, from the one sysctl reader (LUCID_MACHINE answers there too).
    static let chip: String = MachineInfo.sysctl("machdep.cpu.brand_string") ?? ""
}

// MARK: - the view

@MainActor @Observable final class MNHeroHover { var index: Int? }

@MainActor
final class MemoryHeroView: MNHeroMetalView {
    var onHover: ((Int?) -> Void)?
    private(set) var hovered: Int?
    private var input = MemoryHeroInput()
    private var frac = [Double](repeating: 0, count: 5), tgt = [Double](repeating: 0, count: 5)
    private var lift = [Double](repeating: 0, count: 5), hovS = 0.0
    private var busD = 0.0, busT = 0.0, swapD = 0.0, swapT = 0.0, busPh = 0.0, swapPh = 0.0, ringCur = 0.34, slabCur: Float = 0.10
    private var tints = [SIMD3<Float>](repeating: .zero, count: 5)
    private var busRGB = SIMD3<Float>.zero, swapRGB = SIMD3<Float>(1, 0.3, 0.36), ringRGB = SIMD3<Float>.zero
    private let boardLabel = NSTextField(labelWithString: ""), slabLabel = NSTextField(labelWithString: "")

    override var shaderSource: String { MNHeroShaders.compose(scene: Self.scene) }
    override var particleVertices: Int { Self.np * 3 * 2 }
    override var uniformCount: Int { MNHeroCam.uniformCount }
    override var labelViews: [NSTextField] { [boardLabel, slabLabel] }

    override init() {
        super.init()
        for l in [boardLabel, slabLabel] { l.font = .monospacedSystemFont(ofSize: 11.5, weight: .semibold); l.alignment = .center; l.isBezeled = false; l.drawsBackground = false; addSubview(l) }
        startGPU()
    }
    required init?(coder: NSCoder) { fatalError() }

    private static let fake: (Double, Double)? = ProcessInfo.processInfo.environment["LUCID_MEM_FAKE"].flatMap { v in
        let p = v.split(separator: ",").compactMap { Double($0) }; return p.count == 2 ? (p[0], p[1]) : nil }   // pages/s bus, swap
    func set(_ i: MemoryHeroInput, animated: Bool = true) {
        guard i != input else { return }
        input = i
        tgt = MemoryHeroMap.fractions(i)
        let f = Self.fake
        busT = MemoryHeroMap.density(f?.0 ?? (i.rated ? i.busRate : 0), full: 20000); swapT = MemoryHeroMap.density(f?.1 ?? (i.rated ? i.swapRate : 0), full: 4000)
        if !animated { frac = tgt; busD = busT; swapD = swapT; ringCur = MemoryHeroMap.ring(i.pressure); slabCur = MemoryHeroMap.slabHalf(i.swapUsedMiB) }
        refreshTheme(); updateLabels()
        sampled(flow: busT > 0 || swapT > 0)
    }
    func setHovered(_ k: Int?) { guard k != hovered else { return }; hovered = k; wake(0.6) }
    override func pointerMoved(_ p: NSPoint?) {
        let k = p.flatMap { kind(at: $0) } ?? wow.pinned
        guard k != hovered else { return }
        hovered = k; wake(0.6); onHover?(k)
    }

    var R: CGFloat { wow.cam.radius(max(40, min(bounds.width * 0.42, bounds.height * (bounds.width < bounds.height * 1.8 ? 0.46 : 0.58)))) }
    var centre: CGPoint { wow.cam.centre(CGPoint(x: bounds.midX, y: bounds.height * 0.47), in: bounds.size) }
    func currentBoxes() -> [MNHeroBox] { MemoryHeroMap.boxes(frac: frac, lift: lift, tints: tints, slab: slabCur, slabGlow: Float(swapD) * 0.9 + (input.swapUsedMiB >= 1 ? 0.15 : 0), act: Float(busD), dark: dark) }
    func kind(at p: NSPoint) -> Int? { MemoryHeroMap.hit(currentBoxes(), dx: Double(p.x - centre.x), dy: Double(p.y - centre.y), R: Double(R)) }

    override func refreshTheme() {
        func rgb(_ c: NSColor) -> SIMD3<Float> { mnHeroRGB(c, in: self) }
        let cols: [NSColor] = [Tokens.wired, Tokens.memory, Tokens.compressed, Tokens.cached, .white]
        for i in 0..<5 { tints[i] = rgb(cols[i]) }
        if !dark { tints[4] = [0.25, 0.28, 0.55] }
        busRGB = dark ? [0.55, 0.85, 1.0] : [0.05, 0.40, 0.85]
        swapRGB = dark ? [1.0, 0.32, 0.38] : [0.85, 0.12, 0.22]
        let p = input.pressure
        ringRGB = p >= 4 ? rgb(Tokens.dynamic(dark: 0xFF6B6B, light: 0xB42318)) : p >= 2 ? rgb(Tokens.dynamic(dark: 0xE0AC4C, light: 0x8A5A00)) : rgb(Tokens.dynamic(dark: 0x47F499, light: 0x1F7A4D))
        let c = dark ? NSColor(white: 1, alpha: 0.62) : NSColor(white: 0, alpha: 0.55)
        boardLabel.setColor(c); slabLabel.setColor(dark ? NSColor(red: 1, green: 0.55, blue: 0.58, alpha: 0.85) : NSColor(red: 0.7, green: 0.1, blue: 0.2, alpha: 0.85))
    }
    private var labelsDirty = true
    private func updateLabels() {
        let tot = input.total > 0 ? mnHeroBytes(input.total) + " unified memory" : "Unified memory"
        labelsDirty = boardLabel.setAttributed(NSAttributedString(string: tot, attributes: [.font: boardLabel.font!, .foregroundColor: boardLabel.textColor ?? .white, .kern: 0.5])) || labelsDirty
        let sw = input.swapUsedMiB < 1 ? "" : "SSD swap " + Fmt.mib(input.swapUsedMiB)   // no swap: nothing to label (the legend says so)
        labelsDirty = slabLabel.setAttributed(NSAttributedString(string: sw, attributes: [.font: slabLabel.font!, .foregroundColor: slabLabel.textColor ?? .red, .kern: 0.5])) || labelsDirty
        needsLayout = true
    }
    override func layout() {
        super.layout()
        let c = centre, r = Double(R)
        func place(_ l: NSTextField, _ p: SIMD3<Double>) {
            l.fit(changed: labelsDirty); let o = MNHeroCam.project(p, R: r)
            l.setFrameOrigin(NSPoint(x: c.x + o.x - l.frame.width / 2, y: c.y + o.y - l.frame.height / 2))
        }
        boardLabel.isHidden = bounds.width < 800     // narrow: it would run over the traces
        place(boardLabel, [0, Double(MemoryHeroMap.boardY), 0.40])
        // swap label sits beside the slab, not below it: below, the platter's rim ring ran through the text
        slabLabel.fit(changed: labelsDirty)
        let so = MNHeroCam.project([Double(slabCur) + 0.06, 0.022, Double(MemoryHeroMap.slabZ)], R: r)
        slabLabel.frame = NSRect(x: c.x + so.x, y: c.y + so.y - slabLabel.frame.height / 2, width: slabLabel.frame.width + 12, height: slabLabel.frame.height + 4)
        slabLabel.wantsLayer = true; slabLabel.layer?.cornerRadius = 5
        let plate = slabLabel.stringValue.isEmpty ? nil : (effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.04, alpha: 0.72) : NSColor(white: 1, alpha: 0.78)).cgColor
        if slabLabel.layer?.backgroundColor != plate { slabLabel.layer?.backgroundColor = plate }
        labelsDirty = false
    }

    override func settleScene() {
        frac = tgt; busD = busT; swapD = swapT; ringCur = MemoryHeroMap.ring(input.pressure); slabCur = MemoryHeroMap.slabHalf(input.swapUsedMiB)
        hovS = hovered == nil ? 0 : 1; for i in 0..<5 { lift[i] = i == hovered ? 1 : 0 }
    }
    override var sceneAnimating: Bool {
        for i in 0..<5 where abs(frac[i] - tgt[i]) > 0.0008 || abs(lift[i] - (i == hovered ? 1 : 0)) > 0.004 { return true }
        return abs(hovS - (hovered == nil ? 0 : 1)) > 0.004 || abs(busD - busT) > 0.004 || abs(swapD - swapT) > 0.004 || abs(ringCur - MemoryHeroMap.ring(input.pressure)) > 0.003 || hovered != nil
    }
    override var sceneFlow: Bool { busD > 0.001 || swapD > 0.001 || busT > 0 || swapT > 0 }
    override var sceneParticles: Bool { busD > 0.003 || swapD > 0.003 }

    override func stepScene(dt: Double, ambient: Double) {
        let e = min(1, dt * 2.6), e2 = min(1, dt * 11)
        for i in 0..<5 { frac[i] += (tgt[i] - frac[i]) * e; if abs(frac[i] - tgt[i]) < 0.0004 { frac[i] = tgt[i] }
            lift[i] += ((i == hovered ? 1 : 0) - lift[i]) * e2; if abs(lift[i] - (i == hovered ? 1 : 0)) < 0.002 { lift[i] = i == hovered ? 1 : 0 } }
        hovS += ((hovered == nil ? 0 : 1) - hovS) * e2
        busD += (busT - busD) * e; swapD += (swapT - swapD) * e
        if abs(busD - busT) < 0.002 { busD = busT }; if abs(swapD - swapT) < 0.002 { swapD = swapT }
        let rt = MemoryHeroMap.ring(input.pressure); ringCur += (rt - ringCur) * min(1, dt * 2); slabCur += (MemoryHeroMap.slabHalf(input.swapUsedMiB) - slabCur) * Float(e)
        busPh += dt * (0.25 + 0.9 * busD) * ambient; swapPh += dt * (0.2 + 0.7 * swapD) * ambient
    }

    override func fillUniforms(_ u: inout [Float], width: Int, height: Int, scale s: Float) {
        let boxes = currentBoxes()
        MNHeroCam.header(&u, width: width, height: height, ctr: centre, R: R, scale: s, t: t, dark: dark, hov: hovered ?? -1, hovS: hovS, boxes: boxes)
        u[11] = Float(busPh.truncatingRemainder(dividingBy: 1000)); u[12] = Float(busD); u[13] = Float(swapPh.truncatingRemainder(dividingBy: 1000)); u[14] = Float(swapD); u[15] = Float(busD)
        u[16] = busRGB.x; u[17] = busRGB.y; u[18] = busRGB.z; u[19] = swapRGB.x; u[20] = swapRGB.y; u[21] = swapRGB.z
        u[36] = Float(ringCur); u[37] = ringRGB.x; u[38] = ringRGB.y; u[39] = ringRGB.z; u[50] = MemoryHeroMap.platter
        var n = 0
        for m in MemoryHeroMap.modules {
            let sx: Float = m.x < 0 ? 1 : -1       // towards the die
            for lane in [-0.07 as Float, 0, 0.07] {
                MNHeroCam.trace(&u, n, a: [m.x + sx * MemoryHeroMap.moduleHalf.x, MemoryHeroMap.boardY, m.y + lane], b: [-sx * MemoryHeroMap.dieHalf.x, MemoryHeroMap.boardY, m.y + lane], kind: 0, strength: 1); n += 1
            }
        }
        MNHeroCam.trace(&u, n, a: [-0.38, 0.004, 0.54], b: [-0.20, 0.004, 0.80], kind: 1, strength: 1); n += 1
        MNHeroCam.trace(&u, n, a: [0.38, 0.004, 0.54], b: [0.20, 0.004, 0.80], kind: 1, strength: 1); n += 1
        while n < MNHeroCam.maxTraces { MNHeroCam.trace(&u, n, a: .zero, b: .zero, kind: -9, strength: 0); n += 1 }
    }

    // MARK: shader

    static let np = 90
    static let scene = """
    constant int NP = \(np);
    // photons between the modules and the die (stream 0) and the red swap flow to the SSD slab (stream 1)
    vertex PV p_vs(uint vid [[vertex_id]], constant float *u [[buffer(0)]]) {
        uint stream = vid / uint(NP * 3); uint rest = vid % uint(NP * 3); uint pi = rest / 3; uint tl = rest % 3;
        float fi = float(pi) + 1.0 + 300.0 * float(stream);
        float h1 = h11(fi * 1.37), h2 = h11(fi * 2.71 + 9.3), h3 = h11(fi * 3.31 + 4.1), h4 = h11(fi * 5.17 + 1.3);
        float ph = stream == 0 ? u[11] : u[13]; float den = stream == 0 ? u[12] : u[14];
        float f = fract(h1 + ph) - float(tl) * 0.035;
        float alive = saturate((den - h2) * 12.0);
        float3 p;
        if (stream == 0) {
            int m = int(floor(h3 * 4.0)); int lane = int(floor(h4 * 3.0));
            float sx = (m < 2) ? -1.0 : 1.0; float mz = (m % 2 == 0) ? -0.33 : 0.33;
            float z = mz + (float(lane) - 1.0) * 0.07;
            bool toDie = h2 < 0.5 * den + 0.2;        // reads flow towards the die, the rest back to the modules
            float e = toDie ? f : 1.0 - f;
            float xa = sx * 0.71, xb = sx * 0.43;
            p = float3(mix(xa, xb, e), 0.075 + 0.015 * sin(f * 12.0), z);
        } else {
            float side = h3 < 0.5 ? -1.0 : 1.0;
            float3 a = float3(side * 0.38, 0.02, 0.54), b = float3(side * 0.20, 0.02, 0.80);
            p = mix(a, b, clamp(f, 0.0, 1.0)); p.y += 0.02 + 0.03 * sin(f * 9.0 + h4 * 6.0);
        }
        float fade = smoothstep(0.0, 0.14, f) * smoothstep(1.0, 0.8, f);
        float tail = tl == 0 ? 1.0 : (tl == 1 ? 0.55 : 0.28);
        float3 col = stream == 0 ? float3(u[16], u[17], u[18]) : float3(u[19], u[20], u[21]);
        float4 sp = sprite(u, p, col, alive * fade * tail * (0.65 + 0.35 * h1), (3.2 + 2.8 * h4) * (tl == 0 ? 1.0 : (tl == 1 ? 0.8 : 0.6)));
        PV o; o.pos = float4(sp.x, sp.y, 0, 1); o.col = float4(col, sp.z); o.sz = sp.w;
        if (alive <= 0.0 || f < 0.0) { o.pos = float4(2, 2, 2, 1); o.sz = 0; }
        return o;
    }
    // the die glows from beneath, a faint beam rises from the swap slab when it works
    float4 sceneFX(constant float *u, float3 ro, float3 rd, float dark, float R, float dpr, float4 base) {
        float3 c = base.rgb; float a = base.a;
        float3 dieC = float3(0, 0.12, 0);
        float3 sg = raySeg(ro, rd, dieC, dieC + float3(0, 0.001, 0));
        float k = exp(-pow(sg.x / 0.50, 2.0)) * (0.05 + 0.16 * u[15]) * (dark > 0.5 ? 1.0 : 0.4);
        c += float3(0.30, 0.55, 1.0) * k; a = max(a, k * 0.5);
        return float4(c, a);
    }
    """
}
