import Foundation

/// What is under the pointer.
public enum CosmosHit: Equatable, Sendable {
    case body(id: String)
    case moon(id: String)   // a process of the focused app (ProcessRecord.id)
}

/// Composite-pass values (bloom, grain, depth of field around the focused app).
public struct CosmosComposite: Equatable, Sendable {
    public var aspect: Float = 1.6, time: Float = 0, bloom: Float = 0.55, grain: Float = 0.022
    public var seed: Float = 0, focusAmt: Float = 0, focusX: Float = 0.5, focusY: Float = 0.5
    public var pressure: Float = 0, chroma: Float = 0.0042, exposure: Float = 1
    /// Storage ring: share of the disk in use (0...1) and its strength (0 = not drawn).
    public var storageUsed: Float = 0, storageAlpha: Float = 0, storageBusy: Float = 0
}

/// The simulation of the cosmos: critically damped springs towards the targets the real data sets, orbit angles,
/// the camera, pulses and ripples. No Metal here: it fills flat float arrays that the renderer uploads.
/// Layout of `uniforms` (floats) matches `struct S` in the shader source.
public final class CosmosScene {
    public static let slots = 12
    enum O { static let vp = 0, cam = 16, core = 20, view = 24, right = 28, up = 32, fwd = 36, foc = 40, b = 44, c = 92, o = 140, rip = 188, s0 = 204, s1 = 260, fan = 316, gpu = 320, count = 324 }
    public static let instStride = 12, instMax = 80, lineMax = 16 * 64 * 2 + 64
    static let trailSamples = 170, ringSegments = 200
    static let fov = 0.62

    final class Body {
        let id: String, name: String, slot: Int, color: (r: Double, g: Double, b: Double)
        var ang: Double
        var r = Spring(3), cpu = Spring(0), mb = Spring(0), alive = Spring(0), act = Spring(0), flash = Spring(0), press = Spring(0)
        var pressTarget = 0.0
        var want = false, initialised = false
        var cpuTarget: Double? = nil, mbTarget = 0.0, procCount = 0
        var procs: [CosmosProc] = []
        var x = 0.0, y = 0.0, z = 0.0, rate = 0.0
        init(id: String, name: String, slot: Int, color: (r: Double, g: Double, b: Double)) {
            self.id = id; self.name = name; self.slot = slot; self.color = color
            var h: UInt32 = 0
            for c in id.unicodeScalars { h = h &* 31 &+ c.value }
            ang = Double(h % 628) / 100
        }
    }
    final class Moon {
        let proc: CosmosProc
        var a = Spring(0), rank = Spring(0), mb = Spring(0), cpu = Spring(0)
        var ang: Double, inc: Double, x = 0.0, y = 0.0, z = 0.0, radius = 0.5
        var want = true, k = 0, initialised = false, mbMax = 1.0
        var latest: CosmosProc?
        init(_ p: CosmosProc) {
            proc = p
            let h = UInt64(UInt32(bitPattern: p.pid)) &* 2654435761 & 0xFFFF_FFFF
            ang = Double(h % 628) / 100
            inc = 0.2 + Double((UInt64(UInt32(bitPattern: p.pid)) &* 40503) % 100) / 100 * 0.55
        }
    }
    struct Spike { var from: Body?; var to: Body; var t0: Double; var d: Double }
    struct Ripple { var x: Double, z: Double, t0: Double, a: Double }

    // outputs
    public private(set) var uniforms = [Float](repeating: 0, count: O.count)
    public private(set) var instances = [Float](repeating: 0, count: instMax * instStride)
    public private(set) var instanceCount = 0
    public private(set) var lines = [Float](repeating: 0, count: lineMax * 4)
    public private(set) var lineCount = 0
    public private(set) var pulseLines = [Float](repeating: 0, count: 4 * 40 * 2 * 4)
    public private(set) var pulseLineCount = 0
    public private(set) var composite = CosmosComposite()
    /// Fabric brightness multiplier (dimmed while an app is focused).
    public private(set) var fabricGain: Float = 1

    // state
    public private(set) var input = CosmosInput()
    public private(set) var links: [CosmosLink] = []
    public private(set) var animT = 0.0
    public private(set) var fxT = 0.0
    var slotBodies = [Body?](repeating: nil, count: slots)
    var byID: [String: Body] = [:]
    var paletteNext = 0, paletteOf: [String: Int] = [:]
    /// Airflow: strength, flow rate (both eased) and the flow phase (advances with the ambient time, so Calm lets it rest).
    var sFan = Spring(0), sFanRate = Spring(0.35), sHeat = Spring(0), sGpu = Spring(0), sGpuRate = Spring(0.25)
    public private(set) var gpuPhase = 0.0
    public private(set) var fanPhase = 0.0
    var sUsed = Spring(0.5), sPress = Spring(0), sRh = Spring(0.8), sScale = Spring(1), sTotal = Spring(1)
    var core = (c: 1.0, b: 0.8, dm: 3.2, rh: 0.8)
    var ripples: [Ripple] = [], spikes: [Spike] = []
    var cam = (az: Spring(0.0), el: Spring(0.5), dist: Spring(9), tx: Spring(0), ty: Spring(-1.0), tz: Spring(0.3),
               px: Spring(0), py: Spring(0), sx: Spring(0), sy: Spring(0))
    /// How the camera frames the data: the idle distance, elevation and picture shift that fit the bounding box of all orbits
    /// into the panel (with room for labels), and the same for a focused app and its moons. Recomputed only when the panel size
    /// or the outermost orbit changes, never per frame.
    struct Fit { var dist = 9.0, el = 0.5, sx = 0.0, sy = 0.0, rOut = 0.0 }
    var fit = Fit()
    var fitKey: [Double] = []
    var focusFit = (dist: 4.5, sx: 0.3, sy: 0.0)
    /// Width in points the host keeps free at the right while an app is focused (its glass panel).
    public var focusInset = 328.0
    static let idleTarget = (x: 0.0, y: -1.0, z: 0.3)
    public private(set) var focusID: String?
    var focusBody: Body? { focusID.flatMap { byID[$0] } }
    var focusMix = Spring(0), hoverMix = Spring(0), moonMix = Spring(0)
    var hoverSlot = -1
    var hoverMoonID: String?
    var moons: [Moon] = [], moonByID: [String: Moon] = [:]
    var moonSample = -1, sampleNo = 0, primed = false
    var pointer = (x: 0.5, y: 0.5, inside: false)
    public private(set) var viewW = 800.0, viewH = 500.0
    var vp = [Float](repeating: 0, count: 16)
    var camPos = [0.0, 0.0, 0.0]
    public var pixelScale = 2.0

