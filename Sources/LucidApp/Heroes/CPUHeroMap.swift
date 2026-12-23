import Foundation
import LucidCore

/// The CPU hero's data mapping: the real core topology (sysctl), where each core stands on the die, which load belongs to which core.
/// Pure (the sysctl read is injected), so it is unit-tested. Nothing here is invented: a Mac that does not report its performance levels
/// gets one cluster of "Cores", an unknown size is left out of the label.
struct CPUTopology: Equatable {
    struct Level: Equatable {
        var name: String
        var cores: Int
        var perL2: Int          // cores sharing one L2 (= cores per cluster)
        var l2Bytes: Int
    }
    /// One cluster: a group of cores that share an L2.
    struct Cluster: Equatable {
        var level: Int
        var name: String
        var cores: Int
        var l2Bytes: Int
        /// Index of the first core of this cluster in the order `host_processor_info` lists cores.
        var firstHostCore: Int
        /// What is engraved on the die: name and cache.
        var plateLabel: String { l2Bytes > 0 ? "\(name.uppercased()) \u{00B7} \(CPUTopology.size(l2Bytes)) L2" : name.uppercased() }
        var label: String {
            var s = "\(name.uppercased()) \u{00B7} \(cores) CORES"
            if l2Bytes > 0 { s += " \u{00B7} \(CPUTopology.size(l2Bytes)) L2" }
            return s
        }
    }
    var brand: String
    /// perflevel0 first = the most powerful cores.
    var levels: [Level]
    var memBytes: UInt64

    var totalCores: Int { levels.reduce(0) { $0 + $1.cores } }

    /// Clusters left to right: most powerful first. A level is split by cores-per-L2 (12 cores with 6 per L2 = 2 clusters).
    var clusters: [Cluster] {
        var out: [Cluster] = []
        for (li, l) in levels.enumerated() {
            // host_processor_info lists the least powerful cores first: this level starts after every level with a higher index
            let base = levels[(li + 1)...].reduce(0) { $0 + $1.cores }
            let per = max(1, l.perL2 > 0 ? min(l.perL2, l.cores) : l.cores)
            var done = 0
            let split = per < l.cores   // one level in several clusters: "Performance A", "Performance B"
            while done < l.cores {
                let n = min(per, l.cores - done)
                let letter = split ? " " + String(UnicodeScalar(UInt8(65 + min(25, done / per)))) : ""
                out.append(Cluster(level: li, name: l.name + letter, cores: n, l2Bytes: l.l2Bytes, firstHostCore: base + done))
                done += n
            }
        }
        return out
    }

    static func size(_ bytes: Int) -> String {
        let mb = Double(bytes) / 1_048_576
        return mb >= 1 ? (mb == mb.rounded() ? "\(Int(mb)) MB" : String(format: "%.1f MB", mb)) : "\(bytes / 1024) KB"
    }

    /// `get` reads one sysctl as a string (nil when the key is missing).
    static func parse(get: (String) -> String?, fallbackCores: Int) -> CPUTopology {
        let brand = get("machdep.cpu.brand_string")?.trimmingCharacters(in: .whitespaces) ?? ""
        let mem = get("hw.memsize").flatMap { UInt64($0) } ?? 0
        let n = get("hw.nperflevels").flatMap { Int($0) } ?? 0
        var levels: [Level] = []
        for i in 0..<max(0, min(n, 4)) {
            guard let c = get("hw.perflevel\(i).physicalcpu").flatMap({ Int($0) }), c > 0 else { continue }
            levels.append(Level(name: get("hw.perflevel\(i).name") ?? "Level \(i)", cores: c,
                                perL2: get("hw.perflevel\(i).cpusperl2").flatMap { Int($0) } ?? c,
                                l2Bytes: get("hw.perflevel\(i).l2cachesize").flatMap { Int($0) } ?? 0))
        }
        if levels.isEmpty { levels = [Level(name: "Cores", cores: max(1, fallbackCores), perL2: max(1, fallbackCores), l2Bytes: 0)] }
        return CPUTopology(brand: brand, levels: levels, memBytes: mem)
    }

