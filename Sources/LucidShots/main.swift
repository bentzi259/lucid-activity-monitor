import AppKit
import SwiftUI
import Foundation
import LucidCosmos
import LucidInstruments
import LucidVitals
import LucidInsight
import LucidCore

// Dev tool, not shipped. Offscreen pictures of the three Overview pictures, for README images and visual review.
//
//   LucidShots <dir> [--scenes | --fans | --gpu | --dials] [--picture cosmos,instruments,vitals] [--size WxH]
//              [--states a,b] [--sizes WxH,WxH] [--seq N] [--fans-on] [--busy N]
//
//   --scenes (default)  the picture in a few situations: rest, hover, a CPU spike, a focused app, memory critical, a small window
//   --fans              the fans forced to none / idle / working / hard / max       (--states idle,hard   --seq 24 = frames)
//   --gpu               a GPU fixture idle / busy / heavy at real panel sizes        (--sizes 854x520,1150x650   --busy 45)
//   --dials             Glass instruments only: long swap and network values at three panel sizes
//   --gif               Neural Cosmos as a looping animated GIF (cosmos.gif) for the README  (--seconds 4 --fps 12 --warm s --fade s --pulse)
//
// No window is ever shown: Metal draws into textures, and the overlays are drawn with cacheDisplay from a view in a window
// that is never ordered front. Environment: NODISK=1 leaves the storage out of --gpu shots, DISKBUSY=n makes the disk busy.