    public init() {}

    // MARK: input

    public func setViewport(width: Double, height: Double) { viewW = max(width, 1); viewH = max(height, 1) }

    func colour(for id: String, isApp: Bool) -> (r: Double, g: Double, b: Double) {
        if !isApp { return CosmosMapping.neutral }
        if let i = paletteOf[id] { return CosmosMapping.palette[i] }
        let i = paletteNext % CosmosMapping.palette.count
        paletteNext += 1; paletteOf[id] = i
        return CosmosMapping.palette[i]
    }

    func body(for a: CosmosApp) -> Body? {
        if let b = byID[a.id] { return b }
        var k = slotBodies.firstIndex { $0 == nil }
        if k == nil {
            var lo = -1, la = 9.0
            for (i, s) in slotBodies.enumerated() { if let s, !s.want, s.alive.x < la { la = s.alive.x; lo = i } }
            if lo < 0 { return nil }
            byID[slotBodies[lo]!.id] = nil; k = lo
        }
        let b = Body(id: a.id, name: a.name, slot: k!, color: colour(for: a.id, isApp: a.isApp))
        slotBodies[k!] = b; byID[a.id] = b
        return b
    }

    /// One new sample: sets the targets every spring moves to. Nothing is drawn or moved here.
    public func ingest(_ i: CosmosInput) {
        input = i
        sampleNo += 1
        links = CosmosMapping.links(i.apps)
        if !primed {   // the first sample: start at rest on it (nothing flies in from a default)
            primed = true
            sScale.snap(scaleTarget); sTotal.snap(Double(max(i.memTotal, 1))); sUsed.snap(usedTarget); sPress.snap(CosmosMapping.pressureHeat(i.pressureLevel))
            sRh.snap(0.62 + 0.38 * usedTarget + 0.12 * sPress.x)
        }
        for b in slotBodies { b?.want = false }
        let largest = Double(i.apps.first?.footprint ?? 1)
        for a in i.apps {
            guard let b = body(for: a) else { continue }
            b.want = true
            b.mbTarget = Double(a.footprint); b.cpuTarget = a.cpuCores; b.procCount = a.processCount; b.procs = a.procs
            if !b.initialised {
                b.initialised = true
                b.r.snap(CosmosMapping.orbitRadius(footprint: b.mbTarget, largest: largest)); b.mb.snap(b.mbTarget)
                b.cpu.snap(a.cpuCores ?? 0); b.act.snap(CosmosMapping.activity(cores: a.cpuCores ?? 0))
            }
        }
        if let f = focusID, byID[f] == nil || !(byID[f]!.want) { setFocus(nil) }
    }

    /// A CPU jump of an app (SampleDiffer pulse): the light runs along the filaments from the linked apps, or from the well, to it.
    public func spike(appID: String, jump jumpIn: Double? = nil) {
        guard let to = byID[appID], to.alive.x > 0.3 else { return }
        // the size of the jump: new CPU target minus what the spring still shows (the previous sample)
        let jump = jumpIn ?? ((to.cpuTarget ?? 0) - to.cpu.x)
        let partners = links.filter { $0.a == appID || $0.b == appID }
            .compactMap { l in byID[l.a == appID ? l.b : l.a] }.filter { $0.alive.x > 0.4 }.prefix(2)
        let d = CosmosMapping.spikeStrength(jump: jump)
        if partners.isEmpty { spikes.append(Spike(from: nil, to: to, t0: fxT, d: d)) }
        else { for p in partners { spikes.append(Spike(from: p, to: to, t0: fxT, d: d)) } }
        while spikes.count > 4 { spikes.removeFirst() }
    }

    public func setPointer(nx: Double, ny: Double, inside: Bool) { pointer = (nx, ny, inside) }

    public func setHover(_ h: CosmosHit?) {
        switch h {
        case .body(let id)?: hoverSlot = byID[id]?.slot ?? -1; hoverMoonID = nil
        case .moon(let id)?: hoverSlot = -1; hoverMoonID = id
        case nil: hoverSlot = -1; hoverMoonID = nil
        }
    }

    /// A press on an app (the pointer is down on it): it dips, flashes and sends a ripple into the fabric at once; `nil` lets go and it pops back.
    public func setPressed(_ h: CosmosHit?) {
        for b in slotBodies { if let b, b.pressTarget > 0 { b.pressTarget = 0; b.press.x = -0.9; b.press.v = 0 } }
        if case .body(let id)? = h, let b = byID[id] {
            b.pressTarget = 1; b.flash.x = max(b.flash.x, 0.85); b.flash.v = 0
            ripples.append(Ripple(x: b.x, z: b.z, t0: fxT, a: 0.3))
        }
    }

    public func setFocus(_ id: String?) {
        if let id, byID[id] != nil { focusID = id } else { focusID = nil }
        moons = []; moonByID = [:]; moonSample = -1
    }

    // MARK: queries (for the overlays)

    /// Focus fly progress (0 idle ... 1 focused) and the camera distance (bench and tests).
    public var debugFlight: (mix: Double, dist: Double) { (focusMix.x, cam.dist.x) }
    public var hoverID: String? { hoverSlot >= 0 ? slotBodies[hoverSlot]?.id : nil }

