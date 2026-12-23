import Foundation
import LucidInsight

/// Pure mapping from the Storage numbers to the disc picture (angles, hit test, particle rates). No UI, so it is unit-tested.
/// Angles run clockwise from the top, in radians.
enum StorageDiscMap {
    struct Sector: Equatable { var kind: SegmentKind; var start: Double; var end: Double }
    static let kinds = SegmentKind.allCases          // fixed slot per kind: the shader indexes by this order
    /// A sector that is real but thin is still drawn this wide (taken from the free sector); 0 bytes is not drawn at all.
    static let minSweep = 1.6 * Double.pi / 180
    /// The coloured slabs, as a fraction of the platter radius.
    static let bandIn = 0.40, bandOut = 0.93
    /// The 3D scene (units of the platter radius): camera elevation above the platter plane, camera distance, slab height, lift on hover.
    static let elev = 0.80, camD = 6.0, slabH = 0.09, liftY = 0.22
    static let thick = 0.085, floorY = -0.2

    /// One sector per kind, in `kinds` order; a kind without bytes gets an empty sector. The sweeps add up to a full turn.
    static func sectors(_ segments: [StorageSegment]) -> [Sector] {
        var bytes = [Double](repeating: 0, count: kinds.count)
        for s in segments { if let i = kinds.firstIndex(of: s.kind) { bytes[i] += Double(s.bytes) } }
        let sum = bytes.reduce(0, +)
        guard sum > 0 else { return kinds.map { Sector(kind: $0, start: 0, end: 0) } }
        var sweep = bytes.map { 2 * Double.pi * $0 / sum }
        // thin but present: widen to the minimum, paid for by the biggest sector
        var owed = 0.0
        for i in sweep.indices where sweep[i] > 0 && sweep[i] < minSweep { owed += minSweep - sweep[i]; sweep[i] = minSweep }
        if owed > 0, let big = sweep.indices.max(by: { sweep[$0] < sweep[$1] }) { sweep[big] = max(minSweep, sweep[big] - owed) }
        var out: [Sector] = []; var a = 0.0
        for (i, k) in kinds.enumerated() { out.append(Sector(kind: k, start: a, end: a + sweep[i])); a += sweep[i] }
        return out
    }

    /// Where a screen point (points from the platter centre, y down; `R` = platter radius in points) meets the plane at height `y`
    /// of the scene: (x, z) in platter radii. The same camera as the shader.
    static func unproject(dx: Double, dy: Double, R: Double, y: Double = slabH, elev e: Double = elev, camD cd: Double = camD) -> (x: Double, z: Double)? {
        let se = sin(e), ce = cos(e), f = R * cd
        let cy = cd * se, cz = cd * ce
        let ry = -se * f - ce * dy, rz = -ce * f + se * dy
        guard ry < -1e-6 else { return nil }
        let t = (y - cy) / ry
        return (dx * t, cz + rz * t)
    }

    /// The sector under a point of the platter plane (x right, z towards the viewer, in platter radii; `spin` = how far it has turned), or nil outside the band.
    static func hit(_ sectors: [Sector], dx: Double, dy: Double, spin: Double = 0) -> SegmentKind? {
        let r = (dx * dx + dy * dy).squareRoot()
        guard r >= bandIn - 0.02, r <= bandOut + 0.04 else { return nil }
        var a = atan2(dx, -dy) - spin; a -= 2 * Double.pi * (a / (2 * Double.pi)).rounded(.down)
        return sectors.first { $0.end > $0.start && a >= $0.start && a < $0.end }?.kind
    }

    /// Particle density 0...1 from bytes per second: nothing under 50 KB/s, full at 1 GB/s, log scale between.
    static func density(_ bytesPerSec: Double) -> Double {
        let mbps = bytesPerSec / 1e6
        guard mbps > 0.05 else { return 0 }
        return min(1, log10(mbps / 0.05) / log10(1000 / 0.05))
    }
    /// How fast the particles travel (cycles per second) for a density: 0.3 at a trickle, 1.1 flat out.
    static func speed(_ density: Double) -> Double { density > 0 ? 0.3 + 0.8 * density : 0 }
    static let particles = 150
    /// How many of the particles are alive at that density.
    static func alive(_ density: Double) -> Int { density <= 0 ? 0 : max(3, Int((density * Double(particles)).rounded())) }
}
