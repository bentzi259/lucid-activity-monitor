import Foundation
import simd
import LucidCore

// MARK: - pure mapping for the Apps (glass city) and Processes (root system) heroes; unit-tested

@inline(__always) func apHash(_ s: String) -> UInt64 { var h: UInt64 = 1469598103934665603; for b in s.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }; return h }
/// A stable 0...1 value from a hash and a salt.
@inline(__always) func apUnit(_ h: UInt64, _ salt: UInt64) -> Float {
    var x = h &+ salt &* 0x9E3779B97F4A7C15; x ^= x >> 30; x = x &* 0xBF58476D1CE4E5B9; x ^= x >> 27; x = x &* 0x94D049BB133111EB; x ^= x >> 31
    return Float(x >> 40) / Float(1 << 24)
}

struct APApp: Equatable, Identifiable {
    var id: String, name: String
    var mem: UInt64, cores: Double
    var procs: Int
    var helperMem: [UInt64] = []        // the helper processes' footprints (largest first), for the satellites
}

enum APCityMap {
    static let maxTowers = 24, maxCores = 6, maxBlocks = 6, maxSats = 9
    static let palette: [SIMD3<Float>] = [[0.36, 0.56, 1.0], [0.20, 0.90, 1.0], [1.0, 0.72, 0.28], [1.0, 0.36, 0.78], [0.66, 0.46, 1.0], [0.30, 1.0, 0.60]]
    static let pale = SIMD3<Float>(0.62, 0.66, 0.96)
    static func tint(rank: Int) -> SIMD3<Float> { rank < palette.count ? palette[rank] : pale }

    /// The app groups, heaviest memory first (System / Other are not apps).
    static func apps(_ groups: [GroupRecord]) -> [APApp] {
        groups.filter { $0.kind == .app }.map { g in
            let ps = g.processes.sorted { ($0.footprint ?? 0) > ($1.footprint ?? 0) }
            return APApp(id: g.id, name: g.name, mem: g.footprint ?? ps.reduce(0) { $0 + ($1.footprint ?? 0) }, cores: g.cpuCores ?? ps.reduce(0) { $0 + ($1.cpuCores ?? 0) },
                         procs: g.processes.count, helperMem: ps.dropFirst().prefix(maxSats).map { $0.footprint ?? 0 })
        }.sorted { $0.mem != $1.mem ? $0.mem > $1.mem : $0.id < $1.id }
    }

    struct Place: Equatable { var x: Float, z: Float, half: Float, h: Float }
    static func half(_ mem: UInt64, max m: UInt64) -> Float { 0.05 + 0.125 * Float((Double(mem) / Double(Swift.max(1, m))).squareRoot()) }
    /// Height from CPU cores: a floor so an idle app is still a visible stub, tallest at about 2.5 cores.
    static func height(_ cores: Double) -> Float { 0.05 + 0.46 * Float(min(1, (Swift.max(0, cores) / 2.5).squareRoot())) }

    /// Towers on a sunflower spiral, heaviest in the middle, pushed apart so footprints never overlap.
    static func towerPlaces(_ apps: [APApp]) -> [Place] {
        let top = Array(apps.prefix(maxTowers)); let maxM = top.first?.mem ?? 1
        var p = top.enumerated().map { (i, a) -> Place in
            let r = 0.205 * Float(i == 0 ? 0.0 : (Double(i) + 0.35).squareRoot()), th = Float(i) * 2.39996
            return Place(x: r * cos(th), z: r * sin(th) * 0.92, half: half(a.mem, max: maxM), h: height(a.cores))
        }
        for _ in 0..<40 {
            for i in 0..<p.count { for j in (i + 1)..<Swift.max(i + 1, p.count) {
                let dx = p[j].x - p[i].x, dz = p[j].z - p[i].z, d = Swift.max(1e-4, (dx * dx + dz * dz).squareRoot())
                let need = (p[i].half + p[j].half) * 1.42 + 0.03
                if d < need { let k = (need - d) / 2 / d; p[i].x -= dx * k * (i == 0 ? 0.3 : 1); p[i].z -= dz * k * (i == 0 ? 0.3 : 1); p[j].x += dx * k; p[j].z += dz * k }
            } }
        }
        for i in 0..<p.count { let r = (p[i].x * p[i].x + p[i].z * p[i].z).squareRoot(), lim = 1.0 - p[i].half; if r > lim { p[i].x *= lim / r; p[i].z *= lim / r } }
        return p
    }
    /// The rest as a few low blocks round the rim: apps dealt out by memory rank, each block is the sum of its apps.
    static func blocks(_ apps: [APApp]) -> [Place] {
        let rest = Array(apps.dropFirst(maxTowers)); guard !rest.isEmpty else { return [] }
        let n = min(maxBlocks, rest.count)
        var mem = [UInt64](repeating: 0, count: n), cores = [Double](repeating: 0, count: n)
        for (i, a) in rest.enumerated() { mem[i % n] += a.mem; cores[i % n] += a.cores }
        let maxM = Swift.max(1, apps.first?.mem ?? 1)
        return (0..<n).map { i in
            let th = (Float(i) + 0.5) / Float(n) * 2 * .pi + 0.4
            let hf = Swift.min(0.11, 0.045 + 0.075 * Float((Double(mem[i]) / Double(maxM) * 2).squareRoot()))
            return Place(x: 1.2 * cos(th), z: 1.2 * sin(th) * 0.92, half: hf, h: 0.03 + 0.12 * Float(min(1, cores[i] / 1.0)))
        }
    }
    /// Helper satellites around a tower: positions are a stable function of the app id and rank.
    struct Sat: Equatable { var x: Float, y: Float, z: Float, size: Float }
    static func satellites(_ a: APApp, at p: Place) -> [Sat] {
        let hh = apHash(a.id), n = min(maxSats, a.helperMem.count), mx = Float(Swift.max(1, a.helperMem.first ?? 1))
        return (0..<n).map { k in
            let ang = apUnit(hh, UInt64(k) * 2 + 1) * 2 * .pi, d = p.half * 1.45 + 0.05 + 0.07 * apUnit(hh, UInt64(k) * 2 + 2)
            return Sat(x: p.x + d * cos(ang), y: 0.025 + 0.11 * apUnit(hh, UInt64(k) + 90), z: p.z + d * sin(ang), size: 2.6 + 3.4 * (Float(a.helperMem[k]) / mx).squareRoot())
        }
    }
}