    public struct BodyInfo: Equatable, Sendable {
        public let id: String, name: String
        public let color: SIMD3<Double>
        public let cpuCores: Double?, footprint: UInt64, processCount: Int
        public let procs: [CosmosProc]
        public let isLive: Bool
    }
    public func info(_ id: String) -> BodyInfo? {
        guard let b = byID[id] else { return nil }
        return BodyInfo(id: b.id, name: b.name, color: SIMD3(b.color.r, b.color.g, b.color.b), cpuCores: b.cpuTarget,
                        footprint: UInt64(max(0, b.mbTarget)), processCount: b.procCount, procs: b.procs, isLive: b.want)
    }
    public var shownBodies: [BodyInfo] { slotBodies.compactMap { $0 }.filter { $0.want }.sorted { $0.mbTarget > $1.mbTarget }.compactMap { info($0.id) } }
    public func screenPosition(of id: String) -> (x: Double, y: Double)? {
        guard let b = byID[id] else { return nil }
        let p = Mat4.project(vp, b.x, b.y + bodyRadius(b) * 0.55, b.z, width: viewW, height: viewH)
        return (p.x, p.y)
    }
    public var bodyIDsWithPositions: [(id: String, x: Double, z: Double)] { slotBodies.compactMap { $0 }.map { ($0.id, $0.x, $0.z) } }

    // MARK: heights (the shader's twin)

    func height(_ x: Double, _ z: Double, skip: Int) -> Double {
        let r2 = x * x + z * z
        var h = -core.c / (r2 + 0.22).squareRoot() - core.b * exp(-r2 / 7)
        for i in 0..<Self.slots where i != skip {
            let dx = x - Double(uniforms[O.b + i * 4]), dz = z - Double(uniforms[O.b + i * 4 + 1])
            h -= Double(uniforms[O.b + i * 4 + 2]) / (dx * dx + dz * dz + 0.16).squareRoot()
        }
        if skip >= 0 { h -= Double(uniforms[O.b + skip * 4 + 2]) * 2.5 }
        let dm = core.dm
        if h < 0 { h = -dm * (1 - exp(h / dm)) }
        for i in 0..<4 {
            let age = Double(uniforms[O.rip + i * 4 + 2]); if age < 0 { continue }
            let xx = ((x - Double(uniforms[O.rip + i * 4])) * (x - Double(uniforms[O.rip + i * 4])) + (z - Double(uniforms[O.rip + i * 4 + 1])) * (z - Double(uniforms[O.rip + i * 4 + 1]))).squareRoot() - age * 1.7
            h += Double(uniforms[O.rip + i * 4 + 3]) * exp(-xx * xx * 3) * cos(xx * 7) * exp(-age * 0.55) * smooth01(age / 0.25)
        }
        return h
    }

    /// Panel scale: 1 at the 790 x 490 pt card, more on larger panels (sizes in points follow it).
    public var uScale: Double { clamp(min(viewW / 790, viewH / 490), 0.9, 1.6) }
    /// Screen size of the camera: points per world unit at distance 1.
    var pointsPerUnit: Double { (viewH / 2) / tan(Self.fov / 2) }
    /// Body radius in points: encoded from memory (cube root of its share of the largest), never below `minPx`.
    static let bodyMinPx = 11.0, bodySpanPx = 14.0, moonMinPx = 7.0, moonSpanPx = 8.0
    func bodyRadiusPx(footprint: Double) -> Double { (Self.bodyMinPx + Self.bodySpanPx * cbrt(clamp(footprint / max(sScale.x, 1), 0, 1))) * uScale }
    /// World radius that shows as that many points at the camera's resting distance (the sizes stay put in the world while the camera flies).
    func bodyRadius(_ b: Body) -> Double { bodyRadiusPx(footprint: b.mb.x) * fit.dist / pointsPerUnit }
    func moonWorldRadius(footprint: Double, largest: Double) -> Double {
        (Self.moonMinPx + Self.moonSpanPx * cbrt(clamp(footprint / max(largest, 1), 0, 1))) * uScale * focusFit.dist / pointsPerUnit
    }

    // MARK: step

    /// True while something the user did (pointer, focus, a pulse) is still moving: Full mode then draws at display rate.
    public var interactive: Bool {
        !spikes.isEmpty || !ripples.isEmpty || !focusMix.isSettled(at: focusID == nil ? 0 : 1, eps: 0.01)
            || !hoverMix.isSettled(at: hoverSlot >= 0 ? 1 : 0, eps: 0.01) || !moonMix.isSettled(at: focusID == nil ? 0 : 1, eps: 0.01)
            || !cam.sx.isSettled(at: focusID == nil ? fit.sx : focusFit.sx, eps: 0.004) || !pressSettled
    }
    var pressSettled: Bool { slotBodies.allSatisfy { b in b.map { $0.press.isSettled(at: $0.pressTarget, eps: 0.01) } ?? true } }
    /// All springs are at rest (Calm may stop drawing). Slow ambient drift of the camera does not count.
    public var settled: Bool {
        !interactive && slotBodies.allSatisfy { b in
            guard let b else { return true }
            return b.alive.isSettled(at: b.want ? 1 : 0, eps: 0.003) && b.r.isSettled(at: orbitTarget(b), eps: 0.004)
                && b.cpu.isSettled(at: b.cpuTarget ?? 0, eps: 0.004) && b.flash.isSettled(at: 0, eps: 0.01)
        } && sUsed.isSettled(at: usedTarget, eps: 0.002) && sFan.isSettled(at: CosmosMapping.fanStrength(input.cooling), eps: 0.003) && sHeat.isSettled(at: CosmosMapping.fanHeat(input.cooling), eps: 0.003) && sGpu.isSettled(at: CosmosMapping.gpuStrength(input.gpu), eps: 0.003)
            && cam.px.isSettled(at: pointer.inside ? pointer.x - 0.5 : 0, eps: 0.004) && cam.py.isSettled(at: pointer.inside ? pointer.y - 0.5 : 0, eps: 0.004)
    }
    var usedTarget: Double { CosmosMapping.usedFraction(input) ?? 0.5 }
    func orbitTarget(_ b: Body) -> Double { CosmosMapping.orbitRadius(footprint: b.mbTarget, largest: scaleTarget) }
    var scaleTarget: Double { Double(max(1, input.apps.first?.footprint ?? 1)) }

