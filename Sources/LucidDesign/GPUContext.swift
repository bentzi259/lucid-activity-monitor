import Foundation
import Metal
import CryptoKit
import Darwin.malloc

/// One Metal device, one command queue, and caches for shader libraries and render pipelines, shared by every
/// hero and overview picture (they used to build 8 separate stacks and recompile their shaders on every release).
/// Releasing a hero frees its drawables and render targets only; it never touches the device or the layer's device
/// (setting CAMetalLayer.device = nil makes the layer present nothing: the known black-picture bug).
// @unchecked Sendable: all mutable state (libraries, pipelines, counters) is only touched with `lock` held.
public final class GPUContext: @unchecked Sendable {
    public static let shared: GPUContext? = GPUContext()

    public let device: MTLDevice
    public let queue: MTLCommandQueue
    private let lock = NSLock()
    private var libraries: [String: MTLLibrary] = [:]
    private var pipelines: [PipelineKey: MTLRenderPipelineState] = [:]
    /// Counters for tests and the cost benches.
    private var _libraryBuilds = 0, _pipelineBuilds = 0
    public var libraryBuilds: Int { lock.lock(); defer { lock.unlock() }; return _libraryBuilds }
    public var pipelineBuilds: Int { lock.lock(); defer { lock.unlock() }; return _pipelineBuilds }

    /// What identifies a render pipeline: the library (by source hash), both functions, the formats and the blend mode.
    public struct PipelineKey: Hashable, Sendable {
        public var library: String
        public var vertex: String, fragment: String
        public var colorFormat: UInt
        public var depthFormat: UInt
        public var blend: Int
        public init(library: String, vertex: String, fragment: String, colorFormat: MTLPixelFormat = .bgra8Unorm,
                    depthFormat: MTLPixelFormat = .invalid, blend: Int = 0) {
            self.library = library; self.vertex = vertex; self.fragment = fragment
            self.colorFormat = colorFormat.rawValue; self.depthFormat = depthFormat.rawValue; self.blend = blend
        }
    }

    init?() {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { return nil }
        device = d; queue = q
    }