let argv = Array(CommandLine.arguments.dropFirst())
guard let dir = argv.first, !dir.hasPrefix("-") else {
    print("usage: LucidShots <dir> [--scenes | --fans | --gpu | --dials] [--picture cosmos,instruments,vitals] [--size WxH] [--states a,b] [--sizes WxH,..] [--seq N] [--fans-on] [--busy N]")
    exit(2)
}
let args = Array(argv.dropFirst())
func option(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
func set(_ name: String) -> Set<String>? { option(name).map { Set($0.split(separator: ",").map(String.init)) } }
func parseSize(_ s: String) -> (Int, Int)? { let p = s.split(separator: "x").compactMap { Int($0) }; return p.count == 2 ? (p[0], p[1]) : nil }

_ = NSApplication.shared
NSApplication.shared.setActivationPolicy(.prohibited)
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
let pictures = set("--picture")
func want(_ p: String) -> Bool { pictures?.contains(p) ?? true }
let stateFilter = set("--states")
let size = option("--size").flatMap(parseSize) ?? (1280, 720)

@MainActor func spin(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
@MainActor func host(_ v: NSView) -> NSWindow {
    let win = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    win.contentView = v
    return win
}
@MainActor func save(_ view: NSView, _ path: String, scale: Int = 2) {
    view.layoutSubtreeIfNeeded()
    let w = Int(view.bounds.width), h = Int(view.bounds.height)
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w * scale, pixelsHigh: h * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
    rep.size = view.bounds.size
    view.cacheDisplay(in: view.bounds, to: rep)
    if let d = rep.representation(using: .png, properties: [:]) { try? d.write(to: URL(fileURLWithPath: path)); print("wrote", path) }
}

// MARK: one panel per picture, set up the same way for every mode

struct Setup {
    var pressure = 1, used = 24.0
    var cooling: CoolingState?
    var gpu: ((Snapshot) -> GPUState)?
    var busy: Double?
    var storage: StoragePicture?
}
func gpuState(_ s: Snapshot) -> GPUState { var t = GPUTracker(selfPid: 1); var st = GPUState.none; for _ in 0..<4 { st = t.update(s) }; return st }

@MainActor func cosmos(_ w: Int, _ h: Int, _ o: Setup = Setup()) -> (CosmosPanelView, NSWindow) {
    let p = CosmosPanelView(frame: CGRect(x: 0, y: 0, width: w, height: h)); let win = host(p)
    p.ui.flat = true; p.layoutSubtreeIfNeeded()
    var snap = CosmosFixture.snapshot(pressure: o.pressure, usedGiB: o.used)
    if let b = o.busy { GPUFixture.apply(&snap, busy: b) }
    var i = CosmosInput(snap); i.cooling = o.cooling; i.storage = o.storage
    if o.busy != nil { i.gpu = gpuState(snap) }
    p.ingest(i); p.scene.settle(seconds: 5); p.debugAdvance(seconds: 2)
    return (p, win)
}
@MainActor func instruments(_ w: Int, _ h: Int, _ o: Setup = Setup()) -> (InstrumentsPanelView, NSWindow) {
    let p = InstrumentsPanelView(frame: CGRect(x: 0, y: 0, width: w, height: h)); let win = host(p)
    p.ui.flat = true; p.layoutSubtreeIfNeeded()
    var snap = InstrumentsFixture.snapshot(t: 0, pressure: o.pressure, usedGiB: o.used)
    if let b = o.busy { GPUFixture.apply(&snap, busy: b) }
    var i = InstrumentsInput(snap); i.cooling = o.cooling; i.storage = o.storage
    if o.busy != nil { i.gpu = gpuState(snap) }
    p.ingest(i); p.scene.settle(); p.debugAdvance(seconds: 6)
    return (p, win)
}
@MainActor func vitals(_ w: Int, _ h: Int, _ o: Setup = Setup()) -> (VitalsPanelView, NSWindow) {
    let p = VitalsPanelView(frame: CGRect(x: 0, y: 0, width: w, height: h)); let win = host(p)
    p.ui.flat = true; p.layoutSubtreeIfNeeded()
    var snap = VitalsFixture.snapshot(t: 120, pressure: o.pressure, usedGiB: o.used)
    if let b = o.busy { GPUFixture.apply(&snap, busy: b) }
    let hist = VitalsFixture.history(upTo: 120, pressure: o.pressure, fanEffort: o.cooling?.effort)
    p.ingest(snap, history: hist, cooling: o.cooling, gpu: o.busy != nil ? gpuState(snap) : nil, storage: o.storage)
    p.debugAdvance(seconds: 3)
    return (p, win)
}
/// Renders the picture's current state at `scale` x its size and saves it with its overlays.
@MainActor func shoot(_ p: CosmosPanelView, _ path: String, scale: Int = 2) {
    _ = p.offscreenImage(pixelsWide: Int(p.bounds.width) * scale, pixelsHigh: Int(p.bounds.height) * scale, seed: 3); spin(0.3); save(p, path, scale: scale)
}
@MainActor func shoot(_ p: InstrumentsPanelView, _ path: String, scale: Int = 2) {
    _ = p.offscreenImage(pixelsWide: Int(p.bounds.width) * scale, pixelsHigh: Int(p.bounds.height) * scale); spin(0.3); save(p, path, scale: scale)
}
@MainActor func shoot(_ p: VitalsPanelView, _ path: String, scale: Int = 2) {
    _ = p.offscreenImage(pixelsWide: Int(p.bounds.width) * scale, pixelsHigh: Int(p.bounds.height) * scale, time: p.scene.rt); spin(0.3); save(p, path, scale: scale)
}

// MARK: --gif

/// The current picture with its overlays, as one CGImage (the same drawing as `save`).
@MainActor func frame(_ p: CosmosPanelView, scale: Int) -> CGImage? {
    _ = p.offscreenImage(pixelsWide: Int(p.bounds.width) * scale, pixelsHigh: Int(p.bounds.height) * scale, seed: 3); spin(0.05)
    p.layoutSubtreeIfNeeded()
    guard let rep = p.bitmapImageRepForCachingDisplay(in: p.bounds) else { return nil }
    p.cacheDisplay(in: p.bounds, to: rep)
    return rep.cgImage
}
@MainActor func gif() {
    let (w, h) = size
    let seconds = option("--seconds").flatMap(Double.init) ?? 4, fps = option("--fps").flatMap(Double.init) ?? 12
    let (p, win) = cosmos(w, h, Setup(pressure: 2, used: 29.5)); _ = win
    p.debugAdvance(seconds: option("--warm").flatMap(Double.init) ?? 0)
    let url = URL(fileURLWithPath: dir + "/cosmos.gif") as CFURL
    // Render k extra frames and crossfade them into the first k, so the loop has no visible jump.
    let n = Int(seconds * fps), k = Int(fps * (option("--fade").flatMap(Double.init) ?? 0))
    var frames: [CGImage] = []
    for i in 0..<(n + k) {
        if args.contains("--pulse"), i == n / 3 { p.pulse(processID: "307-1") }
        p.debugAdvance(seconds: 1 / fps, fps: 60)
        if let img = frame(p, scale: 1) { frames.append(img) }
    }
    guard frames.count == n + k, let dest = CGImageDestinationCreateWithURL(url, "com.compuserve.gif" as CFString, n, nil) else { return }
    CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
    let props = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / fps]] as CFDictionary
    for i in 0..<n {
        var img = frames[i]
        if i < k, let c = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            let r = CGRect(x: 0, y: 0, width: img.width, height: img.height)
            c.draw(frames[n + i], in: r); c.setAlpha(CGFloat(i + 1) / CGFloat(k + 1)); c.draw(frames[i], in: r)
            if let b = c.makeImage() { img = b }
        }
        CGImageDestinationAddImage(dest, img, props)
    }
    print(CGImageDestinationFinalize(dest) ? "wrote \(dir)/cosmos.gif (\(n) frames)" : "gif failed")
}

// MARK: --scenes