    /// Moves everything by `dt` seconds. `motion` (0...1) scales the ambient orbit/drift time (Calm fades it out).
    public func step(dt rawDt: Double, motion: Double = 1, speed: Double = 1, fx: Double = 1) {
        let raw = clamp(rawDt, 0.0005, 0.1)
        let dt = raw * speed          // data springs (Calm runs them faster so a change lands within about a second)
        let idt = raw                 // interaction springs (focus, hover, camera, press): same speed in every motion mode
        let dk = raw * motion         // ambient orbit and drift time
        fxT += raw * fx               // pulses and ripples
        animT += dk
        uniforms[O.cam + 3] = Float(animT)
        // memory well
        sd(&sUsed, usedTarget, 3, dt)
        let pt = CosmosMapping.pressureHeat(input.pressureLevel)
        sd(&sPress, pt, 2.2, dt)
        sd(&sScale, scaleTarget, 1.5, dt)
        sd(&sTotal, Double(max(input.memTotal, 1)), 3, dt)
        core.c = 0.65 + 0.75 * sUsed.x + 0.2 * sPress.x
        core.b = 0.45 + 1.0 * sUsed.x + 0.25 * sPress.x
        sd(&sRh, 0.62 + 0.38 * sUsed.x + 0.12 * sPress.x, 2.5, dt)
        core.rh = sRh.x
        sd(&sFan, CosmosMapping.fanStrength(input.cooling), 2.2, dt)
        sd(&sFanRate, CosmosMapping.fanFlowRate(input.cooling), 2.2, dt)
        sd(&sHeat, CosmosMapping.fanHeat(input.cooling), 1.6, dt)
        fanPhase = (fanPhase + dk * sFanRate.x).truncatingRemainder(dividingBy: 100_000)
        sd(&sGpu, CosmosMapping.gpuStrength(input.gpu), 2.2, dt)
        sd(&sGpuRate, CosmosMapping.gpuRate(input.gpu), 2.2, dt)
        gpuPhase = (gpuPhase + dk * sGpuRate.x).truncatingRemainder(dividingBy: 100_000)
        uniforms[O.gpu] = Float(clamp(sGpu.x, 0, 1)); uniforms[O.gpu + 1] = Float(gpuPhase)
        uniforms[O.fan] = Float(clamp(sFan.x, 0, 1)); uniforms[O.fan + 1] = Float(fanPhase); uniforms[O.fan + 2] = Float(clamp(sHeat.x, 0, 1)); uniforms[O.fan + 3] = 0
        uniforms[O.core] = Float(core.c); uniforms[O.core + 1] = Float(core.b); uniforms[O.core + 2] = Float(core.dm); uniforms[O.core + 3] = Float(sPress.x)
        uniforms[O.view] = Float(core.rh)

        // bodies
        for k in 0..<Self.slots {
            guard let b = slotBodies[k] else {
                for q in 0..<4 { uniforms[O.b + k * 4 + q] = 0; uniforms[O.c + k * 4 + q] = 0; uniforms[O.o + k * 4 + q] = 0 }
                continue
            }
            if b.want {
                sd(&b.mb, b.mbTarget, 5, dt); sd(&b.cpu, b.cpuTarget ?? 0, 5, dt)
                sd(&b.r, CosmosMapping.orbitRadius(footprint: b.mbTarget, largest: sScale.x), 3.2, dt)
                sd(&b.act, CosmosMapping.activity(cores: b.cpuTarget ?? 0), 4, dt)
            }
            sd(&b.flash, 0, 5, idt); sd(&b.press, b.pressTarget, b.pressTarget > 0 ? 40 : 16, idt)
            sd(&b.alive, b.want ? 1 : 0, 3.4, dt)
            if !b.want && b.alive.x < 0.01 {
                slotBodies[k] = nil; byID[b.id] = nil
                if focusID == b.id { setFocus(nil) }
                for q in 0..<4 { uniforms[O.b + k * 4 + q] = 0; uniforms[O.c + k * 4 + q] = 0; uniforms[O.o + k * 4 + q] = 0 }
                continue
            }
            let cpu = max(0, b.cpu.x), r = b.r.x
            let om = CosmosMapping.orbitRate(cores: cpu, radius: r); b.rate = om
            // the focused app nearly stands still so the camera can stay on it
            b.ang += om * dk * (focusID == b.id ? 1 - 0.94 * clamp(focusMix.x, 0, 1) : 1)
            b.x = cos(b.ang) * r; b.z = sin(b.ang) * r * 0.82
            let al = clamp(b.alive.x, 0, 1.2)
            let mass = CosmosMapping.bodyMass(footprint: b.mb.x, total: sTotal.x) * al
            uniforms[O.b + k * 4] = Float(b.x); uniforms[O.b + k * 4 + 1] = Float(b.z); uniforms[O.b + k * 4 + 2] = Float(mass); uniforms[O.b + k * 4 + 3] = Float(al)
            uniforms[O.c + k * 4] = Float(b.color.r); uniforms[O.c + k * 4 + 1] = Float(b.color.g); uniforms[O.c + k * 4 + 2] = Float(b.color.b)
            uniforms[O.c + k * 4 + 3] = Float(clamp(b.act.x + 0.8 * b.flash.x, 0, 1.6))
            uniforms[O.o + k * 4] = Float(b.ang); uniforms[O.o + k * 4 + 1] = Float(r); uniforms[O.o + k * 4 + 2] = Float(CosmosMapping.trailLength(rate: om))
        }

        // filaments between linked apps, then pulses and ripples
        for j in 0..<14 {
            for q in 0..<4 { uniforms[O.s0 + j * 4 + q] = 0; uniforms[O.s1 + j * 4 + q] = 0 }
            uniforms[O.s1 + j * 4 + 1] = -1
        }
        var sj = 0
        for l in links {
            guard let A = byID[l.a], let B = byID[l.b] else { continue }
            let al = min(clamp(A.alive.x, 0, 1), clamp(B.alive.x, 0, 1)); if al < 0.05 { continue }
            let str = clamp((A.cpu.x + B.cpu.x) * 0.55, 0.12, 1) * al
            let speed = 0.12 + 0.45 * str
            let ph = Double((l.a.count * 7 + l.b.count * 3) % 10) / 10
            uniforms[O.s0 + sj * 4] = Float(A.x); uniforms[O.s0 + sj * 4 + 1] = Float(A.z); uniforms[O.s0 + sj * 4 + 2] = Float(B.x); uniforms[O.s0 + sj * 4 + 3] = Float(B.z)
            uniforms[O.s1 + sj * 4] = Float(str); uniforms[O.s1 + sj * 4 + 1] = Float((animT * speed + ph).truncatingRemainder(dividingBy: 1)); uniforms[O.s1 + sj * 4 + 2] = 0
            sj += 1; if sj >= 10 { break }
        }
        sj = 10
        for k in stride(from: spikes.count - 1, through: 0, by: -1) {
            let s = spikes[k]
            if (fxT - s.t0) / Self.spikeSeconds >= 1 {
                ripples.append(Ripple(x: s.to.x, z: s.to.z, t0: fxT, a: 0.34 + 0.4 * s.d))
                s.to.flash.x = max(s.to.flash.x, 0.9 * s.d + 0.2); s.to.flash.v = 0
                spikes.remove(at: k)
            }
        }
        for s in spikes where sj < 14 {
            let e = smooth01((fxT - s.t0) / Self.spikeSeconds)
            let (fx, fz) = spikeSource(s)
            uniforms[O.s0 + sj * 4] = Float(fx); uniforms[O.s0 + sj * 4 + 1] = Float(fz); uniforms[O.s0 + sj * 4 + 2] = Float(s.to.x); uniforms[O.s0 + sj * 4 + 3] = Float(s.to.z)
            uniforms[O.s1 + sj * 4] = Float(s.d); uniforms[O.s1 + sj * 4 + 1] = Float(e); uniforms[O.s1 + sj * 4 + 2] = 1
            sj += 1
        }
        while ripples.count > 4 { ripples.removeFirst() }
        ripples.removeAll { fxT - $0.t0 > 6 }
        for k in 0..<4 {
            if k < ripples.count { let r = ripples[k]; uniforms[O.rip + k * 4] = Float(r.x); uniforms[O.rip + k * 4 + 1] = Float(r.z); uniforms[O.rip + k * 4 + 2] = Float(fxT - r.t0); uniforms[O.rip + k * 4 + 3] = Float(r.a) }
            else { uniforms[O.rip + k * 4 + 2] = -1; uniforms[O.rip + k * 4 + 3] = 0 }
        }
        for k in 0..<Self.slots { if let b = slotBodies[k] { b.y = height(b.x, b.z, skip: k) } }

        // focus and hover
        sd(&focusMix, focusID == nil ? 0 : 1, Self.flyOmega, idt); sd(&hoverMix, hoverSlot >= 0 ? 1 : 0, 26, idt); sd(&moonMix, focusID == nil ? 0 : 1, Self.flyOmega * 0.8, idt)
        let fb = focusBody
        uniforms[O.foc] = Float(fb?.slot ?? -1); uniforms[O.foc + 1] = Float(clamp(focusMix.x, 0, 1))
        uniforms[O.foc + 2] = Float(hoverSlot); uniforms[O.foc + 3] = Float(clamp(hoverMix.x, 0, 1) * (1 - clamp(focusMix.x, 0, 1)))
        if fb == nil && focusMix.x < 0.02 { uniforms[O.foc] = -1 }
        updateMoons(dt: dt, idt: idt, dk: dk)

        // camera
        updateFits()
        sd(&cam.sx, fb != nil ? focusFit.sx : fit.sx, Self.flyOmega, idt); sd(&cam.sy, fb != nil ? focusFit.sy : fit.sy, Self.flyOmega, idt)
        sd(&cam.px, pointer.inside ? pointer.x - 0.5 : 0, 7, idt); sd(&cam.py, pointer.inside ? pointer.y - 0.5 : 0, 7, idt)
        let drift = animT
        var taz: Double, tel: Double, tdist: Double
        var tx = Self.idleTarget.x, ty = Self.idleTarget.y, tz = Self.idleTarget.z
        if let fb {
            tx = fb.x; ty = fb.y; tz = fb.z; tdist = focusFit.dist
            taz = 0.05 + 0.5 * sin(drift * 0.09) * 0.3 + cam.px.x * 0.25; tel = 0.5 + 0.03 * sin(drift * 0.13) - cam.py.x * 0.1
        } else {
            tdist = fit.dist * (1 + 0.012 * sin(drift * 0.043)); taz = 0.1 * sin(drift * 0.071) + cam.px.x * 0.16
            tel = fit.el + 0.02 * sin(drift * 0.057 + 1) - cam.py.x * 0.06
        }
        // the camera flies like a macOS zoom: critically damped, about half a second
        let wt = Self.flyOmega
        sd(&cam.tx, tx, wt, idt); sd(&cam.ty, ty, wt, idt); sd(&cam.tz, tz, wt, idt); sd(&cam.dist, tdist, wt, idt)
        sd(&cam.az, taz, fb != nil ? 5 : 2.5, idt); sd(&cam.el, tel, fb != nil ? 6 : 3, idt)
        setCamera()
        buildInstances()
        buildLines()
        buildPulseLines()

        fabricGain = Float(1 - 0.55 * clamp(focusMix.x, 0, 1))
        composite.aspect = Float(viewW / viewH); composite.time = Float(animT)
        composite.bloom = Float(0.55 + 0.1 * sPress.x); composite.pressure = Float(sPress.x)
        composite.focusAmt = Float(clamp(focusMix.x, 0, 1))
        composite.storageUsed = Float(input.storage?.usedFraction ?? 0)
        composite.storageBusy = Float((input.storage?.busy ?? 0) / 100)
        composite.storageAlpha = input.storage == nil ? 0 : Float(1 - 0.7 * clamp(focusMix.x, 0, 1))
        if let fb {
            let p = Mat4.project(vp, fb.x, fb.y, fb.z, width: viewW, height: viewH)
            composite.focusX = Float(p.x / viewW); composite.focusY = Float(p.y / viewH)
        } else { composite.focusX = 0.5; composite.focusY = 0.5 }
    }

