import Foundation
import LucidCosmos

/// The background neural web: crisp dots, fine links, signals that travel along links and make nodes fire, links that slowly
/// fade and re-form. Pure decoration (never labelled as data); the firing rate follows the spring-smoothed total CPU busy.
/// Positions are in design space (1280 x 720 around the centre).
struct InstrumentsNet {
    struct Node {
        var x: Float, y: Float, size: Float, depth: Float, ph: Float
        var c: SIMD3<Float>, amp: Float
        var fire: Float = 0
        var nb: [Int] = []
    }
    struct Link {
        var a: Int, b: Int, layer: Int
        var life = Spring(0)
        var target: Double
        var timer: Double
        var sig: Double = -1
        var dir: Double = 1
        var str: Double = 0
        var seed: Double
    }
    var nodes: [Node] = []
    var links: [Link] = []
    private var rng: UInt64
    private var nSig = 0
    private(set) var extent: (x0: Double, x1: Double, y0: Double, y1: Double)
    /// Counters (tests): nodes that flashed, signals launched, links that re-formed.
    private(set) var firedCount = 0
    private(set) var launched = 0
    private(set) var reformed = 0

    private mutating func rnd() -> Double { rng = (rng &* 16807) % 2147483647; return Double(rng) / 2147483647 }

    init(seed: UInt64 = 4242, extent e: (x0: Double, x1: Double, y0: Double, y1: Double) = (-20, 1300, 30, 710)) {
        rng = seed; extent = e
        let area = (e.x1 - e.x0) * (e.y1 - e.y0) / (1320 * 680)
        let density = min(1.6, max(0.6, area))
        let layers: [(n: Int, size: Float, depth: Float, link: Double, amp: Float)] = [
            (Int(36 * density), 4.2, -0.7, 230, 0.55), (Int(52 * density), 3.2, -0.15, 170, 0.8), (Int(50 * density), 2.6, 0.4, 140, 1.0)]
        let cols: [SIMD3<Float>] = [[0.34, 0.52, 1.0], [0.46, 0.44, 1.0], [0.28, 0.80, 0.98]]
        for (li, L) in layers.enumerated() {
            let base = nodes.count
            for _ in 0..<L.n {
                let c = cols[Int(rnd() * 3) % 3]
                let x = e.x0 + rnd() * (e.x1 - e.x0), y = e.y0 + rnd() * (e.y1 - e.y0)
                nodes.append(Node(x: Float(x), y: Float(y), size: L.size * Float(0.8 + 0.5 * rnd()), depth: L.depth, ph: Float(rnd()), c: c, amp: L.amp))
            }
            for i in base..<(base + L.n) {
                var ds: [(Double, Int)] = []
                for j in base..<(base + L.n) where j != i {
                    ds.append((hypot(Double(nodes[i].x - nodes[j].x), Double(nodes[i].y - nodes[j].y)), j))
                }
                ds.sort { $0.0 < $1.0 }
                nodes[i].nb = ds.prefix(6).filter { $0.0 < L.link * 1.3 }.map { $0.1 }
                for k in 0..<3 {
                    guard k < ds.count else { continue }
                    let dj = ds[k]
                    if dj.0 > L.link || links.contains(where: { ($0.a == i && $0.b == dj.1) || ($0.a == dj.1 && $0.b == i) }) { continue }
                    let on = rnd() < 0.85
                    links.append(Link(a: i, b: dj.1, layer: li, target: on ? 1 : 0, timer: 3 + rnd() * 12, seed: rnd()))
                }
            }
        }
        for i in links.indices { links[i].life.snap(links[i].target) }
    }

    /// Moves the web to a new design-space extent (the panel was resized): positions scale, links stay.
    mutating func resize(to e: (x0: Double, x1: Double, y0: Double, y1: Double)) {
        let sx = (e.x1 - e.x0) / (extent.x1 - extent.x0), sy = (e.y1 - e.y0) / (extent.y1 - extent.y0)
        for i in nodes.indices {
            nodes[i].x = Float(e.x0 + (Double(nodes[i].x) - extent.x0) * sx); nodes[i].y = Float(e.y0 + (Double(nodes[i].y) - extent.y0) * sy)
        }
        extent = e
    }

    private func linksOf(_ n: Int) -> [Int] { links.indices.filter { links[$0].life.x > 0.5 && links[$0].sig < 0 && (links[$0].a == n || links[$0].b == n) } }
    private mutating func launch(_ li: Int, from: Int) {
        if nSig >= 70 { return }
        links[li].sig = 0; links[li].dir = from == links[li].a ? 1 : -1; links[li].str = 0.7 + 0.5 * rnd(); nSig += 1; launched += 1
    }

