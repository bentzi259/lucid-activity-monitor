import Foundation
import simd
import LucidCosmos
import LucidInsight

// The scene model of Holographic vitals: layout, camera, lane ribbons, neuron tissue, cascades, vital rings and sparklines.
// It owns all state and turns it into flat buffers the renderer draws. No Metal here, so it is testable.
// Port of the picture's original web design: its constants are kept (marked "design units" where they are in that design's pixels).

struct Mul32 {
    var a: UInt32
    mutating func next() -> Double {
        a = a &+ 0x6d2b79f5
        var t = (a ^ (a >> 15)) &* (1 | a)
        t = (t &+ ((t ^ (t >> 7)) &* (61 | t))) ^ t
        return Double((t ^ (t >> 14))) / 4294967296.0
    }
    mutating func gauss() -> Double { (-2 * log(next() + 1e-9)).squareRoot() * cos(6.2831853 * next()) }
}

@inline(__always) func sstep(_ t: Double) -> Double { let x = min(1, max(0, t)); return x * x * (3 - 2 * x) }
@inline(__always) func lerpD(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

/// Design space is 720 pt tall and `wd` wide (the web design's 1280 x 720 stretched in width for wide panels); `k` scales it to the view.
public struct VitalsLayout: Equatable {
    public var vw = 1280.0, vh = 720.0
    public var wd = 1280.0
    public var k = 1.0, ox = 0.0, oy = 0.0
    public static let hd = 720.0
    public static let laneX0 = 196.0, laneTop = 178.0, laneP = 72.0
    /// Five cards of one size: CPU, Memory, Swap, Network and (on a Mac with fans) Cooling.
    public static let cardW = 304.0, cardH = 106.0
    public static let cardY = [148.0, 262.0, 376.0, 490.0, 604.0]
    public static let ringR = 34.0, ringDX = 58.0, ringDY = 53.0, ringZ = 0.5
    /// The Cooling card is the fifth card: its twin-rotor gauge (centre offset, one rotor's radius, distance of each rotor from the middle) and its trace.
    public static var fanY: Double { cardY[4] }
    public static let fanRingDX = 64.0, fanRingDY = 53.0, fanRotorR = 28.0, fanRotorSep = 29.0
    public static let fanSpark = (x0: 128.0, x1: 288.0, dy0: 82.0, dy1: 100.0)
    public static let spark = (x0: 112.0, x1: 282.0, dy0: 82.0, dy1: 100.0)
    public var cardX: Double { wd - 344 }
    public var laneX1: Double { cardX - 36 }
    public static func laneYc(_ l: Int) -> Double { laneTop + laneP * Double(l) + laneP / 2 }

    public mutating func fit(width: Double, height: Double) {
        vw = max(width, 1); vh = max(height, 1)
        wd = min(1560, max(1120, (Self.hd * vw / vh / 40).rounded() * 40))
        k = min(vw / wd, vh / Self.hd)
        ox = (vw - wd * k) / 2; oy = (vh - Self.hd * k) / 2
    }
    static func sc(_ z: Double) -> Double { (10 - z) / 10 }
    func dwx(_ dx: Double, _ z: Double) -> Double { (dx - wd / 2) / 80 * Self.sc(z) }
    func dwy(_ dy: Double, _ z: Double) -> Double { (360 - dy) / 80 * Self.sc(z) }
    /// Tangent of half the vertical field of view.
    var tanH: Double { (vh / 2) / (80 * k * 10) }
}

public enum VitalsHit: Equatable, Sendable { case lane(Int) }

public final class VitalsScene {
    public static let lanesMax = 6
    static let nc = 2080, beat = 260.0, speed = 84.0
    static let maxSeg = 2600, maxSpr = 700
    static let neuronsPerLane = 62, neuronsSys = 80
    static let uniformFloats = 184

    // MARK: state
    public private(set) var layout = VitalsLayout()
    public private(set) var input = VitalsInput()
    public var pixelScale = 2.0
    public private(set) var tissueVersion = 0

    struct Lane {
        var amp = Spring(), cpuS = Spring(), rate = Spring(0.1)
        var flash = Spring(), dim = Spring(1), foc = Spring(), hov = Spring()
        var acc = 0.0, hh = 0.0, hp = 0.0
        var present = false
    }
    var lanes = [Lane](repeating: Lane(), count: lanesMax)
    var ringS = [Spring](repeating: Spring(), count: 4)
    // the cooling card: strength, and per fan rpm / effort / share of top speed / target ease like the vitals; each rotor angle is the integral
    // of its apparent turn rate (FanMotion), so it never jumps when the rpm changes
    var fanGainS = Spring()
    var fanRpmS = [Spring(), Spring()], fanEffS = [Spring(), Spring()], fanRatioS = [Spring(), Spring()], fanTgtS = [Spring(), Spring()]
    public private(set) var fanPhases = [0.0, 0.0]
    /// Phase of the busiest rotor (tests).
    public var fanPhase: Double { fanPhases[0] }
    var pulseT = [0.0, 0.0, 0.0, 0.0]
    var pulseS = [Spring](repeating: Spring(), count: 4)
    var sparkOff = Spring()
    var sysAcc = 0.0
    var sysRate = Spring(0.1)
    var headH = 0.0
    public internal(set) var rt = 0.0
    /// Clock of the cascades and flashes: real time, so a cascade always finishes inside the frames Calm draws after a sample.
    var mt = 0.0
    /// Calm: cascades are shorter (the web design's 0.85 s) so they end while Calm is still drawing.
    public var calm = false
    var primeAgo: Double?
    var primed = false

    public private(set) var focus: Int?
    public private(set) var hover: Int?
    var gF = Spring()
    var camYaw = Spring(-0.075), camPitch = Spring(0.03), camDist = Spring(13), camPanY = Spring()
    var ptr = (x: -1.0, y: -1.0, inside: false, nx: 0.0, ny: 0.0)
    var ptrNX = Spring(), ptrNY = Spring()
    var camDrift = 0.0
    var vp = [Float](repeating: 0, count: 16)
    var restVP = [Float](repeating: 0, count: 16)

    // tissue
    struct Neuron { var lane: Int; var x: Double, y: Double, z: Double; var ph: Double; var sz: Double }
    var neurons: [Neuron] = []
    var adj: [[Int]] = []
    var laneNeurons: [[Int]] = []
    public private(set) var nodeData: [Float] = []
    public private(set) var edgeData: [Float] = []
    public private(set) var edgeVertexCount = 0
    static let eseg = 7

    // cascades and effects
    struct Branch { var r: Int; var chainN: Int; var str: Double; var path: [SIMD3<Float>]; var arrived = false; var delay: Double; var w: Double }
    struct Cascade { var t0: Double; var l: Int; var col: SIMD3<Float>; var str: Double; var dur: Double; var branches: [Branch] }
    struct Fx { var t0: Double; var dur: Double; var kind: Float; var p: SIMD3<Float>; var c: SIMD3<Float>; var s0: Double; var s1: Double; var a: Double }
    var casc: [Cascade] = []
    var fx: [Fx] = []
    public var cascadeCount: Int { casc.count }

    // buffers the renderer reads
    public var uniforms = [Float](repeating: 0, count: uniformFloats)
    public var ribbon = [Float](repeating: 0, count: lanesMax * nc)
    public private(set) var poly = [Float](repeating: 0, count: maxSeg * 16)
    public private(set) var polyCount = 0
    public private(set) var sprites = [Float](repeating: 0, count: maxSpr * 9)
    public private(set) var spriteCount = 0
    public struct RibDraw { public var row: Int; public var org: SIMD3<Float>; public var len: Float, hs: Float, head: Float, gain: Float, dim: Float; public var col: SIMD3<Float> }
    public private(set) var ribDraws: [RibDraw] = []
    public struct RingDraw {
        public var c: SIMD3<Float>; public var r: Float; public var col: SIMD3<Float>; public var val: Float; public var pulse: Float; public var gain: Float
        /// The cooling ring: rotor angle (radians) and the flag that draws the rotor inside the ring.
        public var spin: Float = 0, rotor: Float = 0
    }
    public private(set) var ringDraws: [RingDraw] = []
    /// The cooling card's twin-rotor gauge (nil without fans): world centre, world size of one design point, colour, strength, rotors 1|2, and per rotor
    /// angle, effort, blur (blade pitches) and target effort.
    public struct FanGaugeDraw { public var c: SIMD3<Float>; public var unit: Float; public var col: SIMD3<Float>; public var gain: Float; public var rotors: Int; public var rotor: [SIMD4<Float>] }
    public private(set) var fanGauge: FanGaugeDraw?
    public private(set) var gridParams = [Float](repeating: 0, count: 16)
    public var gridOn = true
    public private(set) var cameraFoc: Float = 10.4

    public init() {
        setViewport(width: 1280, height: 720)
    }

    // MARK: layout

    public func setViewport(width: Double, height: Double) {
        let old = layout.wd
        layout.fit(width: width, height: height)
        if neurons.isEmpty || old != layout.wd { buildTissue() }
        restVP = matrices(yaw: -0.075, pitch: 0.03, dist: 13, panY: 0, comp: nil)
        updateVP()
    }

    func matrices(yaw: Double, pitch: Double, dist R: Double, panY: Double, comp: [Float]?) -> [Float] {
        let L = layout
        let piv = SIMD3<Double>(0, panY, -3)
        let eye = piv + SIMD3<Double>(R * sin(yaw) * cos(pitch), R * sin(pitch), R * cos(yaw) * cos(pitch))
        let aspect = L.vw / L.vh, t = 1 / L.tanH, n = 0.5, f = 80.0
        var P = [Float](repeating: 0, count: 16)
        P[0] = Float(t / aspect); P[5] = Float(t); P[10] = Float(f / (n - f)); P[11] = -1; P[14] = Float(f * n / (n - f))
        // camera look-at basis
        var z = eye - piv; z /= simd_length(z)
        var x = SIMD3<Double>(z.z, 0, -z.x); x /= simd_length(x)
        let y = SIMD3<Double>(z.y * x.z - z.z * x.y, z.z * x.x - z.x * x.z, z.x * x.y - z.y * x.x)
        let V: [Float] = [x.x, y.x, z.x, 0, x.y, y.y, z.y, 0, x.z, y.z, z.z, 0,
                          -(x.x * eye.x + x.y * eye.y + x.z * eye.z), -(y.x * eye.x + y.y * eye.y + y.z * eye.z), -(z.x * eye.x + z.y * eye.y + z.z * eye.z), 1].map(Float.init)
        var m = [Float](repeating: 0, count: 16)
        for c in 0..<4 { for r in 0..<4 { var s: Float = 0; for k in 0..<4 { s += P[k * 4 + r] * V[c * 4 + k] }; m[c * 4 + r] = s } }
        if let comp { for c in 0..<4 { m[c * 4] += comp[0] * m[c * 4 + 3]; m[c * 4 + 1] += comp[1] * m[c * 4 + 3] } }
        return m
    }

    /// The camera parallax keeps the plane the text sits on still: only the tissue and the lanes' depth move against it.
    func updateVP() {
        let raw = matrices(yaw: camYaw.x, pitch: camPitch.x, dist: camDist.x, panY: camPanY.x, comp: nil)
        func ndc(_ m: [Float]) -> SIMD2<Float> {
            let w = m[11] * -0.4 + m[15]
            return SIMD2((m[8] * -0.4 + m[12]) / w, (m[9] * -0.4 + m[13]) / w)
        }
        let a = ndc(restVP), b = ndc(raw)
        vp = matrices(yaw: camYaw.x, pitch: camPitch.x, dist: camDist.x, panY: camPanY.x, comp: [a.x - b.x, a.y - b.y])
        cameraFoc = Float(camDist.x - 2.6)
    }

    func project(_ m: [Float], _ x: Double, _ y: Double, _ z: Double) -> (x: Double, y: Double, w: Double) {
        let cx = Double(m[0]) * x + Double(m[4]) * y + Double(m[8]) * z + Double(m[12])
        let cy = Double(m[1]) * x + Double(m[5]) * y + Double(m[9]) * z + Double(m[13])
        let cw = Double(m[3]) * x + Double(m[7]) * y + Double(m[11]) * z + Double(m[15])
        return ((cx / cw * 0.5 + 0.5) * layout.vw, (1 - (cy / cw * 0.5 + 0.5)) * layout.vh, cw)
    }
    /// View point -> design point.
    func toDesign(_ sx: Double, _ sy: Double) -> (Double, Double) { ((sx - layout.ox) / layout.k, (sy - layout.oy) / layout.k) }

    struct Geom { var ox: Double, oy: Double, oz: Double, len: Double, hs: Double, s: Double }
    func laneGeom(_ l: Int, foc f: Double? = nil, gf gfo: Double? = nil) -> Geom {
        let f = f ?? lanes[l].foc.x, gf = gfo ?? gF.x
        let yc = lerpD(VitalsLayout.laneYc(l) + 26 * gf * (1 - f), 226, f)
        let z = -0.3 * Double(l) + 1.6 * f - 0.7 * gf * (1 - f)
        let s = VitalsLayout.sc(z), hs = 42.0 / 80 * s * (1 + 0.9 * f)
        let L = layout
        return Geom(ox: L.dwx(VitalsLayout.laneX0, z), oy: L.dwy(yc, z), oz: z, len: (L.laneX1 - VitalsLayout.laneX0) / 80 * s, hs: hs, s: s)
    }
    func ringWorld(_ r: Int) -> SIMD3<Float> {
        let z = VitalsLayout.ringZ
        return SIMD3(Float(layout.dwx(layout.cardX + VitalsLayout.ringDX, z)), Float(layout.dwy(VitalsLayout.cardY[r] + VitalsLayout.ringDY, z)), Float(z))
    }

    /// The cooling strip's ring in the world.
    func fanRingWorld() -> SIMD3<Float> {
        let z = VitalsLayout.ringZ
        return SIMD3(Float(layout.dwx(layout.cardX + VitalsLayout.fanRingDX, z)), Float(layout.dwy(VitalsLayout.fanY + VitalsLayout.fanRingDY, z)), Float(z))
    }
    /// The cooling strip follows its ring's projected position at rest (design points, top-left corner), like the vital cards.
    public func fanStripOrigin() -> CGPoint {
        let c = fanRingWorld()
        let p = project(restVP, Double(c.x), Double(c.y), Double(c.z))
        let d = (x: (p.x - layout.ox) / layout.k, y: (p.y - layout.oy) / layout.k)
        return CGPoint(x: layout.cardX + (d.x - (layout.cardX + VitalsLayout.fanRingDX)), y: VitalsLayout.fanY + (d.y - (VitalsLayout.fanY + VitalsLayout.fanRingDY)))
    }

    /// Where the lane labels sit at rest (design points, right edge of the text and its vertical centre), for the unfocused and focused picture.
    public func labelAnchor(_ l: Int, focused: Bool, isFocusedLane: Bool) -> CGPoint {
        let g = laneGeom(l, foc: isFocusedLane ? 1 : 0, gf: focused ? 1 : 0)
        let p = project(restVP, g.ox, g.oy, g.oz)
        let d = (x: (p.x - layout.ox) / layout.k, y: (p.y - layout.oy) / layout.k)
        return CGPoint(x: d.x - 16, y: d.y)
    }
    /// The vital cards follow the rings' projected position at rest (design points, top-left corner).
    public func cardOrigin(_ r: Int) -> CGPoint {
        let c = ringWorld(r)
        let p = project(restVP, Double(c.x), Double(c.y), Double(c.z))
        let d = (x: (p.x - layout.ox) / layout.k, y: (p.y - layout.oy) / layout.k)
        return CGPoint(x: layout.cardX + (d.x - (layout.cardX + VitalsLayout.ringDX)), y: VitalsLayout.cardY[r] + (d.y - (VitalsLayout.cardY[r] + VitalsLayout.ringDY)))
    }

    // MARK: tissue (static structure; firing is driven by data)

    func buildTissue() {
        var rnd = Mul32(a: 20261216)
        let L = layout
        neurons = []
        func add(_ lane: Int, _ dx: Double, _ dy: Double, _ z: Double) {
            let s = VitalsLayout.sc(z)
            neurons.append(Neuron(lane: lane, x: (dx - L.wd / 2) / 80 * s, y: (360 - dy) / 80 * s, z: z, ph: rnd.next(), sz: 0.05 + rnd.next() * 0.06))
        }
        for l in 0..<Self.lanesMax { for _ in 0..<Self.neuronsPerLane {
            let z = -(1.0 + pow(rnd.next(), 1.3) * 6.4)
            add(l, 150 + rnd.next() * (L.laneX1 - 110) + rnd.gauss() * 14, VitalsLayout.laneYc(l) + rnd.gauss() * 31, z)
        } }
        for _ in 0..<Self.neuronsSys {
            let z = -(1.0 + pow(rnd.next(), 1.3) * 6.4)
            add(Self.lanesMax, L.cardX - 11 + rnd.next() * 340, 120 + rnd.next() * 560, z)
        }
        let nn = neurons.count
        // adjacency in design units (150 px radius, depth weighted by 50)
        func dpos(_ n: Neuron) -> SIMD3<Double> {
            let s = VitalsLayout.sc(n.z)
            return SIMD3(n.x / s * 80 + L.wd / 2, 360 - n.y / s * 80, n.z * 50)
        }
        let dp = neurons.map(dpos)
        adj = Array(repeating: [], count: nn)
        var seen = Set<Int>(); var edges: [(Int, Int)] = []
        for i in 0..<nn {
            var d: [(Double, Int)] = []
            for j in 0..<nn where j != i {
                let v = dp[i] - dp[j]; let q = simd_dot(v, v)
                if q < 150 * 150 { d.append((q, j)) }
            }
            d.sort { $0.0 < $1.0 }
            for k in 0..<min(4, d.count) {
                let j = d[k].1; adj[i].append(j)
                let key = i < j ? i * 4096 + j : j * 4096 + i
                if k < 2 && !seen.contains(key) { seen.insert(key); edges.append((i, j)) }
            }
        }
        edgeData = []; edgeData.reserveCapacity(edges.count * Self.eseg * 2 * 6)
        for (i, j) in edges {
            let a = neurons[i], b = neurons[j]
            let mx = (a.x + b.x) / 2, my = (a.y + b.y) / 2, mz = (a.z + b.z) / 2
            let dx = b.x - a.x, dy = b.y - a.y, len = hypot(dx, dy) + 1e-4
            let off = (rnd.next() - 0.5) * 0.5 * len, cz = (rnd.next() - 0.5) * 0.3 * len
            let cx = mx - dy / len * off, cy = my + dx / len * off, cZ = mz + cz
            func pt(_ t: Double) -> (Double, Double, Double) {
                let u = 1 - t
                return (u * u * a.x + 2 * u * t * cx + t * t * b.x, u * u * a.y + 2 * u * t * cy + t * t * b.y, u * u * a.z + 2 * u * t * cZ + t * t * b.z)
            }
            for s in 0..<Self.eseg { for t in [Double(s) / Double(Self.eseg), Double(s + 1) / Double(Self.eseg)] {
                let p = pt(t)
                edgeData += [Float(p.0), Float(p.1), Float(p.2), Float(t), Float(a.ph), Float(a.lane)]
            } }
        }
        edgeVertexCount = edgeData.count / 6
        nodeData = []; nodeData.reserveCapacity(nn * 6)
        for n in neurons { nodeData += [Float(n.x), Float(n.y), Float(n.z), Float(n.ph), Float(n.lane), Float(n.sz)] }
        laneNeurons = (0..<Self.lanesMax).map { l in (0..<nn).filter { neurons[$0].lane == l } }
        tissueVersion += 1
    }
    public var neuronCount: Int { neurons.count }

    // MARK: data in

    /// One new sample.
    public func ingest(_ i: VitalsInput) {
        input = i
        for l in 0..<Self.lanesMax { lanes[l].present = l < i.lanes.count }
        sparkOff.x = 1; sparkOff.v = 0
        if !primed { prime() }
    }

    func laneTarget(_ l: Int) -> Double {
        guard l < input.lanes.count else { return 0 }
        let ln = input.lanes[l]
        if let ago = primeAgo, let v = VitalsMapping.value(ln.history, secondsAgo: ago) { return Double(v) }
        return ln.cores
    }

    /// Runs the sweep forward for `seconds` so the ribbons are already full: each lane replays its own real CPU history (one value per second).
    public func prime(seconds: Double = 9.5) {
        primed = true
        let fps = 30.0, n = Int(seconds * fps)
        primeAgo = seconds
        for l in 0..<Self.lanesMax {
            let c = laneTarget(l)
            lanes[l].amp.snap(VitalsMapping.amplitude(cores: c)); lanes[l].cpuS.snap(c); lanes[l].rate.snap(VitalsMapping.fireRate(cores: c))
        }
        snapRings()
        let savedFocus = (focus, hover); focus = nil; hover = nil
        for i in 0..<n {
            primeAgo = seconds - Double(i) / fps
            step(dt: 1 / fps, quiet: true)
        }
        primeAgo = nil
        (focus, hover) = savedFocus
        sparkOff.snap(0)
    }

    func snapRings() {
        let rv = VitalsMapping.ringValues(input)
        for r in 0..<4 { ringS[r].snap(rv[r] ?? 0) }
        fanGainS.snap(VitalsMapping.fanGain(input.cooling))
        for i in 0..<2 { if let r = VitalsMapping.fanRotor(input.cooling, i) { fanRpmS[i].snap(r.rpm); fanEffS[i].snap(r.effort); fanRatioS[i].snap(r.ratio); fanTgtS[i].snap(r.target) } }
        sysRate.snap(VitalsMapping.fireRate(cores: (input.coresUsed ?? 0) / 3))
    }

    /// A CPU jump of a process (SampleDiffer): a cascade runs from the lane of that process through the tissue to the vitals.
    public func spike(processID: String, strength: Double = 0.85) {
        guard let l = input.laneOfProcess[processID], l < Self.lanesMax else { return }
        spawnCascade(l, str: strength)
    }

    // MARK: pointer and focus

    public func setPointer(x: Double, y: Double, inside: Bool) {
        ptr.x = x; ptr.y = y; ptr.inside = inside
        ptr.nx = inside ? min(1, max(-1, x / layout.vw * 2 - 1)) : 0
        ptr.ny = inside ? min(1, max(-1, y / layout.vh * 2 - 1)) : 0
    }
    public func setHover(_ l: Int?) { hover = l }
    public func setFocus(_ l: Int?) { focus = l }

    /// The lane under a view point (same hit zones as the web design: 36 px either side of the trace, narrower when another lane is isolated).
    public func pick(x: Double, y: Double) -> Int? {
        var best: Int?, bd = 1e9
        for l in 0..<min(Self.lanesMax, input.lanes.count) {
            let g = laneGeom(l)
            let a = project(vp, g.ox, g.oy, g.oz), b = project(vp, g.ox + g.len, g.oy, g.oz)
            if x < a.x - 14 || x > b.x + 14 { continue }
            let t = (x - a.x) / (b.x - a.x), yy = lerpD(a.y, b.y, t)
            let half = (focus == l ? 60 : (focus != nil ? 15 : 36)) * layout.k * g.s
            let d = abs(y - yy)
            if d < half && d < bd { bd = d; best = l }
        }
        return best
    }

    // MARK: wave

    static func wave(_ f: Double) -> Double {
        func g(_ c: Double, _ w: Double, _ a: Double) -> Double { a * exp(-pow((f - c) / w, 2)) }
        return g(0.15, 0.036, 0.15) + g(0.282, 0.0095, -0.15) + g(0.305, 0.0105, 1) + g(0.328, 0.0105, -0.3) + g(0.52, 0.046, 0.23)
    }
    func colVal(_ l: Int, _ c: Int) -> Float {
        let cd = Double(c), ld = Double(l)
        let cc = (c + l * 61) % Int(Self.beat); let f = Double(cc) / Self.beat; let a = lanes[l].amp.x
        let n = 0.5 * sin(cd * 0.31 + ld * 3.1) + 0.3 * sin(cd * 0.77 + ld * 1.7) + 0.2 * sin(cd * 1.93 + ld * 5.3)
        return Float(a * (Self.wave(f) + 0.075 * n + 0.04) + 0.0035 * sin(cd * 2.9 + ld))
    }

    // MARK: update

    /// True when nothing moves any more (Calm may stop drawing).
    public var settled: Bool {
        casc.isEmpty && fx.isEmpty && springsSettled
    }
    var springsSettled: Bool {
        for (i, l) in lanes.enumerated() {
            let c = i < input.lanes.count ? input.lanes[i].cores : 0
            if !l.amp.isSettled(at: VitalsMapping.amplitude(cores: c), eps: 0.004) || !l.flash.isSettled(at: 0, eps: 0.01) { return false }
            if !l.foc.isSettled(at: focus == i ? 1 : 0, eps: 0.01) || !l.hov.isSettled(at: hover == i ? 1 : 0, eps: 0.01) { return false }
        }
        let rv = VitalsMapping.ringValues(input)
        for r in 0..<4 { if !ringS[r].isSettled(at: rv[r] ?? 0, eps: 0.004) || pulseS[r].x > 0.01 { return false } }
        if !fanGainS.isSettled(at: VitalsMapping.fanGain(input.cooling), eps: 0.004) { return false }
        for i in 0..<2 { if let r = VitalsMapping.fanRotor(input.cooling, i), !fanEffS[i].isSettled(at: r.effort, eps: 0.004) || !fanTgtS[i].isSettled(at: r.target, eps: 0.004) { return false } }
        return gF.isSettled(at: focus == nil ? 0 : 1, eps: 0.01) && sparkOff.isSettled(at: 0, eps: 0.01) && camYaw.isSettled(at: camYawTarget, eps: 0.003)
    }
    var camYawTarget: Double { -0.075 + ptrNX.x * 0.035 + 0.011 * sin(camDrift * 0.21) + 0.004 * sin(camDrift * 0.53) }

    /// Advances by `dt` seconds. `motion` (0...1) scales the ambient motion (the sweep, the drift): Calm ramps it down between samples.
    public func step(dt: Double, motion: Double = 1, quiet: Bool = false) {
        let dm = dt * motion
        rt += dt; mt += dt
        let L = layout
        for l in 0..<Self.lanesMax {
            let present = l < input.lanes.count
            let c = present ? laneTarget(l) : 0
            _ = lanes[l].amp.step(to: VitalsMapping.amplitude(cores: c), omega: 8, dt: dt)
            _ = lanes[l].cpuS.step(to: c, omega: 7, dt: dt)
            _ = lanes[l].rate.step(to: VitalsMapping.fireRate(cores: c), omega: 3, dt: dt)
            lanes[l].acc = (lanes[l].acc + lanes[l].rate.x * dm).truncatingRemainder(dividingBy: 1)
        }
        let sysCores = (input.coresUsed ?? 0) / 3
        _ = sysRate.step(to: VitalsMapping.fireRate(cores: sysCores), omega: 3, dt: dt)
        sysAcc = (sysAcc + sysRate.x * dm).truncatingRemainder(dividingBy: 1)
        let rv = VitalsMapping.ringValues(input)
        for r in 0..<4 { _ = ringS[r].step(to: rv[r] ?? 0, omega: 6, dt: dt) }
        _ = fanGainS.step(to: VitalsMapping.fanGain(input.cooling), omega: 3, dt: dt)
        for i in 0..<2 {
            let r = VitalsMapping.fanRotor(input.cooling, i)
            _ = fanRpmS[i].step(to: r?.rpm ?? 0, omega: 2.5, dt: dt); _ = fanEffS[i].step(to: r?.effort ?? 0, omega: 4, dt: dt)
            _ = fanRatioS[i].step(to: r?.ratio ?? 0, omega: 2.5, dt: dt); _ = fanTgtS[i].step(to: r?.target ?? 0, omega: 3, dt: dt)
            fanPhases[i] = FanMotion.advance(angle: fanPhases[i], rpm: fanRpmS[i].x, dt: dm)
        }
        _ = sparkOff.step(to: 0, omega: 7, dt: dt)
        // sweep head and the columns it writes
        let nc = Self.nc
        headH = (headH + Self.speed * (Double(nc) / (L.laneX1 - VitalsLayout.laneX0)) * dm).truncatingRemainder(dividingBy: Double(nc))
        for l in 0..<Self.lanesMax {
            lanes[l].hp = lanes[l].hh
            lanes[l].hh = (headH + Double(l) * Double(nc) * 0.21).truncatingRemainder(dividingBy: Double(nc))
            let hi = Int(lanes[l].hh); var c = Int(lanes[l].hp), guardN = 0
            while c != hi && guardN < 600 { c = (c + 1) % nc; ribbon[l * nc + c] = colVal(l, c); guardN += 1 }
            _ = lanes[l].flash.step(to: 0, omega: 5, dt: dt)
        }
        for l in 0..<Self.lanesMax {
            _ = lanes[l].foc.step(to: focus == l ? 1 : 0, omega: 5.2, dt: dt)
            _ = lanes[l].hov.step(to: hover == l ? 1 : 0, omega: 9, dt: dt)
            let dimT = focus != nil ? (focus == l ? 1 : 0.1) : ((hover != nil && hover != l) ? 0.55 : 1)
            _ = lanes[l].dim.step(to: dimT, omega: 6, dt: dt)
        }
        _ = gF.step(to: focus == nil ? 0 : 1, omega: 4.6, dt: dt)
        camDrift += dm
        _ = ptrNX.step(to: ptr.nx, omega: 3.2, dt: dt); _ = ptrNY.step(to: ptr.ny, omega: 3.2, dt: dt)
        _ = camYaw.step(to: camYawTarget, omega: 6, dt: dt)
        _ = camPitch.step(to: 0.03 + ptrNY.x * -0.03 + 0.007 * sin(camDrift * 0.17 + 1.3), omega: 6, dt: dt)
        _ = camDist.step(to: 13 - 0.35 * gF.x, omega: 3.4, dt: dt)
        _ = camPanY.step(to: 0.06 * gF.x, omega: 3.4, dt: dt)
        updateVP()
        updateCascades(dm: dm)
        for r in 0..<4 { pulseT[r] *= exp(-dt * 3.2); _ = pulseS[r].step(to: pulseT[r], omega: 13, dt: dt) }
    }

    /// Runs the simulation until it rests (a still frame).
    public func settle(seconds: Double = 2) {
        for _ in 0..<Int(seconds * 30) { step(dt: 1 / 30, motion: 0) }
    }

    // MARK: cascade

    func headWorld(_ l: Int) -> SIMD3<Float> {
        let g = laneGeom(l), hh = lanes[l].hh
        let h = Double(ribbon[l * Self.nc + Int(hh)])
        return SIMD3(Float(g.ox + hh / Double(Self.nc - 1) * g.len), Float(g.oy + h * g.hs), Float(g.oz))
    }

    static func catmull(_ pts: [SIMD3<Float>], per: Int) -> [SIMD3<Float>] {
        var out: [SIMD3<Float>] = []
        func g(_ i: Int) -> SIMD3<Float> { pts[min(max(i, 0), pts.count - 1)] }
        for i in 0..<(pts.count - 1) {
            let p0 = g(i - 1), p1 = g(i), p2 = g(i + 1), p3 = g(i + 2)
            for s in 0..<per {
                let t = Float(s) / Float(per), t2 = t * t, t3 = t2 * t
                let a: SIMD3<Float> = 2 * p1
                let b: SIMD3<Float> = (p2 - p0) * t
                let c: SIMD3<Float> = (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2
                let d: SIMD3<Float> = (3 * p1 - p0 - 3 * p2 + p3) * t3
                out.append((a + b + c + d) * 0.5)
            }
        }
        out.append(pts[pts.count - 1])
        return out
    }

    func spawnCascade(_ l: Int, str: Double) {
        if casc.count >= 2 { casc.removeFirst() }
        let o = headWorld(l)
        let col = VitalsMapping.laneColors[min(l, 5)]
        lanes[l].flash.x = 1; lanes[l].flash.v = 0
        let ids = laneNeurons[l]
        guard !ids.isEmpty else { return }
        var best = ids[0], bd = Double.infinity
        for i in ids { let n = neurons[i]; let dd = pow(n.x - Double(o.x), 2) + pow(n.y - Double(o.y), 2) + pow(n.z - Double(o.z), 2) * 0.2; if dd < bd { bd = dd; best = i } }
        var rr = Mul32(a: UInt32(truncatingIfNeeded: (Int(mt * 977) &+ l * 31) & 0x7fffffff))
        var branches: [Branch] = []
        let nn = neurons.count, sysLane = Self.lanesMax
        for r in 0..<4 {
            let T = ringWorld(r)
            let noise = (0..<nn).map { _ in 1 + rr.next() * 0.9 }
            var dist = [Double](repeating: 1e9, count: nn), prev = [Int](repeating: -1, count: nn), done = [Bool](repeating: false, count: nn)
            dist[best] = 0
            var goal = -1, gd = Double.infinity
            for (i, n) in neurons.enumerated() where n.lane == sysLane {
                let d = (pow(n.x - Double(T.x), 2) + pow(n.y - Double(T.y), 2) + pow((n.z - Double(T.z)) * 0.5, 2)).squareRoot()
                if d < gd { gd = d; goal = i }
            }
            while true {
                var u = -1, ud = 1e9
                for i in 0..<nn where !done[i] && dist[i] < ud { ud = dist[i]; u = i }
                if u < 0 { break }
                done[u] = true
                if u == goal { break }
                for v in adj[u] {
                    let A = neurons[u], B = neurons[v]
                    let w = pow((pow(A.x - B.x, 2) + pow(A.y - B.y, 2) + pow((A.z - B.z) * 0.8, 2)).squareRoot(), 1.7) * noise[v] + 0.02
                    if ud + w < dist[v] { dist[v] = ud + w; prev[v] = u }
                }
            }
            if prev[goal] < 0 && goal != best {
                // The goal is not connected to the lane: end at the reachable neuron nearest to it.
                var nd = Double.infinity
                for (i, n) in neurons.enumerated() where done[i] {
                    let d = pow(n.x - Double(T.x), 2) + pow(n.y - Double(T.y), 2)
                    if d < nd { nd = d; goal = i }
                }
            }
            var chain: [Int] = []; var i = goal
            while i >= 0 { chain.append(i); i = prev[i] }
            chain.reverse()
            if chain.first != best { chain.insert(best, at: 0) }
            var pts: [SIMD3<Float>] = [o]
            for i in chain { let n = neurons[i]; pts.append(SIMD3(Float(n.x), Float(n.y), Float(n.z))) }
            pts.append(T)
            branches.append(Branch(r: r, chainN: chain.count, str: r == 0 ? str : str * 0.38, path: Self.catmull(pts, per: 5), delay: Double(r) * 0.09, w: r == 0 ? 2.6 : 1.5))
        }
        casc.append(Cascade(t0: mt, l: l, col: col, str: str, dur: calm ? 0.85 : 1.55, branches: branches))
        fx.append(Fx(t0: mt, dur: 1.0, kind: 1, p: o, c: col, s0: 0.4, s1: 3.4, a: 1.2))
        fx.append(Fx(t0: mt, dur: 0.5, kind: 3, p: o, c: [1, 1, 1], s0: 0.5, s1: 1.2, a: 1.0))
    }

    static func easeIO(_ u: Double) -> Double { 0.5 - 0.5 * cos(Double.pi * min(1, max(0, u))) }

    func updateCascades(dm: Double) {
        var i = casc.count - 1
        while i >= 0 {
            let t = mt - casc[i].t0
            for b in 0..<casc[i].branches.count {
                let br = casc[i].branches[b]
                let u = (t - br.delay) / casc[i].dur
                if !br.arrived && u >= 1 {
                    casc[i].branches[b].arrived = true
                    pulseT[br.r] = min(1.4, pulseT[br.r] + (br.r == 0 ? 1 : 0.5) * casc[i].str)
                    fx.append(Fx(t0: mt, dur: 0.9, kind: 3, p: ringWorld(br.r), c: br.r == 0 ? [0.7, 0.95, 1] : [0.8, 0.85, 1], s0: 0.5, s1: br.r == 0 ? 3.2 : 1.9, a: br.r == 0 ? 1.4 : 0.7))
                }
            }
            if t > casc[i].dur + 0.5 + (calm ? 0.8 : 1.4) { casc.remove(at: i) }
            i -= 1
        }
        fx.removeAll { mt - $0.t0 > $0.dur }
    }

    // MARK: build the frame

    func pushPoly(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ ca: SIMD4<Float>, _ cb: SIMD4<Float>, _ w: Double) {
        guard polyCount < Self.maxSeg else { return }
        let o = polyCount * 16
        poly[o] = a.x; poly[o + 1] = a.y; poly[o + 2] = a.z; poly[o + 3] = Float(w * pixelScale)
        poly[o + 4] = b.x; poly[o + 5] = b.y; poly[o + 6] = b.z; poly[o + 7] = 0
        poly[o + 8] = ca.x; poly[o + 9] = ca.y; poly[o + 10] = ca.z; poly[o + 11] = ca.w
        poly[o + 12] = cb.x; poly[o + 13] = cb.y; poly[o + 14] = cb.z; poly[o + 15] = cb.w
        polyCount += 1
    }
    func pushSpr(_ p: SIMD3<Float>, _ size: Double, _ c: SIMD3<Float>, _ a: Double, _ kind: Float) {
        guard spriteCount < Self.maxSpr else { return }
        let o = spriteCount * 9
        sprites[o] = p.x; sprites[o + 1] = p.y; sprites[o + 2] = p.z; sprites[o + 3] = Float(size)
        sprites[o + 4] = c.x; sprites[o + 5] = c.y; sprites[o + 6] = c.z; sprites[o + 7] = Float(a); sprites[o + 8] = kind
        spriteCount += 1
    }
    static func mix3(_ a: SIMD3<Float>, _ b: Float, _ t: Float) -> SIMD3<Float> { a + (SIMD3(repeating: b) - a) * t }

    /// Fills the uniforms, polylines, sprites and per-lane draws for the renderer from the current state.
    public func build(time: Double) {
        let L = layout
        polyCount = 0; spriteCount = 0; ribDraws = []; ringDraws = []; fanGauge = nil
        // uniforms
        var u = uniforms
        for i in 0..<16 { u[i] = vp[i] }
        u[16] = Float(L.vw * pixelScale); u[17] = Float(L.vh * pixelScale); u[18] = Float(0.5 * L.vh * pixelScale / L.tanH); u[19] = Float(pixelScale)
        u[20] = Float(time); u[21] = Float(camYaw.x * 4); u[22] = Float(camPitch.x * 4); u[23] = 1
        for i in 0..<8 { for k in 0..<4 { u[24 + i * 4 + k] = 0; u[56 + i * 4 + k] = 0 } }
        for l in 0..<Self.lanesMax {
            let s = lanes[l]
            u[24 + l * 4] = Float(s.acc); u[25 + l * 4] = Float(max(0.05, s.rate.x))
            u[26 + l * 4] = Float(min(1.2, max(0.1, s.dim.x)) * (0.8 + 0.5 * s.hov.x + 0.35 * s.foc.x + 0.5 * s.flash.x))
            let c = VitalsMapping.laneColors[min(l, 5)]; u[56 + l * 4] = c.x; u[57 + l * 4] = c.y; u[58 + l * 4] = c.z
        }
        let sl = Self.lanesMax
        u[24 + sl * 4] = Float(sysAcc); u[25 + sl * 4] = Float(max(0.05, sysRate.x)); u[26 + sl * 4] = focus != nil ? 0.15 : 0.45
        let tc = VitalsMapping.tissueColor; u[56 + sl * 4] = tc.x; u[57 + sl * 4] = tc.y; u[58 + sl * 4] = tc.z
        // cascade excitation of the tissue (at most 24 points)
        for i in 88..<184 { u[i] = 0 }
        var ne = 0
        for c in casc {
            let t = mt - c.t0
            for b in c.branches {
                let uu = min(1, max(0, (t - b.delay) / c.dur)), fr = Self.easeIO(uu)
                let fade = uu >= 1 ? exp(-(t - b.delay - c.dur) * 2.2) : 1
                for off in [0.0, 0.07] {
                    if ne >= 24 { break }
                    if uu <= 0 { continue }
                    let q = min(1, max(0, fr - off))
                    let p = b.path[Int((q * Double(b.path.count - 1)).rounded())]
                    u[88 + ne * 4] = p.x; u[89 + ne * 4] = p.y; u[90 + ne * 4] = p.z; u[91 + ne * 4] = Float((off > 0 ? 0.55 : 0.9) * b.str * fade)
                    ne += 1
                }
            }
        }
        uniforms = u
        // grid frame
        do {
            let z = -2.0, s = VitalsLayout.sc(z)
            gridParams = [Float(L.dwx(186, z)), Float(L.dwy(616, z)), Float(L.dwx(L.laneX1 + 14, z)), Float(L.dwy(168, z)),
                          Float(z), Float(36.0 / 80 * s), Float(80 / s), Float(0.6 * (1 - 0.6 * gF.x)),
                          0.35, 0.85, 1.0, 6, 72, 0, 0, 0]
        }
        // lanes
        for l in 0..<min(Self.lanesMax, max(input.lanes.count, 0)) {
            let s = lanes[l], g = laneGeom(l)
            let col = VitalsMapping.laneColors[min(l, 5)]
            let gain = min(1.3, max(0.08, s.dim.x)) * (0.95 + 0.4 * s.hov.x + 0.9 * s.flash.x + 0.25 * s.foc.x)
            ribDraws.append(RibDraw(row: l, org: SIMD3(Float(g.ox), Float(g.oy), Float(g.oz)), len: Float(g.len), hs: Float(g.hs), head: Float(s.hh), gain: Float(gain), dim: Float(min(1, max(0, s.dim.x))), col: col))
            let al = Float(min(1, max(0.08, s.dim.x)))
            let x1 = g.ox + g.len
            pushPoly(SIMD3(Float(g.ox), Float(g.oy), Float(g.oz)), SIMD3(Float(x1), Float(g.oy), Float(g.oz)), SIMD4(col, 0), SIMD4(col, 0.12 * al), 1.2)
            let hx = g.ox + s.hh / Double(Self.nc - 1) * g.len, hy = g.oy + Double(ribbon[l * Self.nc + Int(s.hh)]) * g.hs
            let bh = 0.5 * g.s * (1 + 0.8 * s.foc.x)
            let hxf = Float(hx), oyf = Float(g.oy), ozf = Float(g.oz)
            pushPoly(SIMD3(hxf, oyf - Float(bh), ozf), SIMD3(hxf, oyf, ozf), SIMD4(col, 0), SIMD4(1, 1, 1, 0.5 * al), 1.4)
            pushPoly(SIMD3(hxf, oyf, ozf), SIMD3(hxf, oyf + Float(bh), ozf), SIMD4(1, 1, 1, 0.5 * al), SIMD4(col, 0), 1.4)
            pushSpr(SIMD3(hxf, Float(hy), ozf), 0.13 * g.s, [1, 1, 1], Double(0.85 * al), 2)
            pushSpr(SIMD3(hxf, Float(hy), ozf), 0.42 * g.s, col, Double(0.07 * al) * (1 + 0.8 * s.flash.x), 0)
        }
        // cascades
        for c in casc {
            let t = mt - c.t0
            for b in c.branches {
                let uu = min(1, max(0, (t - b.delay) / c.dur)); if t < b.delay { continue }
                let fr = Self.easeIO(uu), fade = uu >= 1 ? exp(-(t - b.delay - c.dur) * 1.7) : 1.0, n = b.path.count
                let fi = fr * Double(n - 1)
                func bt(_ q: Double) -> Double { let d = fr - q; return q > fr ? 0 : (0.14 + 1.5 * exp(-d * (uu >= 1 ? 2.2 : 4.2))) * b.str * fade }
                func color(_ q: Double) -> SIMD4<Float> {
                    let hc = Float(exp(-(fr - q) * 22) * 0.85), a = Float(min(1.8, bt(q)))
                    return SIMD4(Self.mix3(c.col, 1, hc), a)
                }
                for j in 0..<(n - 1) {
                    let q0 = Double(j) / Double(n - 1), q1 = Double(j + 1) / Double(n - 1)
                    if q0 > fr { break }
                    pushPoly(b.path[j], b.path[j + 1], color(q0), color(q1), b.w)
                }
                if b.chainN > 0 {
                    for k in 0..<b.chainN {
                        let q = Double((k + 1) * 5) / Double(n - 1)
                        if q > fr || uu <= 0 { continue }
                        let dq = fr - q
                        let lit = (exp(-dq * 5.5) + 0.22 * exp(-dq)) * b.str * fade
                        if lit < 0.03 { continue }
                        pushSpr(b.path[min(n - 1, (k + 1) * 5)], 0.17 + 0.14 * exp(-dq * 9), Self.mix3(c.col, 1, 0.5), lit * 1.2, 2)
                    }
                }
                if uu > 0 && uu < 1 {
                    let p = b.path[min(n - 1, Int(fi.rounded()))]
                    pushSpr(p, 0.26 * b.str + 0.1, [1, 1, 1], 1.0, 2)
                    pushSpr(p, 0.9 * b.str, c.col, 0.7, 0)
                }
            }
        }
        for f in fx {
            let u = min(1, max(0, (mt - f.t0) / f.dur)), a = f.a * (1 - u) * (1 - u)
            let s = lerpD(f.s0, f.s1, f.kind == 1 ? 1 - pow(1 - u, 2.4) : 1 - pow(1 - u, 1.5))
            pushSpr(f.p, s, f.c, a, f.kind)
        }
        // vital rings and sparklines
        let press = VitalsMapping.pressureColor(input.pressureLevel)
        let RC: [SIMD3<Float>] = [VitalsMapping.ringColors[0], press, VitalsMapping.ringColors[2], VitalsMapping.ringColors[3]]
        let z = VitalsLayout.ringZ
        let sp = VitalsLayout.spark
        let cap = VitalsHistory.capacity
        let slot = (sp.x1 - sp.x0) / Double(cap - 1)
        for r in 0..<4 {
            let c = ringWorld(r)
            ringDraws.append(RingDraw(c: c, r: Float(VitalsLayout.ringR / 80 * VitalsLayout.sc(z)), col: RC[r], val: Float(min(1, max(0, ringS[r].x))), pulse: Float(min(1.2, max(0, pulseS[r].x))), gain: focus != nil ? 0.45 : 1))
            let series = input.history.series(r), m = series.count
            guard m >= 2, let rg = VitalsMapping.range(series) else { continue }
            let span = (rg.hi - rg.lo) > 0 ? rg.hi - rg.lo : 1
            var pts: [(p: SIMD3<Float>, q: Double)?] = []
            for j in 0..<m {
                let v = series[j]
                let x = L.cardX + sp.x1 - (Double(m - 1 - j) + sparkOff.x) * slot
                if v.isNaN || x < L.cardX + sp.x0 - 0.5 { pts.append(nil); continue }
                let n = (v - rg.lo) / span * 0.82 + 0.09
                pts.append((SIMD3(Float(L.dwx(x, z)), Float(L.dwy(VitalsLayout.cardY[r] + lerpD(sp.dy1, sp.dy0, n), z)), Float(z)), Double(j) / Double(m - 1)))
            }
            let colr = RC[r]
            for j in 0..<(m - 1) {
                guard let a = pts[j], let b = pts[j + 1] else { continue }
                func al(_ q: Double) -> Float { Float(0.28 + 0.9 * pow(q, 3)) }
                pushPoly(a.p, b.p, SIMD4(colr, al(a.q)), SIMD4(colr, al(b.q)), 1.5)
            }
            if let last = pts[m - 1] {
                pushSpr(last.p, 0.12, [1, 1, 1], 1, 2)
                pushSpr(last.p, 0.42, colr, 0.3, 0)
            }
        }
        // the cooling card: a holographic twin-rotor gauge (one rotor per fan, drawn in the shader) and the trace of the last 60 s
        // (share of the top speed) over its idle-to-top band, with a marker at the target speed
        if let cool = input.cooling, cool.hasFans, fanGainS.x > 0.01 {
            let fc = VitalsMapping.fanColor(cool), g = Float(clampD(fanGainS.x, 0, 1))
            let n = VitalsMapping.fanCount(cool), gain = (focus != nil ? 0.45 : 1) * g
            func rot(_ i: Int) -> SIMD4<Float> {
                SIMD4(Float(fanPhases[i]), Float(clampD(fanEffS[i].x, 0, 1)), Float(FanMotion.blurPitches(ratioOfMax: fanRatioS[i].x)), Float(clampD(fanTgtS[i].x, 0, 1)))
            }
            fanGauge = FanGaugeDraw(c: fanRingWorld(), unit: Float(VitalsLayout.sc(z) / 80), col: fc, gain: gain, rotors: n, rotor: [rot(0), rot(n == 2 ? 1 : 0)])
            let series = input.history.fan, m = series.count
            let fs = VitalsLayout.fanSpark
            // vertical axis of the trace: share of the top speed from 0.2 to 1.0; the band is the fan's own idle-to-top range
            func yOf(_ v: Double) -> Double { L.dwy(VitalsLayout.fanY + lerpD(fs.dy1, fs.dy0, clampD((v - 0.2) / 0.8, 0, 1) * 0.82 + 0.09), z) }
            let lo = VitalsMapping.fanIdleRatio(cool)
            let xa = L.dwx(L.cardX + fs.x0, z), xb = L.dwx(L.cardX + fs.x1, z)
            let yLo = Float(yOf(lo)), yHi = Float(yOf(1))
            pushPoly(SIMD3(Float(xa), yLo, Float(z)), SIMD3(Float(xb), yLo, Float(z)), SIMD4(fc, 0.20 * g), SIMD4(fc, 0.20 * g), 0.9)
            pushPoly(SIMD3(Float(xa), yHi, Float(z)), SIMD3(Float(xb), yHi, Float(z)), SIMD4(fc, 0.20 * g), SIMD4(fc, 0.20 * g), 0.9)
            if m >= 2 {
                let fslot = (fs.x1 - fs.x0) / Double(cap - 1)
                var pts: [(p: SIMD3<Float>, q: Double)?] = []
                for j in 0..<m {
                    let v = series[j]
                    let x = L.cardX + fs.x1 - (Double(m - 1 - j) + sparkOff.x) * fslot
                    if v.isNaN || x < L.cardX + fs.x0 - 0.5 { pts.append(nil); continue }
                    pts.append((SIMD3(Float(L.dwx(x, z)), Float(yOf(v)), Float(z)), Double(j) / Double(m - 1)))
                }
                for j in 0..<(m - 1) {
                    guard let a = pts[j], let b = pts[j + 1] else { continue }
                    func al(_ q: Double) -> Float { g * Float(0.28 + 0.9 * pow(q, 3)) }
                    pushPoly(a.p, b.p, SIMD4(fc, al(a.q)), SIMD4(fc, al(b.q)), 1.5)
                }
                if let last = pts[m - 1] { pushSpr(last.p, 0.12, [1, 1, 1], Double(g), 2); pushSpr(last.p, 0.42, fc, 0.3 * Double(g), 0) }
            }
            // target marker: a small bright notch on the right edge of the band at the busiest fan's target speed
            if let t = VitalsMapping.fanRotor(cool, 0) {
                let ty = Float(yOf(t.targetRatio))
                pushSpr(SIMD3(Float(xb) + 0.02, ty, Float(z)), 0.16, [1, 1, 1], Double(g) * 0.9, 2)
            }
        }
    }

    // MARK: composite settings (the web design's final values: low glow, crisp traces, dim halos)
    public static let bloom: Float = 0.19, exposure: Float = 1.05, grain: Float = 0.022, scan: Float = 1.0
}