    /// Natural frequency of the focus fly (rad/s): a critically damped spring reaches 95% in about 4.7 / omega, so about 0.5 s.
    static let flyOmega = 9.0

    /// Spike travel time along the filaments, seconds (a little longer than the first web version so the pulse is easy to follow).
    static let spikeSeconds = 1.5

    func spikeSource(_ s: Spike) -> (Double, Double) {
        if let f = s.from { return (f.x, f.z) }
        let L = (s.to.x * s.to.x + s.to.z * s.to.z).squareRoot()
        let k = core.rh * 1.12 / max(L, 1e-6)
        return (s.to.x * k, s.to.z * k)
    }

    @inline(__always) func sd(_ s: inout Spring, _ t: Double, _ w: Double, _ dt: Double) { s.step(to: t, omega: w, dt: dt) }

    /// Runs the springs to rest without moving the orbits (Still mode, first frame, tests).
    public func settle(seconds: Double = 4) {
        let n = Int(seconds * 15)
        for _ in 0..<n { step(dt: 1.0 / 15, motion: 0) }
    }

    // MARK: moons

    func updateMoons(dt: Double, idt: Double, dk: Double) {
        guard let fb = focusBody else {
            for m in moons { m.a.x = 0 }
            if moonMix.x < 0.01 { moons = []; moonByID = [:] }
            return
        }
        if moonSample != sampleNo || moons.isEmpty {
            moonSample = sampleNo
            let procs = CosmosMapping.moons(CosmosApp(id: fb.id, name: fb.name, isApp: true, footprint: 0, cpuCores: nil, processCount: fb.procCount, cpuHistory: [], procs: fb.procs))
            for m in moons { m.want = false }
            for (k, p) in procs.enumerated() {
                var m = moonByID[p.id]
                if m == nil { m = Moon(p); moonByID[p.id] = m; moons.append(m!) }
                m!.want = true; m!.k = k
            }
            moons = moons.filter { m in
                if !m.want && m.a.x < 0.02 { moonByID[m.proc.id] = nil; return false }
                return true
            }
            // refresh the live numbers of the moons from the newest sample
            for m in moons { if let p = procs.first(where: { $0.id == m.proc.id }) { m.latest = p } }
        }
        let mbMax = max(1.0, moons.map { Double($0.latest?.footprint ?? $0.proc.footprint ?? 0) }.max() ?? 1)
        for m in moons {
            let p = m.latest ?? m.proc
            let mb = Double(p.footprint ?? 0), cpu = p.cpuCores ?? 0
            if !m.initialised { m.initialised = true; m.rank.snap(Double(m.k)); m.mb.snap(mb); m.cpu.snap(cpu) }
            sd(&m.mb, mb, 5, dt); sd(&m.cpu, cpu, 5, dt); sd(&m.rank, Double(m.k), 6, idt); sd(&m.a, m.want ? 1 : 0, 8, idt)
            m.mbMax = mbMax
            let om = 0.12 + 1.0 * sqrt(max(0, m.cpu.x)); m.ang += om * dk
            let R = moonRing(m.rank.x, fb)
            let ca = cos(m.ang) * R, sa = sin(m.ang) * R
            m.x = fb.x + ca; m.y = fb.y + sa * sin(m.inc) + 0.02; m.z = fb.z + sa * cos(m.inc); m.radius = R
        }
    }

