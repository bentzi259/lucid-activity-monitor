import AppKit
import LucidCore
import LucidDesign

/// The hero views, seen by the Wow layer: each conformance only forwards to the hit test and the hover the view already has.

enum WowProject {
    /// The Storage / CPU / GPU camera (the same maths as StorageDiscMap.unproject, inverted): a platter-space point to a screen point.
    static func disc(_ p: SIMD3<Double>, centre: CGPoint, R: Double, elev: Double = StorageDiscMap.elev, camD cd: Double = StorageDiscMap.camD) -> CGPoint {
        let se = sin(elev), ce = cos(elev)
        let v = SIMD3(p.x, p.y - cd * se, p.z - cd * ce)
        let dep = -se * v.y - ce * v.z, up = ce * v.y - se * v.z
        let f = R * cd
        return CGPoint(x: centre.x + v.x * f / dep, y: centre.y - up * f / dep)
    }
    static func frac(_ p: CGPoint, _ size: CGSize) -> CGPoint { CGPoint(x: p.x / max(1, size.width), y: p.y / max(1, size.height)) }
}

extension CPUHeroView: WowSceneView {
    func wowHit(at p: NSPoint) -> WowHit? { slot(at: p).map { WowHit(slot: $0) } }
    func wowLight(_ slot: Int?) { setHovered(slot) }
    func wowWake(_ seconds: Double) { wake(seconds) }
    func wowFocus(_ slot: Int) -> CGPoint? {
        let z = wow.cam.zoom
        let centre = wow.cam.zoom == 1 ? discCentre : CPUGeometry.disc(bounds.size).centre
        var p: SIMD3<Double>
        if slot >= Self.coreSlot, slot - Self.coreSlot < layout.cores.count { let c = layout.cores[slot - Self.coreSlot]; p = [c.x, CPULayout.labelY, c.z] }
        else if slot < layout.clusters.count { let c = layout.clusters[slot]; p = [(c.x0 + c.x1) / 2, 0.06, (c.z0 + c.l2z1) / 2] }
        else { return nil }
        return WowProject.frac(WowProject.disc(p, centre: centre, R: Double(discRadius / z), elev: CPUGeometry.elev, camD: CPUGeometry.camD), bounds.size)
    }
}

extension GPUHeroView: WowSceneView {
    func wowHit(at p: NSPoint) -> WowHit? { slot(at: p).map { WowHit(slot: $0) } }
    func wowLight(_ slot: Int?) { setHovered(slot) }
    func wowWake(_ seconds: Double) { wake(seconds) }
    func wowFocus(_ slot: Int) -> CGPoint? {
        let n = sheets.count
        guard slot < n else { return nil }
        let z = wow.cam.zoom
        let cx = -0.06 + 0.035 * (Double(slot) - 0.5 * Double(n - 1))
        return WowProject.frac(WowProject.disc([cx, Self.sheetY(slot, n, 0), 0.18], centre: CGPoint(x: bounds.midX, y: bounds.height * 0.64), R: Double(discRadius / z)), bounds.size)
    }
}

extension HeroMetalView: WowSceneView {
    func wowHit(at p: NSPoint) -> WowHit? { slot(at: p).map { WowHit(slot: $0) } }
    func wowLight(_ slot: Int?) { setHovered(slot) }
    func wowWake(_ seconds: Double) { wake(seconds) }
    func wowFocus(_ slot: Int) -> CGPoint? {
        guard let a = scene.anchors().first(where: { $0.slot == slot }), wow.cam.zoom == 1 else { return nil }
        let g = scene.geometry(size: bounds.size)
        return WowProject.frac(HeroCamera.project(a.p, centre: g.ctr, R: g.R), bounds.size)
    }
}

extension MemoryHeroView: WowSceneView {
    func wowHit(at p: NSPoint) -> WowHit? { kind(at: p).map { WowHit(slot: $0) } }
    func wowLight(_ slot: Int?) { setHovered(slot) }
    func wowWake(_ seconds: Double) { wake(seconds) }
    func wowFocus(_ slot: Int) -> CGPoint? {
        guard wow.cam.zoom == 1, let b = currentBoxes().first(where: { Int($0.kind) == slot }) else { return nil }
        let o = MNHeroCam.project(SIMD3<Double>(Double(b.c.x), Double(b.c.y), Double(b.c.z)), R: Double(R))
        return WowProject.frac(CGPoint(x: centre.x + o.x, y: centre.y + o.y), bounds.size)
    }
}

/// Network: the scene's things are the link itself (waves or cable), this Mac and the router; the legend's app slots are lit from the table.
enum WowNetSlot { static let link = 100, mac = 101, router = 102 }
extension NetworkHeroView: WowSceneView {
    func wowHit(at p: NSPoint) -> WowHit? {
        func at(_ w: SIMD3<Double>) -> CGPoint { let o = MNHeroCam.project(w, R: Double(R)); return CGPoint(x: centre.x + o.x, y: centre.y + o.y) }
        func near(_ w: SIMD3<Double>, _ r: Double) -> Bool { let s = at(w); return hypot(Double(s.x - p.x), Double(s.y - p.y)) <= r * Double(R) / 100 }
        if near([-0.82, 0.12, 0.14], 36) { return WowHit(slot: WowNetSlot.mac) }
        if near([0.92, 0.12, -0.12], 28) { return WowHit(slot: WowNetSlot.router) }
        if near([0.05, 0.1, 0.30], 30) || near([-0.25, 0.1, 0.25], 20) || near([0.35, 0.1, 0.25], 20) { return WowHit(slot: WowNetSlot.link) }
        for c in NetworkHeroMap.cablePoints where near(SIMD3(Double(c.x), Double(c.y), Double(c.z)), 12) { return WowHit(slot: WowNetSlot.link) }
        return nil
    }
    func wowLight(_ slot: Int?) { setHovered(slot.flatMap { $0 < NetworkHeroMap.slots ? $0 : nil }) }
    func wowWake(_ seconds: Double) { wake(seconds) }
    func wowFocus(_ slot: Int) -> CGPoint? { nil }
}

extension APSceneView: WowSceneView {
    func wowHit(at p: NSPoint) -> WowHit? {
        if let r = self as? APRootView { return r.pickID(at: p).flatMap { id in r.domains[id].map { WowHit(slot: $0.rawValue, rowID: id) } } }
        return hoverKey(at: p).map { WowHit(slot: $0, rowID: pickID(at: p)) }
    }
    func wowLight(_ slot: Int?) { setHovered(slot) }
    func wowWake(_ seconds: Double) { wake(seconds) }
    func wowFocus(_ slot: Int) -> CGPoint? {
        guard wow.cam.zoom == 1, self is APCityView, let b = currentBoxes().first(where: { Int($0.kind) == slot }) else { return nil }
        let w = project(SIMD3<Double>(Double(b.c.x), Double(b.c.y), Double(b.c.z)))
        return WowProject.frac(w, bounds.size)
    }
}

extension StorageDiscView: WowSceneView {
    func wowHit(at p: NSPoint) -> WowHit? { kind(at: p).flatMap { StorageDiscMap.kinds.firstIndex(of: $0) }.map { WowHit(slot: $0) } }
    func wowLight(_ slot: Int?) { setHovered(slot.flatMap { $0 < StorageDiscMap.kinds.count ? StorageDiscMap.kinds[$0] : nil }) }
    func wowWake(_ seconds: Double) { wake(seconds) }
    func wowFocus(_ slot: Int) -> CGPoint? { nil }
}