    /// LUCID_MACHINE (test only) answers through MachineInfo; normally the real sysctl.
    static func sysctl(_ name: String) -> String? { MachineInfo.sysctl(name) }
    @MainActor static func read() -> CPUTopology { parse(get: { sysctl($0) }, fallbackCores: MachineInfo.sysctl("hw.logicalcpu").flatMap { Int($0) } ?? ProcessInfo.processInfo.activeProcessorCount) }   // LUCID_MACHINE answers hw.logicalcpu

    /// This Mac's topology, read once (sysctl does not change while the app runs).
    @MainActor static let system = read()

    /// The chip's name as engraved: "Apple M5 Max" -> "APPLE M5 MAX".
    var engraved: String { (brand.isEmpty ? "CPU" : brand).uppercased() }
    /// "6 Super + 12 Performance".
    var coreWords: String { levels.map { "\($0.cores) \($0.name)" }.joined(separator: " + ") }
}

/// Where each core stands on the die (platter units: x right, z towards the viewer) and the order the loads are given to the shader.
struct CPULayout: Equatable {
    struct Cluster: Equatable { var x0, x1, z0, z1, l2z0, l2z1: Double }
    struct Core: Equatable { var x, z: Double; var cluster: Int; var host: Int; var tag = "" }
    var clusters: [Cluster]
    var cores: [Core]
    /// The shader loops over 32 cores and 6 clusters (no Mac has more today: the M3 Ultra has 32 CPU cores). Cores beyond that are left off the
    /// die; the chip label still lists every core.
    static let maxClusters = 6, maxCores = 32
    static let dieX = 0.58, dieZ0 = -0.20, coreZ1 = 0.25, l2Z0 = 0.262, l2Z1 = 0.28, gap = 0.035
    /// Half the side of a core cell (platter radii): about 66 x 60 pt on a 1500 pt window, 52 pt on 1100.
    static let cellHalf = 0.046, cellHalfZ = 0.085
    /// Where the cluster headers stand (z, on the package, beyond the far edge of the cores) and the height the 2D labels are projected at.
    static let headerZ = -0.285, labelY = 0.09

    static func make(_ topo: CPUTopology) -> CPULayout {
        let cl = Array(topo.clusters.prefix(maxClusters))
        let cols = cl.map { max(1, ($0.cores + 1) / 2) }
        let totalCols = max(1, cols.reduce(0, +))
        let avail = 2 * dieX - gap * Double(max(0, cl.count - 1))
        let pitch = min(0.15, avail / Double(totalCols))
        let used = pitch * Double(totalCols) + gap * Double(max(0, cl.count - 1))
        var x = -used / 2
        var clusters: [Cluster] = [], cores: [Core] = []
        // core ids: the level's first letter and the core's number within the level ("P4"); the host lists a level's cores in one run
        let tags = topo.levels.map { l -> String in String(l.name.first.map { Character($0.uppercased()) } ?? "C") }
        let levelBase = topo.levels.indices.map { li in topo.clusters.filter { $0.level == li }.map(\.firstHostCore).min() ?? 0 }
        for (i, c) in cl.enumerated() {
            let w = pitch * Double(cols[i])
            clusters.append(Cluster(x0: x, x1: x + w, z0: dieZ0, z1: coreZ1, l2z0: l2Z0, l2z1: l2Z1))
            let rows = c.cores > 1 ? 2 : 1
            for k in 0..<c.cores {
                if cores.count >= maxCores { break }
                let col = k / rows, row = k % rows
                let cz = rows == 1 ? (dieZ0 + coreZ1) / 2 : dieZ0 + (coreZ1 - dieZ0) * (row == 0 ? 0.26 : 0.74)
                let host = c.firstHostCore + k
                let tag = (c.level < tags.count ? tags[c.level] : "C") + "\(host - (c.level < levelBase.count ? levelBase[c.level] : 0))"
                cores.append(Core(x: x + pitch * (Double(col) + 0.5), z: cz, cluster: i, host: host, tag: tag))
            }
            x += w + gap
        }
        return CPULayout(clusters: clusters, cores: cores)
    }
}