    // MARK: camera

    /// Moon orbit radius of rank `k`: the rings start clear of the focused body and always fit the fitted view, however many moons.
    func moonRing(_ k: Double, _ fb: Body) -> Double {
        let r0 = bodyRadius(fb) * 1.35 + 0.30
        let n = Double(max(moons.count, 2))
        return r0 + min(0.15, 1.05 / (n - 1)) * k
    }
    func moonOuter(_ fb: Body) -> Double { moonRing(Double(max(moons.count, 2) - 1), fb) + 0.12 }

    /// Fits the camera to the data: the distance and picture shift that put the bounding box of all orbits (and the well) in the panel,
    /// leaving room for labels, the answer card and the chips; and the same for a focused app with its moon rings.
    func updateFits() {
        var rOut = 2.4
        for b in slotBodies { if let b, b.want { rOut = max(rOut, orbitTarget(b)) } }
        let key = [viewW, viewH, (rOut * 20).rounded(), focusInset, Double(moons.count), focusBody.map { bodyRadius($0) * 100 }.map { $0.rounded() } ?? 0]
        guard key != fitKey else { return }
        fitKey = key
        let u = uScale
        let W = viewW, H = viewH
        // idle: safe rectangle in points
        let sl = 36 * u + 14, sr = W - 36 * u - 64 * u, st = 30 * u + 8, sb = H - 74 * u
        let sw = max(40, sr - sl), sh = max(40, sb - st)
        var pts: [[Double]] = []
        for i in 0..<36 { let a = Double(i) / 36 * 2 * Double.pi; pts.append([cos(a) * rOut, -0.55, sin(a) * rOut * 0.82]) }
        pts += [[0, -1.7, 0], [1.1, -1.7, 0], [-1.1, -1.7, 0]]
        let tg = Self.idleTarget
        func extent(_ d: Double, el: Double, az: Double) -> (minX: Double, maxX: Double, minY: Double, maxY: Double) {
            let eye = [tg.x + d * cos(el) * sin(az), tg.y + d * sin(el), tg.z + d * cos(el) * cos(az)]
            let v = Mat4.lookAt(eye: eye, target: [tg.x, tg.y, tg.z])
            let m = Mat4.mul(Mat4.perspective(fov: Self.fov, aspect: W / H, near: 0.08, far: 220, sx: 0, sy: 0), v.m)
            var e = (minX: 1e9, maxX: -1e9, minY: 1e9, maxY: -1e9)
            for p in pts {
                let q = Mat4.project(m, p[0], p[1], p[2], width: W, height: H)
                e.minX = min(e.minX, q.x); e.maxX = max(e.maxX, q.x); e.minY = min(e.minY, q.y); e.maxY = max(e.maxY, q.y)
            }
            return e
        }
        func worst(_ d: Double, _ el: Double) -> (w: Double, h: Double) {
            var w = 0.0, h = 0.0
            for az in [-0.16, 0, 0.16] { let e = extent(d, el: el, az: az); w = max(w, e.maxX - e.minX); h = max(h, e.maxY - e.minY) }
            return (w, h)
        }
        func solve(_ el: Double, heightToo: Bool) -> Double {
            var lo = 2.5, hi = 60.0
            for _ in 0..<26 { let mid = (lo + hi) / 2; let e = worst(mid, el); if e.w <= sw && (!heightToo || e.h <= sh) { hi = mid } else { lo = mid } }
            return hi
        }
        // the highest camera (most of the fabric in view, the orbit ellipse as tall as it can be) that still lets the width set the zoom
        let dW = solve(0.5, heightToo: false)
        var el = 0.5, hi = dW
        for cand in stride(from: 0.82, through: 0.5, by: -0.04) {
            let d = solve(cand, heightToo: true)
            if d <= dW * 1.015 { el = cand; hi = d; break }
            if cand <= 0.5 + 1e-9 { el = 0.5; hi = solve(0.5, heightToo: true) }
        }
        let e = extent(hi, el: el, az: 0)
        let cx = (e.minX + e.maxX) / 2, cy = (e.minY + e.maxY) / 2
        fit = Fit(dist: hi, el: el, sx: -((sl + sr) / 2 - cx) / (W / 2), sy: ((st + sb) / 2 - cy) / (H / 2), rOut: rOut)

        // focus: the moon system (a sphere) in the area left of the glass panel
        let fl = 18.0, fr = W - focusInset, ft = 14.0 * u + 10, fb = H - 70 * u
        let fw = max(60, fr - fl), fh = max(60, fb - ft)
        let radius: Double
        if let f = focusBody { radius = moonOuter(f) } else { radius = 1.5 }
        let d = radius * pointsPerUnit / (0.5 * min(fw, fh * 1.25))
        focusFit = (dist: max(2.2, d), sx: (W / 2 - (fl + fr) / 2) / (W / 2), sy: ((ft + fb) / 2 - H / 2) / (H / 2))
    }

