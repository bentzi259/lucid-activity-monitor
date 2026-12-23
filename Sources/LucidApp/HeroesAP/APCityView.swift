import AppKit
import simd
import LucidCore
import LucidDesign

/// The Apps hero: a glass city. Footprint = memory, height = CPU cores, satellites = helper processes, a spotlight on the heaviest.
@MainActor
final class APCityView: APSceneView {
    struct Tower { var app: APApp; var rank: Int; var x: Float, z: Float, half: Float, h: Float; var t: APCityMap.Place }
    private(set) var towers: [Tower] = []
    private(set) var blocks: [APCityMap.Place] = [], blockCur: [APCityMap.Place] = []
    private var moving = false
    private let callout = NSTextField(labelWithString: "")
    override var labelViews: [NSTextField] { [callout] }

    override init() {
        super.init()
        callout.font = .monospacedSystemFont(ofSize: 11.5, weight: .semibold); callout.isBezeled = false; callout.drawsBackground = false
        addSubview(callout); startGPU()
    }
    required init?(coder: NSCoder) { fatalError() }

    func set(_ apps: [APApp], animated: Bool = true) {
        let places = APCityMap.towerPlaces(apps)
        let old = Dictionary(towers.map { ($0.app.id, $0) }, uniquingKeysWith: { a, _ in a })
        towers = apps.prefix(APCityMap.maxTowers).enumerated().map { (i, a) in
            let p = places[i]
            if animated, let o = old[a.id] { return Tower(app: a, rank: i, x: o.x, z: o.z, half: o.half, h: o.h, t: p) }
            return Tower(app: a, rank: i, x: p.x, z: p.z, half: animated ? p.half : p.half, h: animated ? 0.01 : p.h, t: p)
        }
        blocks = APCityMap.blocks(apps)
        if !animated || blockCur.count != blocks.count { blockCur = blocks }
        if !animated { settleScene() }
        updateBeam(); rebuild(); refreshTheme(); sampled(flow: true)
    }
    func towerRank(id: String) -> Int? { towers.first { $0.app.id == id }?.rank }
    override func refreshTheme() {
        let c = dark ? NSColor(white: 1, alpha: 0.8) : NSColor(white: 0, alpha: 0.65)
        callout.setColor(c); updateCallout()
    }
    private func updateCallout() {
        guard let t = towers.first else { if callout.setText("") { needsLayout = true }; return }
        if callout.setAttributed(NSAttributedString(string: "HEAVIEST \u{00B7} \(t.app.name)", attributes: [.font: callout.font!, .foregroundColor: callout.textColor ?? .white, .kern: 1.2])) { needsLayout = true }
    }
    override func layout() {
        super.layout()
        callout.sizeToFit()
        if let t = towers.first {
            let p = project([Double(t.x) - 0.5, Double(t.h) + 1.35, Double(t.z) - 0.33])
            // The scene view reaches up to the card's top edge (and past it, faded): keep the callout inside the card body, below the
            // label row, so it can never sit on the card border.
            let top = HeroMetrics.chromeTop + 6
            callout.setFrameOrigin(NSPoint(x: min(max(20, p.x - callout.frame.width / 2), max(20, bounds.width - callout.frame.width - 20)), y: min(max(top, p.y), max(top, bounds.height - HeroMetrics.chromeBottom - callout.frame.height - 6))))
        }
        callout.isHidden = bounds.width < 800 || towers.isEmpty
    }
    private func updateBeam() {
        if let t = towers.first { beam = (SIMD3(t.t.x, t.t.h, t.t.z), APCityMap.tint(rank: 0), 1) } else { beam = nil }
    }