/// The CPU scene's camera and where the platter sits in the scene view. The shader, the hit test and the 2D labels all read this one place.
enum CPUGeometry {
    static let elev = 1.10, camD = 9.0
    static let substrateX = 0.64, substrateZ0 = -0.34, substrateZ1 = 0.32
    /// Platter radius (points) and the screen point of the platter origin, for a scene view of this size.
    static func disc(_ size: CGSize) -> (R: CGFloat, centre: CGPoint) {
        let centre = CGPoint(x: size.width / 2, y: size.height * 0.52)
        // A wide, short scene (a big display): the platter is limited by the height too much to leave room above it, and the cluster
        // headers (at the platter's back edge) would fall off the top. Keep the back edge `headerRoom` points below the scene's top.
        let up = centre.y - project([0, CPULayout.labelY, CPULayout.headerZ], centre: centre, R: 1).y   // points above the centre per unit of R
        let byHeader = up > 0 ? (centre.y - headerRoom) / up : .infinity
        return (max(40, min(size.width * 0.74, size.height * 1.6, byHeader)), centre)
    }
    /// The scene view reaches up behind the card's label row: its top 37 pt are masked out and the next 22 pt fade in (heroFade(topSafe:)), so headers must sit below that.
    static let headerRoom: CGFloat = 66
    static func project(_ p: SIMD3<Double>, centre: CGPoint, R: Double) -> CGPoint { HeroCamera.project(p, centre: centre, R: R, elev: elev, camD: camD) }
    /// The screen rectangle of one core cell, seen from above at height y.
    static func cellRect(_ c: CPULayout.Core, centre: CGPoint, R: Double, y: Double = CPULayout.labelY) -> CGRect {
        let h = CPULayout.cellHalf, hz = CPULayout.cellHalfZ
        let a = project([c.x - h, y, c.z - hz], centre: centre, R: R), b = project([c.x + h, y, c.z + hz], centre: centre, R: R)
        let c1 = project([c.x + h, y, c.z - hz], centre: centre, R: R), d = project([c.x - h, y, c.z + hz], centre: centre, R: R)
        let xs = [a.x, b.x, c1.x, d.x], ys = [a.y, b.y, c1.y, d.y]
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }
    /// The core cell under a point of the plane at height `y` (x, z in platter radii), or nil.
    static func core(atX x: Double, z: Double, in l: CPULayout, pad: Double = 0.004) -> Int? {
        let h = CPULayout.cellHalf + pad, hz = CPULayout.cellHalfZ + pad
        return l.cores.firstIndex { abs(x - $0.x) <= h && abs(z - $0.z) <= hz }
    }
}

/// Load tiers of a cell: below 50% blue, below 85% cyan, above that amber (the only warning colour).
enum CPUTier: Int { case low, mid, hot
    static func of(_ load: Double) -> CPUTier { load < 0.5 ? .low : (load <= hotAt ? .mid : .hot) }
    static let hotAt = 0.85
}

enum CPUHeroMap {
    /// The loads in render order (cluster by cluster), from the loads in the order the system lists them (0...1 each).
    static func renderLoads(_ host: [Double], layout: CPULayout) -> [Double] {
        layout.cores.map { $0.host < host.count ? min(1, max(0, host[$0.host])) : 0 }
    }
    /// Cores that are doing work (not just breathing): 8% or more.
    static func lit(_ loads: [Double]) -> Int { loads.filter { $0 >= 0.08 }.count }
    /// Average load of each cluster, 0...1.
    static func clusterAverages(_ loads: [Double], layout: CPULayout) -> [Double] {
        var sum = [Double](repeating: 0, count: layout.clusters.count), n = sum
        for (i, c) in layout.cores.enumerated() where i < loads.count { sum[c.cluster] += loads[i]; n[c.cluster] += 1 }
        return zip(sum, n).map { $1 > 0 ? $0 / $1 : 0 }
    }
    /// Packet density 0...1 for the fabric: the share of cores that are busy, stretched so that a light load still shows a trickle.
    static func packetDensity(_ loads: [Double]) -> Double {
        guard !loads.isEmpty else { return 0 }
        let m = loads.reduce(0, +) / Double(loads.count)
        return m < 0.01 ? 0 : min(1, 0.12 + m * 1.35)
    }
    /// Column height 0...1 for a load: gentle curve so that low loads are visible and full load is full height.
    static func columnHeight(_ load: Double) -> Double { pow(min(1, max(0, load)), 0.85) }
}