@MainActor func scenes() {
    let (w, h) = size
    if want("cosmos") {
        var (p, win) = cosmos(w, h, Setup(pressure: 2, used: 29.5))
        shoot(p, dir + "/cosmos-main.png")
        p.debugHover(.body(id: "code"), at: p.debugAnchor(of: "code") ?? .zero); p.scene.step(dt: 1 / 30, motion: 0, speed: 20)
        shoot(p, dir + "/cosmos-hover.png"); p.debugHover(nil)
        p.pulse(processID: "307-1")
        for n in ["a", "b", "c"] { p.debugAdvance(seconds: 0.45); shoot(p, dir + "/cosmos-pulse-\(n).png") }
        p.debugAdvance(seconds: 3); p.focus("code"); p.debugAdvance(seconds: 5)
        shoot(p, dir + "/cosmos-focus.png")
        p.focus(nil); p.debugAdvance(seconds: 3)
        (p, win) = cosmos(w, h, Setup(pressure: 4, used: 34.2)); shoot(p, dir + "/cosmos-critical.png")
        (p, win) = cosmos(700, 430, Setup(pressure: 1, used: 18)); shoot(p, dir + "/cosmos-small.png"); _ = win
    }
    if want("instruments") {
        var (p, win) = instruments(w, h, Setup(pressure: 2, used: 29.5))
        shoot(p, dir + "/instruments-main.png")
        p.debugHover(dial: .cpu); p.debugAdvance(seconds: 1); shoot(p, dir + "/instruments-hover-cpu.png")
        p.debugHover(dial: .net); p.debugAdvance(seconds: 1); shoot(p, dir + "/instruments-hover-net.png")
        p.debugHover(dial: nil); p.debugHover(chipID: "code"); p.debugAdvance(seconds: 1); shoot(p, dir + "/instruments-hover-chip.png")
        p.debugHover(chipID: nil)
        (p, win) = instruments(w, h, Setup(pressure: 4, used: 34.2)); shoot(p, dir + "/instruments-critical.png")
        (p, win) = instruments(900, 560, Setup(pressure: 1, used: 18)); shoot(p, dir + "/instruments-small.png"); _ = win
    }
    if want("vitals") {
        var (p, win) = vitals(w, h, Setup(pressure: 2, used: 29.5))
        shoot(p, dir + "/vitals-main.png")
        p.debugHover(0, at: p.debugAnchor(ofLane: 0) ?? .zero); p.scene.step(dt: 1 / 30, motion: 0); p.debugAdvance(seconds: 0.6)
        shoot(p, dir + "/vitals-hover.png"); p.debugHover(nil)
        p.debugAdvance(seconds: 0.8); p.pulse(processID: "307-1")
        for n in ["a", "b", "c"] { p.debugAdvance(seconds: 0.5); shoot(p, dir + "/vitals-cascade-\(n).png") }
        p.debugAdvance(seconds: 4); p.debugFocus(1); p.debugAdvance(seconds: 2)
        shoot(p, dir + "/vitals-focus.png")
        (p, win) = vitals(w, h, Setup(pressure: 4, used: 34.2)); shoot(p, dir + "/vitals-critical.png")
        (p, win) = vitals(940, 560, Setup(pressure: 1, used: 18)); shoot(p, dir + "/vitals-small.png"); _ = win
    }
}

// MARK: --fans

@MainActor func fans() {
    let (w, h) = size
    let apps = [CoolingApp(id: "a", name: "Xcode", percent: 21), CoolingApp(id: "b", name: "node", percent: 11), CoolingApp(id: "c", name: "Chrome", percent: 6)]
    let states: [(String, CoolingState?)] = [
        ("none", nil), ("idle", .preview(effort: 0.013, apps: apps)), ("working", .preview(effort: 0.38, apps: apps)),
        ("hard", .preview(effort: 0.78, temp: 87, apps: apps)), ("max", .preview(effort: 1.0, thermal: 2, temp: 101, apps: apps)),
    ]
    let seq = option("--seq").flatMap(Int.init) ?? 0
    for (name, cooling) in states {
        if let f = stateFilter, !f.contains(name) { continue }
        if seq > 0 && name != "hard" { continue }
        let o = Setup(cooling: cooling)
        if want("cosmos") {
            let (p, win) = cosmos(w, h, o)
            if seq > 0 { for n in 0..<seq { p.debugAdvance(seconds: 1.0 / 30); shoot(p, dir + "/cosmos-seq-\(String(format: "%02d", n)).png", scale: 1) } } else { shoot(p, dir + "/cosmos-\(name).png") }
            _ = win
        }
        if want("instruments") {
            let (p, win) = instruments(w, h, o)
            if seq > 0 { for n in 0..<seq { p.debugAdvance(seconds: 1.0 / 30); shoot(p, dir + "/instruments-seq-\(String(format: "%02d", n)).png", scale: 1) } } else { shoot(p, dir + "/instruments-\(name).png") }
            _ = win
        }
        if want("vitals") {
            let (p, win) = vitals(w, h, o)
            if seq > 0 { for n in 0..<seq { p.debugAdvance(seconds: 1.0 / 30); shoot(p, dir + "/vitals-seq-\(String(format: "%02d", n)).png", scale: 1) } } else { shoot(p, dir + "/vitals-\(name).png") }
            _ = win
        }
    }
}

