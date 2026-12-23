import Foundation
import CoreGraphics
import LucidCosmos
import LucidInsight
import LucidCore

@inline(__always) func clampD(_ x: Double, _ a: Double, _ b: Double) -> Double { min(b, max(a, x)) }
@inline(__always) func mixD(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
func hashD(_ n: Double) -> Double { let s = sin(n * 127.1 + 311.7) * 43758.5453; return s - s.rounded(.down) }

public enum DialKind: Int, CaseIterable, Sendable { case cpu, mem, swap, net, gpu }

/// The state of "Glass instruments": springs for every shown value, the chips and their lanes, the fibres, the background web.
/// It never draws; the renderer reads `uniforms`, `fibres`, `dialUniforms` and the web buffers. Design space is 1280 x 720.
@MainActor
public final class InstrumentsScene {
    // MARK: layout (design space)
    public struct Dial {
        public let kind: DialKind
        public let cx: Double, cy: Double, R: Double
        public let theme: SIMD3<Float>
        public let name: String
        public var val = Spring(0), sub = Spring(0), hov = Spring(0)
        public var type: Int { kind.rawValue }
    }
    public static let designCentre = (x: 640.0, y: 360.0)
    public static let chipTop = 606.0, chipW = 176.0, chipH = 48.0
    public private(set) var dials: [Dial] = [
        // Five dials across the 1280-wide design space: NET, CPU, GPU, MEMORY, SWAP. The GPU sits between the CPU and the memory
        // (it shares that memory), lower than the big dials so the fan capsule above the gap stays clear.
        Dial(kind: .cpu, cx: 364, cy: 322, R: 150, theme: [0.30, 0.86, 1.0], name: "CPU"),
        Dial(kind: .mem, cx: 916, cy: 322, R: 150, theme: [1.0, 0.63, 0.24], name: "MEMORY"),
        Dial(kind: .swap, cx: 1182, cy: 345, R: 84, theme: [0.74, 0.46, 1.0], name: "SWAP"),
        Dial(kind: .net, cx: 98, cy: 345, R: 84, theme: [0.36, 1.0, 0.63], name: "NETWORK"),
        Dial(kind: .gpu, cx: 640, cy: 376, R: 94, theme: [1.0, 0.42, 0.74], name: "GPU"),
    ]

    public final class Chip: Identifiable {
        public let id: String
        public let name: String
        public let isElse: Bool
        public let color: SIMD3<Double>
        public var slot: Int
        public var rank = 0
        public var alive = true
        public var x = Spring(0), alpha = Spring(0), flash = Spring(0), emph = Spring(1)
        public var shareCPU = Spring(0), shareMem = Spring(0), shareNet = Spring(0), shareGPU = Spring(0)
        public var cpu = 0.0, mem = 0.0, net = 0.0, gpu = 0.0
        public var cpuRead = false, memRead = false, netRead = false, gpuRead = false
        public var processCount = 0
        public var dy = 0.0
        init(id: String, name: String, isElse: Bool, color: SIMD3<Double>, slot: Int) { self.id = id; self.name = name; self.isElse = isElse; self.color = color; self.slot = slot }
        public func share(_ k: DialKind) -> Spring { k == .cpu ? shareCPU : (k == .mem ? shareMem : (k == .gpu ? shareGPU : shareNet)) }
    }
    public private(set) var chips: [Chip] = []
    public let elseChip = Chip(id: "else", name: "Everything else", isElse: true, color: SIMD3(InstrumentsMapping.elseColor.r, InstrumentsMapping.elseColor.g, InstrumentsMapping.elseColor.b), slot: 6)
    public var allChips: [Chip] { chips + [elseChip] }
    public var shownChips: [Chip] { chips.filter { $0.alive }.sorted { $0.rank < $1.rank } + [elseChip] }
    private var colorIndex: [String: Int] = [:]

    // MARK: state
    public private(set) var input = InstrumentsInput()
    public private(set) var totals = InstrumentsMapping.Totals()
    public private(set) var simT = 0.0, flow = 0.0, nt = 0.0, env = 1.0
    private var netPeak = NetPeak()
    private var netScale = Spring(1e6)
    public var netScaleTarget: Double { InstrumentsMapping.netScale(peak: netPeak.peak) }
    public var netMax: Double { netScale.x }
    private var cores = [Spring](repeating: Spring(0), count: InstrumentsScene.ringTicks)
    /// The CPU dial's rim has this many ticks (the shader's uniform holds 32 loads).
    public static let ringTicks = 32
    /// The loads the rim shows: one per core up to `ringTicks`; with more cores, neighbours share a tick and the tick shows the busiest of them.
    public static func ringLoads(_ loads: [Double]) -> [Double] {
        guard loads.count > ringTicks else { return loads }
        return (0..<ringTicks).map { t in
            let lo = t * loads.count / ringTicks, hi = (t + 1) * loads.count / ringTicks
            return loads[lo..<max(hi, lo + 1)].max() ?? 0
        }
    }
    private var press = Spring(0), fa = Spring(0), fw = Spring(0), fc = Spring(0), nin = Spring(0), nout = Spring(0)
    private var linkW = Spring(0), act = Spring(0)
    private var parX = Spring(0), parY = Spring(0), pm = Spring(0)
    // the fan module: visibility, per-fan rpm / effort / target ease like the other values; each rotor angle is the integral of its apparent
    // turn rate (FanMotion), so it never jumps; `airPhase` integrates the airflow speed the same way
    private var fanVis = Spring(0)
    private var diskBusy = Spring(0), diskVis = Spring(0), diskRd = Spring(0), diskWr = Spring(0)
    private var diskSecs = [Spring](repeating: Spring(0), count: 16)
    private var diskSpin = 0.0, diskPhR = 0.0, diskPhW = 0.0
    private var fanRpm = [Spring(0), Spring(0)], fanEff = [Spring(0), Spring(0)], fanTgt = [Spring(0), Spring(0)], fanRatio = [Spring(0), Spring(0)]
    private(set) var fanPhases = [0.0, 0.0]
    private(set) var airPhase = 0.0
    /// Angle of the first rotor (tests).
    var fanPhase: Double { fanPhases[0] }
    private var started = false
    public private(set) var hoverDial: DialKind?
    public private(set) var hoverChip: Chip?
    public private(set) var energy = 1.0
    public private(set) var evText = "", evT = -99.0
    private var net = InstrumentsNet()

    // viewport (points)
    public private(set) var vw = 1280.0, vh = 720.0
    public var pixelScale = 2.0
    public var K: Double { min(vw / 1280, vh / 720) }
    public var vc: (x: Double, y: Double) { (vw / 2, vh / 2) }
    private var pointer: CGPoint?
    private var lastMove = -99.0
    private var ptrW = (x: 640.0, y: 300.0)
    private var light = (x: 300.0, y: 90.0)

    public init() {}

    // MARK: viewport

    public func setViewport(width: Double, height: Double) {
        guard width != vw || height != vh else { return }
        vw = max(width, 1); vh = max(height, 1)
        let k = K
        let hx = vw / 2 / k, hy = vh / 2 / k
        let e = (x0: 640 - hx - 20, x1: 640 + hx + 20, y0: 360 - hy + 30, y1: 360 + hy - 10)
        net.resize(to: e)
        substrate = Self.makeSubstrate(x0: e.x0, x1: e.x1)
    }

    /// Screen point (points, y down) of a design-space point.
    public func screen(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: vc.x + (x - 640) * K, y: vc.y + (y - 360) * K) }
    public func world(_ p: CGPoint) -> (x: Double, y: Double) { ((p.x - vc.x) / K + 640, (p.y - vc.y) / K + 360) }

    // MARK: data in

    public func ingest(_ i: InstrumentsInput) {
        input = i
        totals = InstrumentsMapping.totals(i.apps)
        netPeak.add(i.netTotal)
        selectChips()
        refreshChipValues()
        if !started {
            started = true
            let t = InstrumentsMapping.dialTargets(i, netMax: netScaleTarget)
            netScale.snap(netScaleTarget)
            snapTargets(t)
        }
    }

    private func app(_ id: String) -> InstrumentsApp? { input.apps.first { $0.id == id } }

    private func selectChips() {
        let want = InstrumentsMapping.pickChips(input.apps)
        for c in chips { c.alive = want.contains(c.id) }
        for id in want where !chips.contains(where: { $0.id == id && $0.alive }) {
            var slot = InstrumentsMapping.freeSlot(used: Set(chips.map(\.slot)))
            if slot == nil, let v = chips.filter({ !$0.alive }).min(by: { $0.alpha.x < $1.alpha.x }) {
                slot = v.slot; chips.removeAll { $0 === v }
            }
            guard let s = slot, let a = app(id) else { continue }
            let ci = colorIndex[id] ?? colorIndex.count
            colorIndex[id] = ci
            let p = InstrumentsMapping.palette[ci % InstrumentsMapping.palette.count]
            let c = Chip(id: id, name: a.name, isElse: false, color: SIMD3(p.r, p.g, p.b), slot: s)
            c.alpha.x = 0
            chips.append(c)
        }
        for (i, id) in want.enumerated() { if let c = chips.first(where: { $0.id == id && $0.alive }) { let first = c.x.x == 0; c.rank = i; if first { c.x.x = InstrumentsMapping.slotX(rank: i) } } }
        elseChip.rank = InstrumentsMapping.maxChips
        if elseChip.x.x == 0 { elseChip.x.x = InstrumentsMapping.slotX(rank: elseChip.rank) }
    }

    private func refreshChipValues() {
        var sc = 0.0, sm = 0.0, sn = 0.0, sg = 0.0
        for c in chips {
            if let a = app(c.id), c.alive {
                c.cpu = max(0, a.cpuCores ?? 0); c.mem = Double(a.footprint ?? 0); c.net = max(0, a.net ?? 0); c.gpu = max(0, a.gpuPercent ?? 0)
                c.cpuRead = a.cpuCores != nil; c.memRead = a.footprint != nil; c.netRead = a.net != nil; c.gpuRead = a.gpuPercent != nil; c.processCount = a.processCount
                sc += c.cpu; sm += c.mem; sn += c.net; sg += c.gpu
            } else { c.cpu = 0; c.mem = 0; c.net = 0; c.gpu = 0 }
        }
        elseChip.cpu = max(0, totals.cpu - sc); elseChip.mem = max(0, totals.mem - sm); elseChip.net = max(0, totals.net - sn); elseChip.gpu = max(0, totals.gpu - sg)
        elseChip.processCount = input.apps.filter { a in !chips.contains { $0.alive && $0.id == a.id } }.reduce(0) { $0 + $1.processCount }
    }

    /// A CPU jump of an app (SampleDiffer): its fibres and its chip flash.
    public func spike(appID: String, name: String) {
        let c = chips.first { $0.id == appID && $0.alive } ?? elseChip
        c.flash.x = min(1.4, c.flash.x + 1)
        evText = "CPU jump \u{00B7} \(name)"; evT = simT
    }

    private func snapTargets(_ t: InstrumentsMapping.DialTargets) {
        dials[0].val.snap(t.cpu ?? 0); dials[0].sub.snap(t.cpuSub ?? 0)
        dials[1].val.snap(t.mem ?? 0); dials[1].sub.snap(t.memSub ?? 0)
        dials[2].val.snap(t.swap ?? 0); dials[2].sub.snap(t.swapSub ?? 0)
        dials[3].val.snap(t.net ?? 0); dials[3].sub.snap(t.netSub ?? 0)
        dials[4].val.snap(t.gpu ?? 0); dials[4].sub.snap(t.gpuSub ?? 0)
        let ring = Self.ringLoads(input.coreLoads)
        for i in 0..<Self.ringTicks { cores[i].snap(i < ring.count ? clampD(ring[i], 0, 1) : 0) }
        press.snap(Self.pressureZone(input.pressureLevel)); fa.snap(t.memApp); fw.snap(t.memWired); fc.snap(t.memCompressed)
        nin.snap(t.netIn); nout.snap(t.netOut)
        linkW.snap(t.swap ?? 0); act.snap(clampD(t.cpu ?? 0, 0, 1))
        fanVis.snap(InstrumentsMapping.fanVisibility(input.cooling))
        let dsec = InstrumentsMapping.diskSectors(input.storage?.segments ?? [])
        diskVis.snap(input.storage == nil ? 0 : 1)
        for i in 0..<8 { diskSecs[2 * i].snap(dsec[i].start); diskSecs[2 * i + 1].snap(dsec[i].end) }
        diskBusy.snap(input.storage?.busy ?? 0); diskRd.snap(InstrumentsMapping.diskDensity(input.storage?.read)); diskWr.snap(InstrumentsMapping.diskDensity(input.storage?.write))
        for i in 0..<2 { if let r = InstrumentsMapping.fanRotor(input.cooling, i) { fanRpm[i].snap(r.rpm); fanEff[i].snap(r.effort); fanTgt[i].snap(r.target); fanRatio[i].snap(r.ratio) } }
        for c in allChips { c.alpha.snap(c.alive || c.isElse ? 1 : 0); c.x.snap(InstrumentsMapping.slotX(rank: c.rank))
            c.shareCPU.snap(InstrumentsMapping.share(c.cpu, of: totals.cpu)); c.shareMem.snap(InstrumentsMapping.share(c.mem, of: totals.mem)); c.shareNet.snap(InstrumentsMapping.share(c.net, of: totals.net)); c.shareGPU.snap(InstrumentsMapping.share(c.gpu, of: totals.gpu)) }
    }
    static func pressureZone(_ level: Int) -> Double { level >= 4 ? 2 : (level >= 2 ? 1 : 0) }

    // MARK: pointer

    public func setPointer(_ p: CGPoint?) {
        pointer = p
        if p != nil { lastMove = simT }
        if let p { ptrW = world(p) }
    }
    public func setHover(dial: DialKind?, chip: Chip?) { hoverDial = dial; hoverChip = dial == nil ? chip : nil }

    public func hitDial(_ w: (x: Double, y: Double)) -> DialKind? {
        var best: DialKind?, bd = 1e9
        for d in dials { let dd = hypot(w.x - d.cx, w.y - d.cy); if dd < d.R * 1.04 && dd < bd { bd = dd; best = d.kind } }
        return best
    }
    public func hitChip(_ w: (x: Double, y: Double)) -> Chip? {
        for c in shownChips.reversed() where c.alpha.x > 0.4 {
            if abs(w.x - c.x.x) <= Self.chipW / 2 && w.y >= Self.chipTop + c.dy - 4 && w.y <= Self.chipTop + c.dy + Self.chipH { return c }
        }
        return nil
    }
    public func dial(_ k: DialKind) -> Dial { dials[k.rawValue] }

    // MARK: step

    /// Advances everything by `dt`. `calm`: nil = Full (ambient motion), otherwise Calm with the 0...1 motion factor.
    public func step(dt: Double, calm: Double? = nil) {
        simT += dt
        let isCalm = calm != nil
        env = calm ?? 1
        flow += dt * env
        let t = InstrumentsMapping.dialTargets(input, netMax: netScale.x)
        netScale.step(to: netScaleTarget, omega: 3, dt: dt)
        // chips
        for c in allChips {
            let tx = InstrumentsMapping.slotX(rank: c.rank); if c.x.x == 0 { c.x.x = tx }
            c.x.step(to: tx, omega: 5.5, dt: dt)
            c.dy = InstrumentsMapping.laneOffset(velocity: c.x.v)
            c.alpha.step(to: c.alive || c.isElse ? 1 : 0, omega: 6, dt: dt)
            c.flash.step(to: 0, omega: 2.2, dt: dt)
            let hv = hoverChip === c
            c.emph.step(to: hoverChip != nil && !hv ? 0.5 : 1, omega: 7, dt: dt)
            let live = c.alive || c.isElse
            c.shareCPU.step(to: live ? InstrumentsMapping.share(c.cpu, of: totals.cpu) : 0, omega: 5, dt: dt)
            c.shareMem.step(to: live ? InstrumentsMapping.share(c.mem, of: totals.mem) : 0, omega: 5, dt: dt)
            c.shareNet.step(to: live ? InstrumentsMapping.share(c.net, of: totals.net) : 0, omega: 5, dt: dt)
            c.shareGPU.step(to: live ? InstrumentsMapping.share(c.gpu, of: totals.gpu) : 0, omega: 5, dt: dt)
        }
        chips.removeAll { !$0.alive && $0.alpha.x < 0.01 && $0.shareCPU.x < 0.002 && $0.shareMem.x < 0.002 && $0.shareNet.x < 0.002 && $0.shareGPU.x < 0.002 }
        // dials
        let tv = [t.cpu ?? 0, t.mem ?? 0, t.swap ?? 0, t.net ?? 0, t.gpu ?? 0], ts = [t.cpuSub ?? 0, t.memSub ?? 0, t.swapSub ?? 0, t.netSub ?? 0, t.gpuSub ?? 0]
        for i in 0..<5 {
            dials[i].val.step(to: clampD(tv[i], 0, 1.02), omega: 9, dt: dt)
            dials[i].sub.step(to: clampD(ts[i], 0, 1.02), omega: 9, dt: dt)
            dials[i].hov.step(to: hoverDial == dials[i].kind ? 1 : 0, omega: 8, dt: dt)
        }
        let ring = Self.ringLoads(input.coreLoads)
        for i in 0..<Self.ringTicks { cores[i].step(to: i < ring.count ? clampD(ring[i], 0, 1) : 0, omega: 12, dt: dt) }
        press.step(to: Self.pressureZone(input.pressureLevel), omega: 3.5, dt: dt)
        fa.step(to: t.memApp, omega: 9, dt: dt); fw.step(to: t.memWired, omega: 9, dt: dt); fc.step(to: t.memCompressed, omega: 9, dt: dt)
        nin.step(to: t.netIn, omega: 9, dt: dt); nout.step(to: t.netOut, omega: 9, dt: dt)
        linkW.step(to: t.swap ?? 0, omega: 5, dt: dt)
        fanVis.step(to: InstrumentsMapping.fanVisibility(input.cooling), omega: 3, dt: dt)
        for i in 0..<2 {
            let r = InstrumentsMapping.fanRotor(input.cooling, i)
            fanRpm[i].step(to: r?.rpm ?? 0, omega: 2.5, dt: dt); fanEff[i].step(to: r?.effort ?? 0, omega: 4, dt: dt)
            fanTgt[i].step(to: r?.target ?? 0, omega: 3, dt: dt); fanRatio[i].step(to: r?.ratio ?? 0, omega: 2.5, dt: dt)
            fanPhases[i] = FanMotion.advance(angle: fanPhases[i], rpm: fanRpm[i].x, dt: dt * env)
        }
        airPhase = (airPhase + dt * env * FanMotion.airSpeed(effort: fanEff[0].x)).truncatingRemainder(dividingBy: 100_000)
        // the disk: sector edges, the read / write streams and the slow turn
        let dk = input.storage
        let dsec = InstrumentsMapping.diskSectors(dk?.segments ?? [])
        diskVis.step(to: dk == nil ? 0 : 1, omega: 3, dt: dt)
        for i in 0..<8 { diskSecs[2 * i].step(to: dsec[i].start, omega: 6, dt: dt); diskSecs[2 * i + 1].step(to: dsec[i].end, omega: 6, dt: dt) }
        let dr = InstrumentsMapping.diskDensity(dk?.read), dw = InstrumentsMapping.diskDensity(dk?.write)
        diskBusy.step(to: dk?.busy ?? 0, omega: 3, dt: dt)
        diskRd.step(to: dr, omega: 3, dt: dt); diskWr.step(to: dw, omega: 3, dt: dt)
        diskSpin = (diskSpin + dt * env * 0.10).truncatingRemainder(dividingBy: 2 * Double.pi)
        diskPhR = (diskPhR + dt * env * (dr > 0 ? 0.3 + 0.8 * dr : 0)).truncatingRemainder(dividingBy: 1000)
        diskPhW = (diskPhW + dt * env * (dw > 0 ? 0.3 + 0.8 * dw : 0)).truncatingRemainder(dividingBy: 1000)
        // pointer, light
        let active = pointer != nil && simT - lastMove < 4
        pm.step(to: active ? 1 : 0, omega: 1.6, dt: dt)
        let sway = isCalm ? 0.0 : 1.0
        let idleP = (x: sin(simT * 0.21) * 0.35 * sway, y: cos(simT * 0.17) * 0.22 * sway)
        let pTx = pointer.map { clampD(($0.x - vw / 2) / (vw / 2), -1, 1) } ?? 0, pTy = pointer.map { clampD(($0.y - vh / 2) / (vh / 2), -1, 1) } ?? 0
        parX.step(to: mixD(idleP.x, pTx, pm.x), omega: 3, dt: dt); parY.step(to: mixD(idleP.y, pTy, pm.x), omega: 3, dt: dt)
        let idleL = isCalm ? (x: 300.0, y: 90.0) : (x: 640 + 520 * sin(simT * 0.23 + 0.8), y: 250 + 230 * cos(simT * 0.31) - 90)
        light = (mixD(idleL.x, ptrW.x, pm.x), mixD(idleL.y, ptrW.y, pm.x))
        // the background web follows the smoothed total CPU busy
        act.step(to: clampD(t.cpu ?? 0, 0, 1), omega: 1.2, dt: dt)
        net.step(dt: dt, activity: act.x, calm: isCalm)
        nt += dt * (isCalm ? 0.35 : 1) * (0.55 + 0.9 * act.x)
        // motion energy: Calm stops drawing when this is small
        var m = 0.0
        for d in dials { m += abs(d.val.v) + abs(d.sub.v) + abs(d.hov.v) }
        for c in allChips { m += abs(c.x.v) * 0.02 + abs(c.alpha.v) + abs(c.emph.v) + abs(c.shareCPU.v) * 3 + abs(c.shareMem.v) * 3 + abs(c.shareNet.v) * 3 + abs(c.shareGPU.v) * 3 + c.flash.x }
        m += abs(diskVis.v) + abs(diskBusy.v) * 0.01 + abs(diskRd.v) + abs(diskWr.v) + diskSecs.reduce(0) { $0 + abs($1.v) }
        m += abs(fanVis.v) + abs(fanEff[0].v) + abs(fanEff[1].v) + abs(fanRpm[0].v) * 0.001 + (input.cooling?.hasFans == true ? 0.3 : 0)
        m += abs(pm.v) + abs(parX.v) + abs(parY.v) + cores.reduce(0) { $0 + abs($1.v) } * 0.3 + abs(press.v) + abs(fa.v) + abs(nin.v) + abs(netScale.v) * 1e-6
        // Full's steady ambient flow is not "moving": the display link drops to its idle rate (about 30 fps) once the springs rest.
        // Calm counts its fading flow (env) so it keeps drawing until the flow has eased out.
        energy = m + (isCalm ? env * 0.5 : 0)
    }

    /// Jumps every spring to its target (Still: one finished frame per sample). The background web advances a little so it is not blank.
    public func settle() {
        snapTargets(InstrumentsMapping.dialTargets(input, netMax: netScaleTarget))
        netScale.snap(netScaleTarget)
        for _ in 0..<6 { net.step(dt: 0.25, activity: act.x, calm: false) }
        for c in allChips { c.dy = 0; c.flash.snap(0); c.emph.snap(hoverChip != nil && hoverChip !== c ? 0.5 : 1) }
        for i in 0..<5 { dials[i].hov.snap(hoverDial == dials[i].kind ? 1 : 0) }
        chips.removeAll { !$0.alive }
        energy = 0; env = 0
    }

    public var settled: Bool { energy < 0.02 }
    /// True while something the user does keeps the picture moving (pointer recently moved, a hover easing in).
    public var interactive: Bool { pointer != nil && simT - lastMove < 1.0 }

    // MARK: draw data

    public var calmFlowTime: Double { flow }
    /// U: a = res.x res.y dpr K | b = vc.x vc.y par.x par.y | c = flow nt time grain | d = light.x light.y bloom 0
    public func uniforms(width: Int, height: Int, grain: Float) -> [Float] {
        let s = Double(width) / max(vw, 1)
        return [Float(width), Float(height), Float(s), Float(K),
                Float(vw / 2), Float(vh / 2), Float(parX.x), Float(parY.x),
                Float(flow), Float(nt), Float(simT), grain,
                Float(light.x), Float(light.y), 0.13, 0]
    }

    /// FanU for the shader (5 float4):
    ///   f0 = centre.x centre.y rotorR visibility | f1 = separation, rotors (1|2), air phase, effort (busiest) | f2 = tint rgb, 0
    ///   f3, f4 = per rotor: angle, effort, blur (blade pitches), target effort.
    /// nil when there is nothing to draw (no fans, or the module has faded out).
    public func fanUniforms() -> [Float]? {
        guard let cool = input.cooling, cool.hasFans, fanVis.x > 0.004 else { return nil }
        let c = InstrumentsMapping.fanCentre, tint = InstrumentsMapping.fanTint(cool), n = InstrumentsMapping.fanCount(cool)
        func rotor(_ i: Int) -> [Float] {
            [Float(fanPhases[i]), Float(clampD(fanEff[i].x, 0, 1)), Float(FanMotion.blurPitches(ratioOfMax: fanRatio[i].x)), Float(clampD(fanTgt[i].x, 0, 1))]
        }
        return [Float(c.x), Float(c.y), Float(InstrumentsMapping.fanR), Float(clampD(fanVis.x, 0, 1)),
                Float(n == 2 ? InstrumentsMapping.fanSep : 0), Float(n), Float(airPhase), Float(clampD(fanEff[0].x, 0, 1)),
                Float(tint.x), Float(tint.y), Float(tint.z), 0] + rotor(0) + rotor(n == 2 ? 1 : 0)
    }
    /// DiskU for the shader: the Storage disc's flat float array (see DiscShaders), centre and radius in render pixels; nil when the disk is not read.
    ///  0 resX 1 resY 2 centreX 3 centreY 4 radius 5 time 6 spin 8 phaseRead 9 phaseWrite 10 densityRead 11 densityWrite 14 px per point 15 visibility
    ///  16+4i sector i (start, end) 48+4i colour i 112 read rgb 116 write rgb.
    public func diskUniforms(width: Int, height: Int) -> [Float]? {
        guard input.storage != nil, diskVis.x > 0.004 else { return nil }
        let s = Double(width) / max(vw, 1), c = InstrumentsMapping.diskCentre, p = screen(c.x, c.y)
        var u = [Float](repeating: 0, count: 128)
        u[0] = Float(width); u[1] = Float(height); u[2] = Float(p.x * s); u[3] = Float(p.y * s); u[4] = Float(InstrumentsMapping.diskR * K * s)
        u[5] = Float(simT); u[6] = Float(diskSpin); u[7] = 1; u[8] = Float(diskPhR); u[9] = Float(diskPhW)
        u[10] = Float(clampD(diskRd.x, 0, 1)); u[11] = Float(clampD(diskWr.x, 0, 1)); u[12] = -1; u[13] = -1; u[14] = Float(s); u[15] = Float(clampD(diskVis.x, 0, 1))
        for i in 0..<8 {
            u[16 + 4 * i] = Float(diskSecs[2 * i].x); u[17 + 4 * i] = Float(max(diskSecs[2 * i + 1].x, diskSecs[2 * i].x))
            let col = InstrumentsMapping.diskColours[i]; u[48 + 4 * i] = col.x; u[49 + 4 * i] = col.y; u[50 + 4 * i] = col.z
        }
        let r = InstrumentsMapping.diskReadRGB, w = InstrumentsMapping.diskWriteRGB
        // pressure ring: share busy 0...1 (-1 = not read) and its colour
        if let b = input.storage?.busy { let c = DiskBusy.rgb(b); u[120] = Float(clampD(diskBusy.x, 0, 100) / 100); u[121] = Float(c.r); u[122] = Float(c.g); u[123] = Float(c.b) } else { u[120] = -1 }
        u[112] = r.x; u[113] = r.y; u[114] = r.z; u[116] = w.x; u[117] = w.y; u[118] = w.z
        return u
    }

    /// True when the pointer (design space) is over the fan module.
    public func hitFan(_ w: (x: Double, y: Double)) -> Bool {
        guard input.cooling?.hasFans == true, fanVis.x > 0.2 else { return false }
        let c = InstrumentsMapping.fanCentre, sep = InstrumentsMapping.fanCount(input.cooling) == 2 ? InstrumentsMapping.fanSep : 0
        let dx = abs(w.x - c.x) - sep
        return hypot(max(dx, 0), w.y - c.y) < InstrumentsMapping.fanHousing + 4
    }
    public var fanVisible: Double { fanVis.x }

    // fibres
    public static let maxFibres = 400
    public private(set) var fibres = [Float](repeating: 0, count: 400 * 16)
    public private(set) var fibreCount = 0, woven = 0
    public private(set) var fibreOrder: [Int] = []
    /// DialU: d0[5] d1[5] d2[5] seg[40] port[40] cores[8] theme[5], float4 each.
    public private(set) var dialUniforms = [Float](repeating: 0, count: (5 + 5 + 5 + 40 + 40 + 8 + 5) * 4)
    private var substrate: [(Float, Float, Float, Float)] = InstrumentsScene.makeSubstrate(x0: -20, x1: 1300)
    private var fibRun = [Float](repeating: 0, count: 400)

    static func makeSubstrate(x0: Double, x1: Double) -> [(Float, Float, Float, Float)] {
        var sd = 11
        func rnd() -> Double { sd = (sd * 16807) % 2147483647; return Double(sd) / 2147483647 }
        let dirs: [(Double, Double)] = [(1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0), (-1, -1), (0, -1), (1, -1)].map { let l = hypot($0.0, $0.1); return ($0.0 / l, $0.1 / l) }
        var out: [(Float, Float, Float, Float)] = []
        let wide = x1 - x0
        let traces = Int(34 * min(1.6, max(0.7, wide / 1280)))
        for _ in 0..<traces {
            var x = x0 + 20 + rnd() * (wide - 40), y = 160 + rnd() * 470; var di = Int(rnd() * 8) % 8
            for _ in 0..<(4 + Int(rnd() * 3)) {
                let len = 28 + rnd() * 90; let nx = x + dirs[di].0 * len, ny = y + dirs[di].1 * len
                if nx < x0 || nx > x1 || ny < 110 || ny > 640 { break }
                out.append((Float(x), Float(y), Float(nx), Float(ny))); x = nx; y = ny; di = (di + (rnd() < 0.5 ? 1 : 7)) % 8
            }
        }
        return out
    }

    private func portAngle(_ x: Double) -> Double { Double.pi / 2 + (640 - x) / 580 * 0.5 }

    /// Fills `fibres`, `dialUniforms`; call once per drawn frame.
    public func buildFibres() {
        var n = 0
        let hv = hoverDial, hc = hoverChip
        func put(_ p0: (Double, Double), _ p1: (Double, Double), _ p2: (Double, Double), _ p3: (Double, Double), w: Double, inten: Double, phase: Double, kind: Double, col: SIMD3<Double>) {
            guard n < Self.maxFibres - 1 else { return }
            let o = n * 16
            fibres[o] = Float(p0.0); fibres[o + 1] = Float(p0.1); fibres[o + 2] = Float(p1.0); fibres[o + 3] = Float(p1.1)
            fibres[o + 4] = Float(p2.0); fibres[o + 5] = Float(p2.1); fibres[o + 6] = Float(p3.0); fibres[o + 7] = Float(p3.1)
            fibres[o + 8] = Float(w); fibres[o + 9] = Float(inten); fibres[o + 10] = Float(phase); fibres[o + 11] = Float(kind)
            fibres[o + 12] = Float(col.x); fibres[o + 13] = Float(col.y); fibres[o + 14] = Float(col.z); fibres[o + 15] = 1
            fibRun[n] = Float(abs(p0.0 - p3.0)) + (kind > 0.5 ? 9999 : 0); n += 1
        }
        let all = allChips
        // dial tables
        let D0 = 0, D1 = 20, D2 = 40, SEG = 60, PORT = 60 + 160, CORES = 60 + 320, THEME = 60 + 320 + 32
        for i in 0..<(5 * 8) { for j in 0..<4 { dialUniforms[SEG + i * 4 + j] = j == 3 ? 1.01 : 0; dialUniforms[PORT + i * 4 + j] = 0 } }
        for (i, d) in dials.enumerated() {
            dialUniforms[D0 + i * 4] = Float(d.cx); dialUniforms[D0 + i * 4 + 1] = Float(d.cy); dialUniforms[D0 + i * 4 + 2] = Float(d.R); dialUniforms[D0 + i * 4 + 3] = Float(d.type)
            dialUniforms[D1 + i * 4] = Float(clampD(d.val.x, 0, 1.02)); dialUniforms[D1 + i * 4 + 1] = Float(clampD(d.sub.x, 0, 1.02)); dialUniforms[D1 + i * 4 + 2] = Float(d.hov.x); dialUniforms[D1 + i * 4 + 3] = 1
            var d2: [Float] = [0, 0, 0, 0]
            if d.kind == .mem { d2 = [Float(press.x), Float(fa.x), Float(fw.x), Float(fc.x)] } else if d.kind == .net { d2 = [0, Float(nin.x), Float(nout.x), 0] }
            for j in 0..<4 { dialUniforms[D2 + i * 4 + j] = d2[j] }
            dialUniforms[THEME + i * 4] = d.theme.x; dialUniforms[THEME + i * 4 + 1] = d.theme.y; dialUniforms[THEME + i * 4 + 2] = d.theme.z
            dialUniforms[THEME + i * 4 + 3] = Float(min(Self.ringTicks, max(input.coresTotal, input.coreLoads.count, 1)))
        }
        for i in 0..<32 { dialUniforms[CORES + i] = Float(clampD(cores[i].x, 0, 1)) }
        for d in dials {
            let base = SEG + d.type * 32
            if d.kind == .swap { dialUniforms[base] = d.theme.x * 0.9; dialUniforms[base + 1] = d.theme.y * 0.9; dialUniforms[base + 2] = d.theme.z * 0.9; continue }
            let sums = all.reduce(0.0) { $0 + max(0, $1.share(d.kind).x) }
            let bySlot = all.sorted { $0.slot < $1.slot }
            var cum = 0.0
            var set = [Bool](repeating: false, count: 8)
            for c in bySlot {
                let sh = max(0, c.share(d.kind).x)
                cum += sums > 1e-9 ? sh / sums : 0
                let mult = c.emph.x * (1 + c.flash.x * 0.8) * (hc === c ? 1.25 : 1)
                let o = base + c.slot * 4
                dialUniforms[o] = Float(c.color.x * mult); dialUniforms[o + 1] = Float(c.color.y * mult); dialUniforms[o + 2] = Float(c.color.z * mult); dialUniforms[o + 3] = Float(min(cum, 1))
                set[c.slot] = true
            }
            var run = 0.0
            for k in 0..<8 { let o = base + k * 4 + 3; if !set[k] { dialUniforms[o] = Float(min(1, run)) } else { run = Double(dialUniforms[o]) } }
            let e = InstrumentsMapping.elseColor
            dialUniforms[base + 28] = Float(e.r); dialUniforms[base + 29] = Float(e.g); dialUniforms[base + 30] = Float(e.b); dialUniforms[base + 31] = 1.01
        }
        // fibres: one per chip per dial (CPU, GPU, memory, network)
        let kinds: [DialKind] = [.cpu, .mem, .net, .gpu]
        let soff: [DialKind: Double] = [.net: -60, .cpu: -20, .gpu: 20, .mem: 60]
        for c in all {
            for kd in kinds {
                let d = dial(kd); let sh = max(0, c.share(kd).x); let al = clampD(c.alpha.x, 0, 1)
                if sh * al < 0.003 { continue }
                let w = min(5, 0.8 + 7 * sh)
                let dh = hv != nil ? (hv == kd ? 1.45 : 0.55) : 1
                let inten = (0.30 + 0.95 * min(1, sh * 4)) * c.emph.x * al * (1 + c.flash.x * 1.6) * dh * (hc === c ? 1.3 : 1) * (c.isElse ? 0.55 : 1)
                let S = (c.x.x + soff[kd]! * (c.isElse ? 0.8 : 1), Self.chipTop + 2 + c.dy)
                let ang = portAngle(c.x.x); let dir = (cos(ang), sin(ang))
                let Pp = (d.cx + dir.0 * d.R * 0.97, d.cy + dir.1 * d.R * 0.97)
                let span = max(80, S.1 - Pp.1); let h1 = span * 0.62
                put(S, (S.0, S.1 - h1), (Pp.0 + dir.0 * h1, Pp.1 + dir.1 * h1), Pp, w: w, inten: inten * mixD(0.4, 1, clampD((sh - 0.01) / 0.04, 0, 1)),
                    phase: hashD(Double(c.slot) * 3 + Double(d.type) * 1.7), kind: 0, col: c.color)
                let pl = min(1, 0.15 + sh * 3.5) * c.emph.x * al * (1 + c.flash.x) * dh
                let pi = PORT + (d.type * 8 + c.slot) * 4
                dialUniforms[pi] = Float(ang); dialUniforms[pi + 1] = Float(c.color.x * pl); dialUniforms[pi + 2] = Float(c.color.y * pl); dialUniforms[pi + 3] = Float(c.color.z * pl)
            }
        }
        // memory -> swap bridge: thickness = how full swap is
        do {
            let m = dial(.mem), sw = dial(.swap); let a1 = 0.88, a2 = Double.pi - 0.88
            let p0 = (m.cx + cos(a1) * m.R * 0.97, m.cy + sin(a1) * m.R * 0.97), p3 = (sw.cx + cos(a2) * sw.R * 0.97, sw.cy + sin(a2) * sw.R * 0.97)
            let sf = clampD(linkW.x, 0, 1)
            let dh = hv != nil ? (hv == .mem || hv == .swap ? 1.5 : 0.55) : 1.0
            let lc = SIMD3(0.86, 0.55, 0.78); let inten = (0.5 + 0.7 * sf) * dh
            put(p0, (p0.0 + 40, p0.1 + 150), (p3.0 - 40, p3.1 + 150), p3, w: 1.2 + 6 * sf, inten: inten, phase: 0.37, kind: 0, col: lc)
            for (dd, a) in [(m, a1), (sw, a2)] {
                let pi = PORT + (dd.type * 8 + 7) * 4
                dialUniforms[pi] = Float(a); dialUniforms[pi + 1] = Float(lc.x * 0.5 * inten); dialUniforms[pi + 2] = Float(lc.y * 0.5 * inten); dialUniforms[pi + 3] = Float(lc.z * 0.5 * inten)
            }
        }
        woven = n
        fibreOrder = (0..<n).sorted { fibRun[$0] > fibRun[$1] }
        for (i, sg) in substrate.enumerated() {
            let a = (Double(sg.0), Double(sg.1)), b = (Double(sg.2), Double(sg.3))
            put(a, (a.0 + (b.0 - a.0) / 3, a.1 + (b.1 - a.1) / 3), (a.0 + (b.0 - a.0) * 2 / 3, a.1 + (b.1 - a.1) * 2 / 3), b,
                w: 0.9, inten: (0.55 + 0.25 * sin(simT * 0.3 + Double(i))) * 0.12, phase: hashD(Double(i)), kind: 1, col: SIMD3(0.45, 0.6, 1.0))
        }
        fibreCount = n
    }

    public var netNodes: [Float] = [], netLinks: [Float] = []
    public var nodeCount: Int { net.nodes.count }
    public var linkCount: Int { net.links.count }
    public func fillNet() { net.fill(nodeBuf: &netNodes, linkBuf: &netLinks) }
    public var netStats: (fired: Int, launched: Int, reformed: Int) { (net.firedCount, net.launched, net.reformed) }
    public var activity: Double { act.x }

    /// Bokeh points (static): x y size parallax | r g b phase, two float4 per point.
    static let bokeh: [Float] = {
        var out: [Float] = []
        let nb = 64
        for i in 0..<nb {
            func h(_ k: Double) -> Double { hashD(Double(i) * 7.31 + k * 3.7) }
            let far = i < nb - 6
            out += [Float(h(1) * 1400 - 60), Float(h(2) * 780 - 30), Float(far ? 14 + h(3) * 70 : 180 + h(3) * 160), Float((h(4) - 0.5) * (far ? 90 : -160))]
            let cc: [Double] = h(5) < 0.5 ? [0.35, 0.55, 1.0] : (h(5) < 0.75 ? [0.3, 0.9, 0.9] : [1.0, 0.6, 0.35])
            let a = far ? 0.006 + h(6) * 0.012 : 0.003 + h(6) * 0.004
            out += [Float(cc[0] * a), Float(cc[1] * a), Float(cc[2] * a), Float(h(7))]
        }
        return out
    }()

    // MARK: values for the overlay
    public var pressureZone: Double { press.x }
    public var parallax: (x: Double, y: Double) { (parX.x, parY.x) }
}
