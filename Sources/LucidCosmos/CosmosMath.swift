import Foundation

@inline(__always) func clamp(_ x: Double, _ a: Double, _ b: Double) -> Double { min(b, max(a, x)) }
@inline(__always) func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
@inline(__always) func smooth01(_ t: Double) -> Double { let x = clamp(t, 0, 1); return x * x * (3 - 2 * x) }

/// A critically damped spring (implicit integration: stable for any step, never overshoots from rest).
/// Every value the cosmos shows goes through one, so nothing jumps when a 2 s sample arrives.
public struct Spring: Equatable, Sendable {
    public var x: Double
    public var v: Double = 0
    public init(_ x: Double = 0) { self.x = x }

    /// Advances by `dt` seconds towards `target` with natural frequency `omega` (rad/s; settles in about 6/omega s).
    @discardableResult
    public mutating func step(to target: Double, omega w: Double, dt: Double) -> Double {
        let f = 1 + 2 * dt * w, hh = dt * w * w, h2 = hh * dt, det = 1 / (f + h2)
        let nx = (f * x + dt * v + h2 * target) * det
        v = (v + hh * (target - x)) * det
        x = nx
        return x
    }

    public func isSettled(at target: Double, eps: Double = 0.002) -> Bool { abs(x - target) < eps && abs(v) < eps * 0.5 }
    public mutating func snap(_ t: Double) { x = t; v = 0 }
}

/// Column-major 4x4 matrices in a flat array (the layout the shaders read).
enum Mat4 {
    typealias M = [Float]
    /// Perspective with the 0...1 depth range of Metal. `sx`, `sy` shift the view centre (the focus panel pushes the subject aside).
    static func perspective(fov: Double, aspect: Double, near n: Double, far f: Double, sx: Double, sy: Double) -> M {
        let t = 1 / tan(fov / 2)
        var m = [Float](repeating: 0, count: 16)
        m[0] = Float(t / aspect); m[8] = Float(sx); m[9] = Float(sy); m[5] = Float(t)
        m[10] = Float(f / (n - f)); m[11] = -1; m[14] = Float(f * n / (n - f))
        return m
    }
    static func mul(_ a: M, _ b: M) -> M {
        var o = [Float](repeating: 0, count: 16)
        for c in 0..<4 { for r in 0..<4 {
            var s: Float = 0
            for k in 0..<4 { s += a[k * 4 + r] * b[c * 4 + k] }
            o[c * 4 + r] = s
        } }
        return o
    }
    struct View { var m: M; var right: [Float]; var up: [Float]; var fwd: [Float] }
    static func lookAt(eye e: [Double], target t: [Double], up: [Double] = [0, 1, 0]) -> View {
        var fx = t[0] - e[0], fy = t[1] - e[1], fz = t[2] - e[2]
        var l = (fx * fx + fy * fy + fz * fz).squareRoot(); fx /= l; fy /= l; fz /= l
        var sx = fy * up[2] - fz * up[1], sy = fz * up[0] - fx * up[2], sz = fx * up[1] - fy * up[0]
        l = (sx * sx + sy * sy + sz * sz).squareRoot(); sx /= l; sy /= l; sz /= l
        let ux = sy * fz - sz * fy, uy = sz * fx - sx * fz, uz = sx * fy - sy * fx
        var m = [Float](repeating: 0, count: 16)
        m[0] = Float(sx); m[4] = Float(sy); m[8] = Float(sz); m[1] = Float(ux); m[5] = Float(uy); m[9] = Float(uz)
        m[2] = Float(-fx); m[6] = Float(-fy); m[10] = Float(-fz)
        m[12] = Float(-(sx * e[0] + sy * e[1] + sz * e[2])); m[13] = Float(-(ux * e[0] + uy * e[1] + uz * e[2]))
        m[14] = Float(fx * e[0] + fy * e[1] + fz * e[2]); m[15] = 1
        return View(m: m, right: [Float(sx), Float(sy), Float(sz)], up: [Float(ux), Float(uy), Float(uz)], fwd: [Float(fx), Float(fy), Float(fz)])
    }
    /// Pixel position (y down) and clip w of a world point.
    static func project(_ m: M, _ x: Double, _ y: Double, _ z: Double, width: Double, height: Double) -> (x: Double, y: Double, w: Double) {
        let cx = Double(m[0]) * x + Double(m[4]) * y + Double(m[8]) * z + Double(m[12])
        let cy = Double(m[1]) * x + Double(m[5]) * y + Double(m[9]) * z + Double(m[13])
        let cw = Double(m[3]) * x + Double(m[7]) * y + Double(m[11]) * z + Double(m[15])
        return ((cx / cw * 0.5 + 0.5) * width, (1 - (cy / cw * 0.5 + 0.5)) * height, cw)
    }
}