    func setCamera() {
        let asp = viewW / viewH
        let el = cam.el.x, az = cam.az.x, d = cam.dist.x
        camPos = [cam.tx.x + d * cos(el) * sin(az), cam.ty.x + d * sin(el), cam.tz.x + d * cos(el) * cos(az)]
        let v = Mat4.lookAt(eye: camPos, target: [cam.tx.x, cam.ty.x, cam.tz.x])
        vp = Mat4.mul(Mat4.perspective(fov: Self.fov, aspect: asp, near: 0.08, far: 220, sx: cam.sx.x, sy: cam.sy.x), v.m)
        for i in 0..<16 { uniforms[O.vp + i] = vp[i] }
        uniforms[O.cam] = Float(camPos[0]); uniforms[O.cam + 1] = Float(camPos[1]); uniforms[O.cam + 2] = Float(camPos[2])
        let ty = tan(Self.fov / 2), tx = ty * asp
        for i in 0..<3 { uniforms[O.right + i] = v.right[i]; uniforms[O.up + i] = v.up[i]; uniforms[O.fwd + i] = v.fwd[i] }
        uniforms[O.right + 3] = Float(tx); uniforms[O.fwd + 3] = Float(ty)
        let pxH = viewH * pixelScale
        uniforms[O.view + 1] = Float(pixelScale); uniforms[O.view + 2] = Float((pxH / 2) / ty); uniforms[O.view + 3] = 500
    }

    // MARK: instances

    func buildInstances() {
        var n = 0
        func push(_ x: Double, _ y: Double, _ z: Double, _ r: Double, _ c: (Double, Double, Double), _ emit: Double, _ dim: Double) {
            guard n < Self.instMax else { return }
            let o = n * Self.instStride
            instances[o] = Float(x); instances[o + 1] = Float(y); instances[o + 2] = Float(z); instances[o + 3] = Float(r)
            instances[o + 4] = Float(c.0); instances[o + 5] = Float(c.1); instances[o + 6] = Float(c.2); instances[o + 7] = Float(emit); instances[o + 8] = Float(dim)
            n += 1
        }
        let fslot = Double(uniforms[O.foc]), fmix = Double(uniforms[O.foc + 1]), hslot = Double(uniforms[O.foc + 2]), hmix = Double(uniforms[O.foc + 3])
        for k in 0..<Self.slots {
            guard let b = slotBodies[k] else { continue }
            let al = clamp(b.alive.x, 0, 1); if al < 0.01 { continue }
            let dim = fslot >= 0 ? mix(1, Double(k) == fslot ? 1 : 0.16, fmix) : 1
            let hv = hslot >= 0 ? mix(1, Double(k) == hslot ? 1 : 0.5, hmix) : 1
            let r = bodyRadius(b) * (0.4 + 0.6 * al) * (k == hoverSlot ? 1.12 : 1) * (focusID == b.id ? 1 + 0.25 * clamp(focusMix.x, 0, 1) : 1) * (1 - 0.13 * b.press.x)
            push(b.x, b.y + r * 0.55, b.z, r, (b.color.r, b.color.g, b.color.b), 0.45 + 1.15 * clamp(b.act.x + 0.8 * b.flash.x, 0, 1.6), dim * hv * al)
        }
        for s in spikes {
            let t = clamp((fxT - s.t0) / Self.spikeSeconds, 0, 1), e0 = smooth01(t)
            let (fx, fz) = spikeSource(s)
            for k in 0..<10 {
                let e = max(0, e0 - Double(k) * 0.032)
                let x = mix(fx, s.to.x, e), z = mix(fz, s.to.z, e), f = 1 - Double(k) / 10
                push(x, pulseHeight(x, z, e), z, 0.085 * f + 0.02, (1, 0.62, 0.22), 6 * f, f * f * 2.6 * (1 - pow(t, 6)))
            }
        }
        let mm = clamp(moonMix.x, 0, 1)
        if let fb = focusBody, mm > 0.01 {
            let fc = (fb.color.r, fb.color.g, fb.color.b)
            for m in moons {
                let al = clamp(m.a.x, 0, 1) * mm; if al < 0.01 { continue }
                let r = moonWorldRadius(footprint: m.mb.x, largest: m.mbMax) * (0.5 + 0.5 * al) * (hoverMoonID == m.proc.id ? 1.3 : 1)
                push(m.x, m.y, m.z, r, fc, 0.6 + 1.2 * clamp(m.cpu.x / 0.8, 0, 1), al * 0.95)
            }
        }
        instanceCount = n
    }

