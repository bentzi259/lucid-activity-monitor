import Foundation
import CoreGraphics

/// Pure geometry for the cloud: stable 3D positions per process (no state, deterministic from ids) and the projection.
struct V3: Sendable { var x: Double; var y: Double; var z: Double }

struct CloudCluster: Sendable {
    let id: String
    let name: String
    var center: V3
    var radius: Double
    var members: [String]
    var footprint: UInt64
    var colorIndex: Int
}

struct CloudLayout: Sendable {
    var pos: [String: V3] = [:]
    var clusters: [CloudCluster] = []
    var hubID: String?
}

enum CloudMath {
    static func hash(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h
    }

    struct Rng {
        var s: UInt64
        init(_ seed: UInt64) { s = seed &+ 0x9E3779B97F4A7C15 }
        mutating func next() -> Double {
            s = s &+ 0x9E3779B97F4A7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            z ^= z >> 31
            return Double(z >> 11) / Double(1 << 53)
        }
    }

    static let paletteCount = 8

    /// Clusters sit in a volume (not a thin shell) so 40 groups fit without piling up; every node's offset comes from
    /// a hash of its id, so a process keeps its place from sample to sample.
    static func layout(_ nodes: [CloudNode]) -> CloudLayout {
        var out = CloudLayout()
        var byGroup: [String: [CloudNode]] = [:]
        for n in nodes {
            if n.isHub { out.hubID = n.id; out.pos[n.id] = V3(x: 0, y: 0, z: 0); continue }
            byGroup[n.groupID, default: []].append(n)
        }
        var cl: [CloudCluster] = byGroup.keys.sorted().map { gid in
            let m = byGroup[gid]!
            var r = Rng(hash(gid))
            let dir = V3(x: r.next() * 2 - 1, y: r.next() * 2 - 1, z: r.next() * 2 - 1)
            let len = max(0.001, (dir.x * dir.x + dir.y * dir.y + dir.z * dir.z).squareRoot())
            let rad = 0.30 + 0.62 * pow(r.next(), 0.6)
            let fp = m.reduce(UInt64(0)) { $0 &+ ($1.footprintBytes ?? 0) }
            return CloudCluster(id: gid, name: m[0].groupName, center: V3(x: dir.x / len * rad, y: dir.y / len * rad, z: dir.z / len * rad),
                                radius: min(0.36, 0.07 + 0.045 * Double(m.count).squareRoot()), members: m.map(\.id), footprint: fp,
                                colorIndex: Int(hash(gid) % UInt64(paletteCount)))
        }
        // Relax overlaps (deterministic).
        if cl.count > 1 {
            for _ in 0..<140 {
                for a in 0..<cl.count {
                    for b in (a + 1)..<cl.count {
                        var dx = cl[a].center.x - cl[b].center.x, dy = cl[a].center.y - cl[b].center.y, dz = cl[a].center.z - cl[b].center.z
                        var d = (dx * dx + dy * dy + dz * dz).squareRoot()
                        if d < 1e-4 { dx = 0.01; dy = 0.007; dz = 0.003; d = 0.0124 }
                        let want = (cl[a].radius + cl[b].radius) * 1.15 + 0.03
                        if d < want {
                            let f = (want - d) * 0.3 / d
                            cl[a].center.x += dx * f; cl[a].center.y += dy * f; cl[a].center.z += dz * f
                            cl[b].center.x -= dx * f; cl[b].center.y -= dy * f; cl[b].center.z -= dz * f
                        }
                    }
                }
                for k in 0..<cl.count {
                    let c = cl[k].center, d = (c.x * c.x + c.y * c.y + c.z * c.z).squareRoot(), lim = 1.0 - cl[k].radius * 0.4
                    if d > lim { cl[k].center = V3(x: c.x * lim / d, y: c.y * lim / d, z: c.z * lim / d) }
                }
            }
        }
        for c in cl {
            let members = byGroup[c.id]!.sorted { ($0.footprintBytes ?? 0) > ($1.footprintBytes ?? 0) }
            for (i, n) in members.enumerated() {
                var r = Rng(hash(n.id))
                if i == 0 && members.count > 1 { out.pos[n.id] = V3(x: c.center.x, y: c.center.y, z: c.center.z); continue }
                let u = pow(r.next(), 1.0 / 3.0) * c.radius, th = r.next() * 6.283185307, ph = acos(2 * r.next() - 1)
                out.pos[n.id] = V3(x: c.center.x + u * sin(ph) * cos(th), y: c.center.y + u * cos(ph), z: c.center.z + u * sin(ph) * sin(th))
            }
        }
        out.clusters = cl
        return out
    }

    static let tilt = -0.4

    /// x, y in unit space (before scaling by the view), depth z (negative = near), perspective scale.
    static func project(_ p: V3, angle: Double) -> (x: Double, y: Double, z: Double, sc: Double) {
        let ca = cos(angle), sa = sin(angle), cx = cos(tilt), sx = sin(tilt)
        let x1 = p.x * ca + p.z * sa, z1 = -p.x * sa + p.z * ca
        let y2 = p.y * cx - z1 * sx, z2 = p.y * sx + z1 * cx
        let sc = 3.4 / (3.4 + z2)
        return (x1 * sc, y2 * sc, z2, sc)
    }
}