    /// Signals per second for a total CPU busy fraction (0...1).
    static func signalRate(activity act: Double) -> Double { 3 + 40 * min(1, max(0, act)) }

    mutating func step(dt dtIn: Double, activity act: Double, calm: Bool) {
        let dt = dtIn * (calm ? 0.5 : 1)
        if rnd() < Self.signalRate(activity: act) * dt {
            let c = links.indices.filter { links[$0].life.x > 0.6 && links[$0].sig < 0 }
            if !c.isEmpty { let li = c[Int(rnd() * Double(c.count)) % c.count]; launch(li, from: rnd() < 0.5 ? links[li].a : links[li].b) }
        }
        for i in links.indices {
            links[i].timer -= dt
            if links[i].timer <= 0 { links[i].target = links[i].target > 0 ? 0 : 1; links[i].timer = 5 + rnd() * 14 }
            links[i].life.step(to: links[i].target, omega: 0.9, dt: dt)
            if links[i].target == 0 && links[i].life.x < 0.03 && links[i].sig < 0 {
                // the link has faded: it re-forms to another near neighbour of the same node
                let a = links[i].a
                let cand = nodes[a].nb.filter { j in j != a && !links.indices.contains { q in q != i && ((links[q].a == a && links[q].b == j) || (links[q].a == j && links[q].b == a)) } }
                if !cand.isEmpty { links[i].b = cand[Int(rnd() * Double(cand.count)) % cand.count]; reformed += 1 }
                links[i].target = 1; links[i].timer = 6 + rnd() * 12
            }
            if links[i].sig >= 0 {
                let A = nodes[links[i].a], B = nodes[links[i].b]
                let len = hypot(Double(A.x - B.x), Double(A.y - B.y)) + 1
                links[i].sig += dt * 125 / len
                if links[i].sig >= 1 {
                    let dest = links[i].dir > 0 ? links[i].b : links[i].a
                    links[i].sig = -1; nSig -= 1
                    nodes[dest].fire = min(1.2, nodes[dest].fire + 1); firedCount += 1
                    if rnd() < 0.5 { let c = linksOf(dest); if !c.isEmpty { launch(c[Int(rnd() * Double(c.count)) % c.count], from: dest) } }
                }
            }
        }
        let k = Float(exp(-dt * 2.8))
        for i in nodes.indices { nodes[i].fire *= k }
    }

    /// Packs the draw buffers: 12 floats per node, 16 per link.
    func fill(nodeBuf: inout [Float], linkBuf: inout [Float]) {
        if nodeBuf.count != nodes.count * 12 { nodeBuf = [Float](repeating: 0, count: nodes.count * 12) }
        if linkBuf.count != links.count * 16 { linkBuf = [Float](repeating: 0, count: links.count * 16) }
        for (i, n) in nodes.enumerated() {
            let o = i * 12
            nodeBuf[o] = n.x; nodeBuf[o + 1] = n.y; nodeBuf[o + 2] = n.size; nodeBuf[o + 3] = n.depth
            nodeBuf[o + 4] = n.c.x * 0.13 * n.amp; nodeBuf[o + 5] = n.c.y * 0.13 * n.amp; nodeBuf[o + 6] = n.c.z * 0.13 * n.amp; nodeBuf[o + 7] = n.ph
            nodeBuf[o + 8] = n.fire
        }
        for (i, l) in links.enumerated() {
            let a = nodes[l.a], b = nodes[l.b], o = i * 16
            let m = 0.10 * a.amp
            linkBuf[o] = a.x; linkBuf[o + 1] = a.y; linkBuf[o + 2] = a.ph; linkBuf[o + 3] = a.depth
            linkBuf[o + 4] = b.x; linkBuf[o + 5] = b.y; linkBuf[o + 6] = b.ph; linkBuf[o + 7] = 0.8
            linkBuf[o + 8] = a.c.x * m; linkBuf[o + 9] = a.c.y * m; linkBuf[o + 10] = a.c.z * m; linkBuf[o + 11] = Float(l.seed)
            linkBuf[o + 12] = l.sig < 0 ? -1 : Float(l.dir > 0 ? l.sig : 1 - l.sig); linkBuf[o + 13] = Float(l.str)
            linkBuf[o + 14] = Float(min(1, max(0, l.life.x))); linkBuf[o + 15] = 0
        }
    }
}