    override func hoverChanged() { }
    override func currentBoxes() -> [MNHeroBox] {
        var out: [MNHeroBox] = []
        for t in towers {
            let tint = APCityMap.tint(rank: t.rank), h = max(0.02, t.h)
            out.append(MNHeroBox(c: [t.x, h / 2, t.z], h: [t.half, h / 2, t.half], rgb: tint, alpha: dark ? 0.56 : 0.50, glow: 0.10 + (t.rank == 0 ? 0.12 : 0), kind: Float(t.rank), style: t.rank < APCityMap.maxCores ? 3 : 0))
        }
        for t in towers.prefix(APCityMap.maxCores) {
            let h = max(0.02, t.h)
            out.append(MNHeroBox(c: [t.x, h * 0.48, t.z], h: [t.half * 0.28, h * 0.46, t.half * 0.28], rgb: APCityMap.tint(rank: t.rank), alpha: 0.85, glow: 0.32, kind: Float(t.rank), style: 6))
        }
        for b in blockCur { out.append(MNHeroBox(c: [b.x, b.h / 2, b.z], h: [b.half, b.h / 2, b.half], rgb: APCityMap.pale, alpha: dark ? 0.50 : 0.46, glow: 0.04, kind: -1, style: 0)) }
        return Array(out.prefix(MNHeroCam.maxBoxes))
    }
    override func hoverKey(at p: NSPoint) -> Int? {
        let r = MNHeroCam.ray(dx: Double(p.x - centre.x), dy: Double(p.y - centre.y), R: Double(R), elev: Self.elev)
        var best: (Double, Int)?
        for b in currentBoxes() where b.kind >= 0 { if let t = MNHeroCam.hit(b, o: r.o, d: r.d), best == nil || t < best!.0 { best = (t, Int(b.kind)) } }
        return best?.1
    }
    override func pickID(at p: NSPoint) -> String? { hoverKey(at: p).flatMap { k in towers.first { $0.rank == k }?.app.id } }

    /// Satellite links: tower top -> helper cube, with a light pulse that travels along it.
    private func rebuild() {
        var d: [Float] = []; d.reserveCapacity(towers.count * 9 * 12)
        for t in towers {
            let tint = APCityMap.tint(rank: t.rank)
            let dim: Float = hovered.map { $0 == t.rank ? 1.0 : 0.35 } ?? 1.0
            let place = APCityMap.Place(x: t.x, z: t.z, half: t.half, h: t.h)
            for s in APCityMap.satellites(t.app, at: place) {
                d += [t.x, max(0.03, t.h), t.z, s.x, s.y, s.z, tint.x, tint.y, tint.z, 0.42 * dim * (t.rank == 0 ? 1.5 : 1), t.rank < 6 ? 1 : 0.6, s.size * dim]
            }
        }
        recordData = d; recordCount = d.count / 12; recordsDirty = true
    }

    override func settleScene() {
        super.settleScene()
        for i in towers.indices { towers[i].x = towers[i].t.x; towers[i].z = towers[i].t.z; towers[i].half = towers[i].t.half; towers[i].h = towers[i].t.h }
        blockCur = blocks; moving = false; rebuild()
    }
    override var sceneAnimating: Bool { moving || abs(hovS - (hovered == nil ? 0 : 1)) > 0.004 }
    /// Moves `a` towards `b`; snaps when closer than `Self.epsilon` (a float compare never gets exactly equal). True while still moving.
    nonisolated static let epsilon: Float = 1e-3
    nonisolated static func approach(_ a: inout Float, to b: Float, by e: Float) -> Bool {
        a += (b - a) * e
        if abs(b - a) < epsilon { a = b; return false }
        return true
    }
    nonisolated static func settled(_ a: [APCityMap.Place], _ b: [APCityMap.Place]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs($0.x - $1.x) < epsilon && abs($0.z - $1.z) < epsilon && abs($0.half - $1.half) < epsilon && abs($0.h - $1.h) < epsilon }
    }
    override func stepScene(dt: Double, ambient: Double) {
        super.stepScene(dt: dt, ambient: ambient)
        guard moving || towers.contains(where: { abs($0.h - $0.t.h) > Self.epsilon || abs($0.x - $0.t.x) > Self.epsilon || abs($0.z - $0.t.z) > Self.epsilon || abs($0.half - $0.t.half) > Self.epsilon }) || !Self.settled(blockCur, blocks) else { return }
        let e = Float(min(1, dt * 2.8)); var m = false
        for i in towers.indices {
            let t = towers[i].t
            let a = Self.approach(&towers[i].x, to: t.x, by: e), b = Self.approach(&towers[i].z, to: t.z, by: e)
            let c = Self.approach(&towers[i].half, to: t.half, by: e), d = Self.approach(&towers[i].h, to: t.h, by: e)
            if a || b || c || d { m = true }
        }
        for i in blockCur.indices where i < blocks.count {
            let a = Self.approach(&blockCur[i].x, to: blocks[i].x, by: e), b = Self.approach(&blockCur[i].z, to: blocks[i].z, by: e)
            let c = Self.approach(&blockCur[i].half, to: blocks[i].half, by: e), d = Self.approach(&blockCur[i].h, to: blocks[i].h, by: e)
            if a || b || c || d { m = true }
        }
        moving = m; rebuild()
    }
}