    func buildLines() {
        var n = 0
        let mm = clamp(moonMix.x, 0, 1)
        guard let fb = focusBody, mm >= 0.01 else { lineCount = 0; return }
        for m in moons {
            let al = clamp(m.a.x, 0, 1) * mm * 0.22
            if al < 0.005 || n + 128 > Self.lineMax { continue }
            let sI = sin(m.inc), cI = cos(m.inc)
            for s in 0..<64 { for e in 0..<2 {
                let a = Double(s + e) / 64 * 2 * Double.pi
                let ca = cos(a) * m.radius, sa = sin(a) * m.radius
                let o = n * 4
                lines[o] = Float(fb.x + ca); lines[o + 1] = Float(fb.y + sa * sI + 0.02); lines[o + 2] = Float(fb.z + sa * cI); lines[o + 3] = Float(al)
                n += 1
            } }
        }
        lineCount = n
    }

    /// Height of a light pulse at fraction `f` along its path: it rides just above the fabric (never below the horizon plane, so the
    /// black disc cannot hide it) and leaps in a shallow arc.
    func pulseHeight(_ x: Double, _ z: Double, _ f: Double) -> Double { max(height(x, z, skip: -1) - 0.3, -1.1) + 0.28 * sin(Double.pi * clamp(f, 0, 1)) }

    /// The arc each light pulse draws between its two apps: a faint path, a bright head and a fading tail behind it.
    func buildPulseLines() {
        var n = 0
        let segs = 40
        for s in spikes where n + segs * 2 <= pulseLines.count / 4 {
            let t = clamp((fxT - s.t0) / Self.spikeSeconds, 0, 1), e = smooth01(t)
            let (fx, fz) = spikeSource(s)
            let fade = 1 - pow(t, 5)
            for i in 0..<segs { for k in 0..<2 {
                let f = Double(i + k) / Double(segs)
                let x = mix(fx, s.to.x, f), z = mix(fz, s.to.z, f)
                let y = pulseHeight(x, z, f)
                let head = f <= e ? exp(-(e - f) * 5.5) * 4.0 : 0
                let a = (0.30 + head) * fade * (0.5 + 0.5 * s.d)
                let o = n * 4
                pulseLines[o] = Float(x); pulseLines[o + 1] = Float(y); pulseLines[o + 2] = Float(z); pulseLines[o + 3] = Float(a)
                n += 1
            } }
        }
        pulseLineCount = n
    }

    // MARK: picking

    /// The body or moon under a point (view points, origin top left), or nil.
    public func pick(x: Double, y: Double) -> CosmosHit? {
        var best: CosmosHit?, bd = 1e9
        if focusBody != nil {
            for m in moons where m.a.x >= 0.3 {
                let p = Mat4.project(vp, m.x, m.y, m.z, width: viewW, height: viewH)
                let d = hypot(p.x - x, p.y - y)
                if d < 20 * uScale && d < bd { bd = d; best = .moon(id: m.proc.id) }
            }
            if best != nil { return best }
        }
        let k = (viewH / 2) / tan(Self.fov / 2)
        for b in slotBodies {
            guard let b, b.alive.x >= 0.4 else { continue }
            let r = bodyRadius(b)
            let p = Mat4.project(vp, b.x, b.y + r * 0.55, b.z, width: viewW, height: viewH)
            let rpx = r * k / p.w
            let d = hypot(p.x - x, p.y - y), lim = max(18, rpx * 1.35 + 8)
            if d < lim && d < bd { bd = d; best = .body(id: b.id) }
        }
        return best
    }

    public struct LabelInfo: Equatable, Sendable { public let text: String; public let x: Double; public let y: Double; public let alpha: Double; public let color: SIMD3<Double>; public let big: Bool; public let moon: Bool
        /// The body's centre and its radius in view points. The panel places the text next to it (right, left, above or below,
        /// whichever is free and inside the panel).
        public var cx = 0.0, cy = 0.0, rpx = 0.0
        public var id = ""
        /// Placement order: the focused and hovered first, then the larger bodies.
        public var priority = 0.0 }
    /// Where and how strongly each app (and, when focused, each large moon) is labelled, in view points.
    public func labels() -> [LabelInfo] {
        var out: [LabelInfo] = []
        let dimF = clamp(focusMix.x, 0, 1)
        let k = pointsPerUnit
        for b in slotBodies.compactMap({ $0 }).sorted(by: { $0.slot < $1.slot }) where b.alive.x >= 0.2 {
            let r = bodyRadius(b) * (focusID == b.id ? 1 + 0.25 * clamp(focusMix.x, 0, 1) : 1)
            let p = Mat4.project(vp, b.x, b.y + r * 0.55, b.z, width: viewW, height: viewH)
            let rpx = r * k / p.w
            let isF = focusID == b.id
            let dim = focusID != nil ? mix(1, isF ? 1 : 0, dimF) : 1
            let op = clamp(b.alive.x, 0, 1) * dim * (b.slot == hoverSlot ? 1 : 0.94)
            let pri = (isF ? 3 : 0) + (b.slot == hoverSlot ? 2 : 0) + b.mb.x / max(sScale.x, 1)
            out.append(LabelInfo(text: b.name, x: p.x + rpx + 8, y: p.y - 6, alpha: op, color: SIMD3(b.color.r, b.color.g, b.color.b), big: isF, moon: false, cx: p.x, cy: p.y, rpx: rpx, id: b.id, priority: pri))
        }
        let mm = clamp(moonMix.x, 0, 1)
        if focusID != nil && mm >= 0.5 {
            for (rank, m) in moons.sorted(by: { $0.mb.x > $1.mb.x }).prefix(6).enumerated() {
                let p = Mat4.project(vp, m.x, m.y, m.z, width: viewW, height: viewH)
                let rr = moonWorldRadius(footprint: m.mb.x, largest: m.mbMax) * k / p.w
                out.append(LabelInfo(text: m.proc.name, x: p.x + rr + 6, y: p.y - 6, alpha: clamp(m.a.x, 0, 1) * (mm - 0.5) * 2 * 0.95, color: SIMD3(0.87, 0.9, 1), big: false, moon: true, cx: p.x, cy: p.y, rpx: rr, id: m.proc.id, priority: 1.5 - Double(rank) * 0.1))
            }
        }
        return out
    }
}