// MARK: - the root system

enum APDomain: Int, CaseIterable {
    case system, user, app
    var title: String { ["System daemons", "User agents", "App processes"][rawValue] }
    var hubLabel: String { ["SYSTEM DOMAIN", "USER SESSION", "APPLICATIONS"][rawValue] }
    var tint: SIMD3<Float> { [[0.28, 0.82, 1.0], [1.0, 0.40, 0.84], [1.0, 0.74, 0.30]][rawValue] }
}

struct APProc: Equatable, Identifiable {
    var id: String, pid: Int32, ppid: Int32, uid: UInt32, name: String, path: String
    var mem: UInt64, cpu: Double
}

enum APRootMap {
    static let maxNeedles = 900
    static func procs(_ snap: Snapshot) -> [APProc] {
        snap.groups.flatMap { $0.processes }.map { APProc(id: $0.id, pid: $0.pid, ppid: $0.ppid, uid: $0.uid, name: $0.name, path: $0.path, mem: $0.footprint ?? 0, cpu: $0.cpuCores ?? 0) }
    }
    static func isAppPath(_ p: String) -> Bool { p.contains(".app/") || p.hasSuffix(".app") }

    /// kernel_task (pid 0) and launchd (pid 1) are the root; everything else is a system daemon (uid below 500: root and the _service
    /// accounts), an application process (an .app bundle path, or a descendant of one through the ppid tree), or a user agent.
    static func classify(_ ps: [APProc]) -> [String: APDomain] {
        let byPid = Dictionary(ps.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [String: APDomain] = [:]
        for p in ps where p.pid > 1 {
            if isAppPath(p.path) { out[p.id] = .app; continue }
            if p.uid < 500 { out[p.id] = .system; continue }
            var cur = p, depth = 0, app = false
            while depth < 12, cur.ppid > 1, let par = byPid[cur.ppid], par.pid != cur.pid { if isAppPath(par.path) { app = true; break }; cur = par; depth += 1 }
            out[p.id] = app ? .app : .user
        }
        return out
    }
    static func counts(_ d: [String: APDomain]) -> [Int] { var c = [0, 0, 0]; for v in d.values { c[v.rawValue] += 1 }; return c }

    /// Born and exited between two samples, from the real id sets (id = pid + start time, so a reused pid is a new process).
    static func delta(prev: Set<String>?, now: Set<String>) -> (born: Set<String>, exited: Set<String>) {
        guard let prev else { return ([], []) }
        return (now.subtracting(prev), prev.subtracting(now))
    }

    /// The needles drawn: the busiest and heaviest, capped. Everything past the cap is only counted.
    static func drawn(_ ps: [APProc]) -> [APProc] {
        let list = ps.filter { $0.pid > 1 }
        guard list.count > maxNeedles else { return list }
        return Array(list.sorted { ($0.cpu * 1e9 + Double($0.mem)) > ($1.cpu * 1e9 + Double($1.mem)) }.prefix(maxNeedles))
    }
    static func needleHeight(_ cpu: Double) -> Float { 0.035 + 0.50 * Float(min(1, (max(0, cpu) / 1.2).squareRoot())) }
    /// Tip size in points: the glow, from memory on a log scale (1 MB ... 2 GB).
    static func glow(_ mem: UInt64) -> Float { let m = Float(max(1, Double(mem) / 1_048_576)); return 1.8 + 6.5 * min(1, max(0, log10(m) / 3.3)) }

    /// The ring is shared between the domains by their process count (each at least 12 %), starting at `start` turns; returns [start, width] in radians.
    static func sectors(_ counts: [Double]) -> [(Float, Float)] {
        let tot = Swift.max(1, counts.reduce(0, +)); var w = counts.map { Swift.max(0.12, $0 / tot) }; let s = w.reduce(0, +); w = w.map { $0 / s }
        var a: Float = 2.45; var o: [(Float, Float)] = []
        for k in 0..<3 { let ww = Float(w[k]) * 2 * .pi * 0.96; o.append((a, ww)); a += Float(w[k]) * 2 * .pi }
        return o
    }
    /// A needle's foot: an angle inside its domain's sector and a ring radius, both stable per process.
    static func foot(_ id: String, sector: (Float, Float)) -> (x: Float, z: Float) {
        let h = apHash(id), a = sector.0 + sector.1 * apUnit(h, 1), r = (0.10 + 1.46 * apUnit(h, 2)).squareRoot()
        return (r * cos(a), r * sin(a) * 0.92)
    }
    static func hub(_ sector: (Float, Float)) -> (x: Float, z: Float) { let a = sector.0 + sector.1 / 2; return (0.40 * cos(a), 0.40 * sin(a) * 0.92) }
}