// MARK: --gpu

@MainActor func gpuShots() {
    let env = ProcessInfo.processInfo.environment
    let sizes = (set("--sizes")?.compactMap(parseSize) ?? [(854, 520), (1150, 650), (1294, 830), (1920, 1080)]).sorted { $0.0 < $1.0 }
    var states: [(String, Double)] = [("idle", 3), ("busy", 62), ("heavy", 92)]
    if let b = option("--busy").flatMap(Double.init) { states = [("busy\(Int(b))", b)] }
    let busyDisk = env["DISKBUSY"] != nil
    let disk: StoragePicture? = env["NODISK"] != nil ? nil : StoragePicture(total: 994_662_584_320, free: 412_300_000_000, read: busyDisk ? 380e6 : 1.1e6, write: busyDisk ? 1.4e9 : 216e3,
        segments: [StorageSegment(kind: .system, bytes: 120_000_000_000), StorageSegment(kind: .apps, bytes: 90_000_000_000), StorageSegment(kind: .docker, bytes: 60_000_000_000), StorageSegment(kind: .caches, bytes: 70_000_000_000), StorageSegment(kind: .clutter, bytes: 25_000_000_000), StorageSegment(kind: .files, bytes: 190_000_000_000), StorageSegment(kind: .purgeable, bytes: 27_000_000_000), StorageSegment(kind: .free, bytes: 412_300_000_000)], busy: env["DISKBUSY"].flatMap(Double.init) ?? 3, latencyMs: busyDisk ? 1.8 : 0.4)
    let apps = [CoolingApp(id: "a", name: "Xcode", percent: 21), CoolingApp(id: "b", name: "node", percent: 11)]
    for (sname, busy) in states {
        if let f = stateFilter, !f.contains(sname) { continue }
        for (w, h) in sizes {
            let o = Setup(cooling: args.contains("--fans-on") ? .preview(effort: 0.5, apps: apps) : nil, busy: busy, storage: disk)
            if want("cosmos") { let (p, win) = cosmos(w, h, o); shoot(p, dir + "/cosmos-\(sname)-\(w)x\(h).png"); _ = win }
            if want("instruments") { let (p, win) = instruments(w, h, o); shoot(p, dir + "/instruments-\(sname)-\(w)x\(h).png"); _ = win }
            if want("vitals") { let (p, win) = vitals(w, h, o); shoot(p, dir + "/vitals-\(sname)-\(w)x\(h).png"); _ = win }
        }
    }
}

// MARK: --dials

@MainActor func dials() {
    let cases: [(String, Double, Double, Double)] = [   // name, swap used MiB, swap total MiB, net scale (bytes/s of the biggest app)
        ("swap12.6of14-net999KB", 12902, 14336, 999e3), ("swap999MB-net12.3MB", 999, 2048, 12.3e6), ("swap1.2TB-net999KB", 1_258_291, 1_572_864, 999e3),
    ]
    for (w, h) in [(854, 520), (1150, 650), (1500, 850)] {
        for (name, used, total, net) in cases {
            let panel = InstrumentsPanelView(frame: CGRect(x: 0, y: 0, width: w, height: h))
            let win = host(panel); panel.ui.flat = true; panel.layoutSubtreeIfNeeded()
            var snap = InstrumentsFixture.snapshot(t: 0)
            snap.memory.swapUsedMiB = used; snap.memory.swapTotalMiB = total
            let scale = net / 118e3
            for i in snap.groups.indices { snap.groups[i].netInBytesPerSec = (snap.groups[i].netInBytesPerSec ?? 0) * scale; snap.groups[i].netOutBytesPerSec = (snap.groups[i].netOutBytesPerSec ?? 0) * scale }
            panel.ingest(InstrumentsInput(snap)); panel.scene.settle(); panel.debugAdvance(seconds: 6)
            shoot(panel, "\(dir)/\(name)-\(w)x\(h).png"); _ = win
        }
    }
}

MainActor.assumeIsolated {
    if args.contains("--gif") { gif() } else if args.contains("--fans") { fans() } else if args.contains("--gpu") { gpuShots() } else if args.contains("--dials") { dials() } else { scenes() }
}