    /// Stable key of a shader source (a hash, so the cache does not hold the multi-kilobyte string twice).
    public static func hash(_ source: String) -> String {
        SHA256.hash(data: Data(source.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// The compiled library for `source`: compiled once per distinct source for the life of the process.
    public func library(source: String) throws -> (library: MTLLibrary, key: String) {
        let key = Self.hash(source)
        lock.lock(); let have = libraries[key]; lock.unlock()
        if let l = have { return (l, key) }
        // Compiled outside the lock: a background prewarm of one library must never block the main thread asking for another.
        let l = try device.makeLibrary(source: source, options: nil)
        lock.lock(); defer { lock.unlock() }
        if let l0 = libraries[key] { return (l0, key) }
        libraries[key] = l; _libraryBuilds += 1
        return (l, key)
    }

    /// The pipeline for `key`; `make` builds it on the first request only.
    public func pipeline(_ key: PipelineKey, make: () throws -> MTLRenderPipelineState) rethrows -> MTLRenderPipelineState {
        lock.lock(); let have = pipelines[key]; lock.unlock()
        if let p = have { return p }
        let p = try make()
        lock.lock(); defer { lock.unlock() }
        if let p0 = pipelines[key] { return p0 }
        pipelines[key] = p; _pipelineBuilds += 1
        return p
    }

    /// The common hero pipeline: bgra8, premultiplied "over" blending.
    public func overPipeline(source: String, vertex: String, fragment: String) throws -> MTLRenderPipelineState {
        let (lib, lk) = try library(source: source)
        let key = PipelineKey(library: lk, vertex: vertex, fragment: fragment, blend: 1)
        return try pipeline(key) {
            let p = MTLRenderPipelineDescriptor()
            p.vertexFunction = lib.makeFunction(name: vertex); p.fragmentFunction = lib.makeFunction(name: fragment)
            let c = p.colorAttachments[0]!
            c.pixelFormat = .bgra8Unorm
            c.isBlendingEnabled = true
            c.sourceRGBBlendFactor = .one; c.sourceAlphaBlendFactor = .one
            c.destinationRGBBlendFactor = .oneMinusSourceAlpha; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try device.makeRenderPipelineState(descriptor: p)
        }
    }
}

/// Gives freed heap pages back to the system. Fragmentation after a page change or a hidden window keeps tens of MB resident
/// that the allocator could return; this asks it to, at most every 2 s, off the main thread.
public enum MemoryRelief {
    nonisolated(unsafe) private static var last = 0.0
    private static let lock = NSLock()
    public static func trimSoon() {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock(); let skip = now - last < 2; if !skip { last = now }; lock.unlock()
        if skip { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) { _ = malloc_zone_pressure_relief(nil, 0) }
    }
}

/// How long an unseen hero keeps its GPU state before giving it back: 30 s while the system's memory pressure is normal (so a quick
/// trip to another page and back finds the picture ready), 3 s once the system reports warning or critical pressure.
public enum GPUHold {
    nonisolated(unsafe) private static var pressured = false
    nonisolated(unsafe) private static var source: DispatchSourceMemoryPressure?
    private static let lock = NSLock()

    public static func startMonitoring() {
        lock.lock(); defer { lock.unlock() }
        guard source == nil else { return }
        let s = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        s.setEventHandler {
            let e = s.data
            lock.lock(); pressured = !e.contains(.normal) || e.contains(.warning) || e.contains(.critical); lock.unlock()
        }
        s.resume(); source = s
    }
    public static var underPressure: Bool { lock.lock(); defer { lock.unlock() }; return pressured }
    /// The delay to use now: `base` normally, at most 3 s under memory pressure.
    public static func delay(_ base: Double) -> Double { underPressure ? min(base, 3) : base }
}

/// Persistent vertex-data buffers for data that changes every frame. A buffer is made once per stream and slot and only rewritten, instead of
/// allocating a new MTLBuffer (a kernel allocation and a copy) for every stream on every frame. There are three slots, one per frame the
/// layer can have in flight (`maximumDrawableCount = 3`), so the CPU never overwrites a buffer the GPU is still reading.
/// Main thread only. Call `beginFrame()` once per encoded frame.
public final class FrameBuffers {
    public static let slots = 3
    private let device: MTLDevice
    private var buffers: [Int: MTLBuffer] = [:]
    private var slot = 0
    /// Buffers made so far (tests: it stays constant once the sizes settle).
    public private(set) var allocations = 0

    public init(device: MTLDevice) { self.device = device }

    public func beginFrame() { slot = (slot + 1) % Self.slots }

    /// A buffer of the current slot holding `length` bytes copied from `bytes` (at least 16 bytes, grown when needed).
    public func buffer(stream: Int, bytes: UnsafeRawPointer, length: Int) -> MTLBuffer? {
        let n = max(16, length)
        let key = stream * Self.slots + slot
        var b = buffers[key]
        if b == nil || b!.length < n {
            // Grow with headroom so a slowly growing stream does not reallocate every frame.
            b = device.makeBuffer(length: n + n / 4, options: .storageModeShared)
            buffers[key] = b; allocations += 1
        }
        guard let b else { return nil }
        if length > 0 { memcpy(b.contents(), bytes, length) }
        return b
    }

    public func buffer(stream: Int, floats a: [Float], count: Int) -> MTLBuffer? {
        a.withUnsafeBytes { buffer(stream: stream, bytes: $0.baseAddress ?? UnsafeRawPointer(bitPattern: 16)!, length: min(a.count, count) * MemoryLayout<Float>.size) }
    }
}

/// How much per-frame geometry a pictures should draw on this GPU. The Overview pictures were tuned on the biggest chips; the base chips
/// (no Pro / Max / Ultra in the name) have a fraction of the GPU cores and, in a fanless Mac, no way to shed heat, so they draw fewer
/// fabric segments and dust points: the picture looks the same, it is just built from fewer samples.
public enum GPUDetail {
    /// 1 = full detail. `LUCID_DETAIL=0.5` overrides it (measuring).
    public static func scale(for device: MTLDevice) -> Double {
        if let v = ProcessInfo.processInfo.environment["LUCID_DETAIL"].flatMap(Double.init) { return min(1, max(0.25, v)) }
        return scale(forName: device.name)
    }
    public static func scale(forName name: String) -> Double {
        if name.contains("Max") || name.contains("Ultra") { return 1 }
        if name.contains("Pro") { return 0.85 }
        return 0.6
    }
}
