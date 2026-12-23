import Foundation
@preconcurrency import Virtualization
import AppKit

// MARK: - Helpers

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data("error: \(msg)\n".utf8))
    exit(1)
}

func log(_ msg: String) { print(msg); fflush(stdout) }

struct VMConfig: Codable {
    var cpus = 4
    var memoryGB = 8
    var diskGB = 64
    var width = 1920
    var height = 1200
    var sharedFolder: String?
    var sharedReadOnly = false
    var macAddress: String?
}

struct Bundle_ {
    let name: String
    let dir: URL
    var disk: URL { dir.appendingPathComponent("disk.img") }
    var aux: URL { dir.appendingPathComponent("aux.img") }
    var hwModel: URL { dir.appendingPathComponent("hardware-model") }
    var machineID: URL { dir.appendingPathComponent("machine-identifier") }
    var config: URL { dir.appendingPathComponent("config.json") }
    var pidFile: URL { dir.appendingPathComponent("vmrunner.pid") }
    var snapshots: URL { dir.appendingPathComponent("snapshots") }
    var ipsw: URL { dir.appendingPathComponent("restore.ipsw") }
    var exists: Bool { FileManager.default.fileExists(atPath: disk.path) }

    func loadConfig() -> VMConfig {
        guard let d = try? Data(contentsOf: config), let c = try? JSONDecoder().decode(VMConfig.self, from: d) else { return VMConfig() }
        return c
    }
    func save(_ c: VMConfig) {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? e.encode(c).write(to: config)
    }
}

let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("LucidVMs")

func parseArgs(_ args: [String]) -> (pos: [String], opts: [String: String], flags: Set<String>) {
    var pos: [String] = [], opts: [String: String] = [:], flags = Set<String>()
    let valued: Set<String> = ["--name", "--ipsw", "--cpus", "--memory", "--disk", "--width", "--height", "--timeout"]
    var i = 0
    while i < args.count {
        let a = args[i]
        if a.hasPrefix("--") {
            if valued.contains(a), i + 1 < args.count { opts[a] = args[i + 1]; i += 1 } else { flags.insert(a) }
        } else { pos.append(a) }
        i += 1
    }
    return (pos, opts, flags)
}

func fmtBytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

func clone(_ src: URL, _ dst: URL) throws {
    try? FileManager.default.removeItem(at: dst)
    if clonefile(src.path, dst.path, 0) != 0 {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                      userInfo: [NSLocalizedDescriptionKey: "clonefile \(src.lastPathComponent): \(String(cString: strerror(errno)))"])
    }
}

// MARK: - VM configuration

func makeConfiguration(_ b: Bundle_, cfg: VMConfig, hardwareModel: VZMacHardwareModel, machineID: VZMacMachineIdentifier) throws -> VZVirtualMachineConfiguration {
    let c = VZVirtualMachineConfiguration()
    let platform = VZMacPlatformConfiguration()
    platform.hardwareModel = hardwareModel
    platform.machineIdentifier = machineID
    platform.auxiliaryStorage = VZMacAuxiliaryStorage(url: b.aux)
    c.platform = platform
    c.bootLoader = VZMacOSBootLoader()
    c.cpuCount = max(cfg.cpus, VZVirtualMachineConfiguration.minimumAllowedCPUCount)
    c.memorySize = max(UInt64(cfg.memoryGB) << 30, VZVirtualMachineConfiguration.minimumAllowedMemorySize)

    let disk = try VZDiskImageStorageDeviceAttachment(url: b.disk, readOnly: false)
    c.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: disk)]

    let net = VZVirtioNetworkDeviceConfiguration()
    net.attachment = VZNATNetworkDeviceAttachment()
    if let m = cfg.macAddress, let mac = VZMACAddress(string: m) { net.macAddress = mac }
    c.networkDevices = [net]

    let gfx = VZMacGraphicsDeviceConfiguration()
    gfx.displays = [VZMacGraphicsDisplayConfiguration(widthInPixels: cfg.width, heightInPixels: cfg.height, pixelsPerInch: 144)]
    c.graphicsDevices = [gfx]

    c.keyboards = [VZMacKeyboardConfiguration()]
    c.pointingDevices = [VZMacTrackpadConfiguration()]

    let audio = VZVirtioSoundDeviceConfiguration()
    let out = VZVirtioSoundDeviceOutputStreamConfiguration()
    out.sink = VZHostAudioOutputStreamSink()
    audio.streams = [out]
    c.audioDevices = [audio]

    if let folder = cfg.sharedFolder {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDir), isDir.boolValue else {
            throw NSError(domain: "vmrunner", code: 1, userInfo: [NSLocalizedDescriptionKey: "shared folder missing: \(folder)"])
        }
        let fs = VZVirtioFileSystemDeviceConfiguration(tag: VZVirtioFileSystemDeviceConfiguration.macOSGuestAutomountTag)
        fs.share = VZSingleDirectoryShare(directory: VZSharedDirectory(url: URL(fileURLWithPath: folder), readOnly: cfg.sharedReadOnly))
        c.directorySharingDevices = [fs]
    }
    try c.validate()
    return c
}

func loadIdentity(_ b: Bundle_) throws -> (VZMacHardwareModel, VZMacMachineIdentifier) {
    guard let hd = try? Data(contentsOf: b.hwModel), let hw = VZMacHardwareModel(dataRepresentation: hd),
          let md = try? Data(contentsOf: b.machineID), let mid = VZMacMachineIdentifier(dataRepresentation: md)
    else { throw NSError(domain: "vmrunner", code: 2, userInfo: [NSLocalizedDescriptionKey: "VM bundle at \(b.dir.path) is incomplete; run `vmrunner install` first"]) }
    return (hw, mid)
}

// MARK: - install

func fetchImage(ipswArg: String?) async throws -> VZMacOSRestoreImage {
    if let p = ipswArg {
        return try await VZMacOSRestoreImage.image(from: URL(fileURLWithPath: (p as NSString).expandingTildeInPath))
    }
    return try await VZMacOSRestoreImage.latestSupported
}

func remoteSize(_ url: URL) async -> Int64? {
    var r = URLRequest(url: url); r.httpMethod = "HEAD"
    guard let (_, resp) = try? await URLSession.shared.data(for: r), let h = resp as? HTTPURLResponse else { return nil }
    let n = h.expectedContentLength
    return n > 0 ? n : nil
}

func describe(_ image: VZMacOSRestoreImage) async {
    log("Restore image URL:   \(image.url.absoluteString)")
    log("macOS version:       \(image.operatingSystemVersion.majorVersion).\(image.operatingSystemVersion.minorVersion).\(image.operatingSystemVersion.patchVersion) (build \(image.buildVersion))")
    if !image.url.isFileURL, let n = await remoteSize(image.url) { log("Download size:       \(fmtBytes(n))") }
    log("Image supported on this host: \(image.isSupported)")
    if let cfg = image.mostFeaturefulSupportedConfiguration {
        log("Host support:         YES")
        log("  hardware model supported: \(cfg.hardwareModel.isSupported)")
        log("  min CPUs: \(cfg.minimumSupportedCPUCount), min RAM: \(fmtBytes(Int64(cfg.minimumSupportedMemorySize)))")
    } else {
        log("Host support:         NO (no supported configuration on this host)")
    }
    log("Host limits: CPUs \(VZVirtualMachineConfiguration.minimumAllowedCPUCount)-\(VZVirtualMachineConfiguration.maximumAllowedCPUCount), RAM \(fmtBytes(Int64(VZVirtualMachineConfiguration.minimumAllowedMemorySize)))-\(fmtBytes(Int64(VZVirtualMachineConfiguration.maximumAllowedMemorySize)))")
}

final class DownloadDelegate: NSObject, URLSessionDownloadDelegate {
    let sem = DispatchSemaphore(value: 0)
    var error: Error?
    var location: URL?
    var last = Date.distantPast
    let dest: URL
    init(dest: URL) { self.dest = dest }
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite e: Int64) {
        if Date().timeIntervalSince(last) > 5 { last = Date(); log("  downloaded \(fmtBytes(w)) / \(fmtBytes(e))") }
    }
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo loc: URL) {
        do { try? FileManager.default.removeItem(at: dest); try FileManager.default.moveItem(at: loc, to: dest) } catch { self.error = error }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) { if let e { error = e }; sem.signal() }
}

func download(_ url: URL, to dest: URL) async throws {
    let d = DownloadDelegate(dest: dest)
    let session = URLSession(configuration: .default, delegate: d, delegateQueue: nil)
    session.downloadTask(with: url).resume()
    await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
        DispatchQueue.global().async { d.sem.wait(); k.resume() }
    }
    if let e = d.error { throw e }
}

var installerRef: VZMacOSInstaller?

func cmdInstall(_ b: Bundle_, opts: [String: String], flags: Set<String>) async throws {
    let image = try await fetchImage(ipswArg: opts["--ipsw"])
    await describe(image)
    if flags.contains("--dry-run") { log("\n--dry-run: nothing downloaded or created."); return }
    if b.exists { fail("VM '\(b.name)' already exists at \(b.dir.path). Remove it or use --name.") }
    guard let req = image.mostFeaturefulSupportedConfiguration else { fail("this host cannot run that restore image") }

    var cfg = VMConfig()
    if let v = opts["--cpus"], let n = Int(v) { cfg.cpus = n }
    if let v = opts["--memory"], let n = Int(v) { cfg.memoryGB = n }
    if let v = opts["--disk"], let n = Int(v) { cfg.diskGB = n }
    if let v = opts["--width"], let n = Int(v) { cfg.width = n }
    if let v = opts["--height"], let n = Int(v) { cfg.height = n }
    cfg.cpus = max(cfg.cpus, req.minimumSupportedCPUCount)
    cfg.memoryGB = max(cfg.memoryGB, Int((req.minimumSupportedMemorySize + (1 << 30) - 1) >> 30))

    try FileManager.default.createDirectory(at: b.dir, withIntermediateDirectories: true)
    var ipswURL = image.url
    if !image.url.isFileURL {
        log("Downloading restore image to \(b.ipsw.path) ...")
        try await download(image.url, to: b.ipsw)
        ipswURL = b.ipsw
    }

    let machineID = VZMacMachineIdentifier()
    try req.hardwareModel.dataRepresentation.write(to: b.hwModel)
    try machineID.dataRepresentation.write(to: b.machineID)
    _ = try VZMacAuxiliaryStorage(creatingStorageAt: b.aux, hardwareModel: req.hardwareModel, options: [])

    FileManager.default.createFile(atPath: b.disk.path, contents: nil)
    let fh = try FileHandle(forWritingTo: b.disk)
    try fh.truncate(atOffset: UInt64(cfg.diskGB) << 30)   // sparse
    try fh.close()
    b.save(cfg)

    let vmCfg = try makeConfiguration(b, cfg: cfg, hardwareModel: req.hardwareModel, machineID: machineID)
    let vm = await MainActor.run { VZVirtualMachine(configuration: vmCfg) }
    log("Installing macOS (this takes a while) ...")
    let installer = await MainActor.run { VZMacOSInstaller(virtualMachine: vm, restoringFromImageAt: ipswURL) }
    installerRef = installer
    let obs = installer.progress.observe(\.fractionCompleted, options: [.new]) { p, _ in
        log(String(format: "  install %.0f%%", p.fractionCompleted * 100))
    }
    try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
        DispatchQueue.main.async {
            installer.install { r in switch r { case .success: k.resume(); case .failure(let e): k.resume(throwing: e) } }
        }
    }
    obs.invalidate()
    log("\nInstalled. Next: `vmrunner run` (GUI) and click through Setup Assistant (create a user account).")
}

// MARK: - run

final class VMDelegate: NSObject, VZVirtualMachineDelegate, NSApplicationDelegate, NSWindowDelegate {
    var vm: VZVirtualMachine!
    var b: Bundle_
    var headless: Bool
    var window: NSWindow?
    var view: VZVirtualMachineView?
    init(b: Bundle_, headless: Bool) { self.b = b; self.headless = headless }
    func guestDidStop(_ vm: VZVirtualMachine) { log("Guest stopped."); cleanupAndExit(0) }
    func virtualMachine(_ vm: VZVirtualMachine, didStopWithError error: Error) { log("VM error: \(error)"); cleanupAndExit(1) }
    func cleanupAndExit(_ code: Int32) { try? FileManager.default.removeItem(at: b.pidFile); exit(code) }
    func windowWillClose(_ n: Notification) { forceStop() }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    func forceStop() {
        vm.stop { _ in self.cleanupAndExit(0) }
    }
    func gracefulStop() {
        log("Stopping (requestStop, force after 30s) ...")
        try? vm.requestStop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { self.forceStop() }
    }
}

var delegateRef: VMDelegate?
var sigSources: [DispatchSourceSignal] = []

func cmdRun(_ b: Bundle_, flags: Set<String>) throws {
    guard b.exists else { fail("no VM '\(b.name)'; run `vmrunner install` first") }
    if let s = try? String(contentsOf: b.pidFile, encoding: .utf8), let pid = Int32(s.trimmingCharacters(in: .whitespacesAndNewlines)), kill(pid, 0) == 0 {
        fail("VM '\(b.name)' already running (pid \(pid)). Use `vmrunner stop`.")
    }
    var cfg = b.loadConfig()
    if cfg.macAddress == nil { cfg.macAddress = VZMACAddress.randomLocallyAdministered().string; b.save(cfg) }   // stable MAC => findable DHCP lease
    let (hw, mid) = try loadIdentity(b)
    let vmCfg = try makeConfiguration(b, cfg: cfg, hardwareModel: hw, machineID: mid)
    let headless = flags.contains("--headless")
    let d = VMDelegate(b: b, headless: headless)
    delegateRef = d
    d.vm = VZVirtualMachine(configuration: vmCfg)
    d.vm.delegate = d
    try "\(getpid())".write(to: b.pidFile, atomically: true, encoding: .utf8)

    for sig in [SIGTERM, SIGINT] {
        signal(sig, SIG_IGN)
        let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        s.setEventHandler { d.gracefulStop() }
        s.resume(); sigSources.append(s)
    }

    let app = NSApplication.shared
    app.delegate = d
    if headless {
        app.setActivationPolicy(.prohibited)
    } else {
        app.setActivationPolicy(.regular)
        let view = VZVirtualMachineView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))
        view.virtualMachine = d.vm
        view.capturesSystemKeys = true
        view.automaticallyReconfiguresDisplay = true
        let w = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "Lucid test VM (\(b.name))"
        w.contentView = view
        w.delegate = d
        w.center()
        d.window = w
        d.view = view
        if flags.contains("--background") {
            // visible to the window server (so it can be captured) but never steals focus
            app.setActivationPolicy(.accessory)
            w.level = .normal
            w.orderBack(nil)
        } else {
            w.makeKeyAndOrderFront(nil)
            app.activate(ignoringOtherApps: true)
        }
    }
    startControlServer(d)
    d.vm.start { r in
        switch r {
        case .success:
            log("VM '\(b.name)' started\(cfg.sharedFolder.map { " (shared: \($0) -> /Volumes/My Shared Files)" } ?? "").")
        case .failure(let e): log("start failed: \(e)"); d.cleanupAndExit(1)
        }
    }
    app.run()
}

// MARK: - share / snapshot / restore / stop

func cmdShare(_ b: Bundle_, pos: [String], flags: Set<String>) {
    var cfg = b.loadConfig()
    if flags.contains("--clear") { cfg.sharedFolder = nil; b.save(cfg); log("Shared folder cleared."); return }
    guard let p = pos.first else { fail("usage: vmrunner share <host-folder> [--read-only] | --clear") }
    let path = URL(fileURLWithPath: (p as NSString).expandingTildeInPath).standardizedFileURL.path
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { fail("not a directory: \(path)") }
    cfg.sharedFolder = path
    cfg.sharedReadOnly = flags.contains("--read-only")
    b.save(cfg)
    log("Shared folder set: \(path)\(cfg.sharedReadOnly ? " (read-only)" : "")\nApplies on next `vmrunner run`; inside the guest it appears at /Volumes/My Shared Files.")
}

func isRunning(_ b: Bundle_) -> Int32? {
    if let s = try? String(contentsOf: b.pidFile, encoding: .utf8), let pid = Int32(s.trimmingCharacters(in: .whitespacesAndNewlines)), kill(pid, 0) == 0 { return pid }
    return nil
}

let snapFiles = ["disk.img", "aux.img", "hardware-model", "machine-identifier", "config.json"]

func cmdSnapshot(_ b: Bundle_, pos: [String]) throws {
    guard b.exists else { fail("no VM '\(b.name)'") }
    if isRunning(b) != nil { fail("VM is running; `vmrunner stop` first (a clean shutdown gives a consistent snapshot).") }
    let tag = pos.first ?? "clean"
    let d = b.snapshots.appendingPathComponent(tag)
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    for f in snapFiles where FileManager.default.fileExists(atPath: b.dir.appendingPathComponent(f).path) {
        try clone(b.dir.appendingPathComponent(f), d.appendingPathComponent(f))
    }
    log("Snapshot '\(tag)' saved (APFS clone, ~no extra space until the VM diverges): \(d.path)")
}

func cmdRestore(_ b: Bundle_, pos: [String]) throws {
    let tag = pos.first ?? "clean"
    let d = b.snapshots.appendingPathComponent(tag)
    guard FileManager.default.fileExists(atPath: d.appendingPathComponent("disk.img").path) else { fail("no snapshot '\(tag)' in \(b.snapshots.path)") }
    if isRunning(b) != nil { fail("VM is running; `vmrunner stop` first.") }
    for f in snapFiles where FileManager.default.fileExists(atPath: d.appendingPathComponent(f).path) {
        try clone(d.appendingPathComponent(f), b.dir.appendingPathComponent(f))
    }
    log("Restored '\(b.name)' from snapshot '\(tag)'.")
}

func cmdList(_ b: Bundle_) {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: b.snapshots.path)) ?? []
    log("VM '\(b.name)': \(b.exists ? "installed" : "not installed") at \(b.dir.path)")
    if let pid = isRunning(b) { log("  running (pid \(pid))") }
    log("  snapshots: \(names.isEmpty ? "none" : names.sorted().joined(separator: ", "))")
    log("  shared folder: \(b.loadConfig().sharedFolder ?? "none")")
}

func cmdStop(_ b: Bundle_, flags: Set<String>) {
    guard let pid = isRunning(b) else { log("VM '\(b.name)' is not running."); return }
    kill(pid, flags.contains("--force") ? SIGKILL : SIGTERM)
    log("Sent \(flags.contains("--force") ? "SIGKILL" : "SIGTERM") to pid \(pid)\(flags.contains("--force") ? "" : " (graceful stop, forced after 30s)").")
    if flags.contains("--force") { try? FileManager.default.removeItem(at: b.pidFile) }
}


// MARK: - control socket (type / key / click / screenshot against a running GUI VM)

let keyCodes: [Character: (UInt16, Bool)] = {
    var m: [Character: (UInt16, Bool)] = [:]
    let rows: [(String, [UInt16])] = [
        ("abcdefghijklmnopqrstuvwxyz", [0,11,8,2,14,3,5,4,34,38,40,37,46,45,31,35,12,15,1,17,32,9,13,7,16,6]),
        ("1234567890", [18,19,20,21,23,22,26,28,25,29]),
    ]
    for (chars, codes) in rows { for (c, k) in zip(chars, codes) { m[c] = (k, false); if c.isLetter { m[Character(c.uppercased())] = (k, true) } } }
    let shifted: [Character: Character] = ["!":"1","@":"2","#":"3","$":"4","%":"5","^":"6","&":"7","*":"8","(":"9",")":"0","_":"-","+":"=","{":"[","}":"]","|":"\\",":":";","\"":"'","<":",",">":".","?":"/","~":"`"]
    let plain: [Character: UInt16] = ["-":27,"=":24,"[":33,"]":30,"\\":42,";":41,"'":39,",":43,".":47,"/":44,"`":50," ":49,"\t":48,"\n":36]
    for (c, k) in plain { m[c] = (k, false) }
    for (s, b) in shifted { m[s] = (plain[b] ?? m[b]!.0, true) }
    return m
}()
let namedKeys: [String: UInt16] = ["return":36,"enter":36,"tab":48,"space":49,"delete":51,"backspace":51,"escape":53,"esc":53,
    "left":123,"right":124,"down":125,"up":126,"home":115,"end":119,"pageup":116,"pagedown":121,"f1":122,"f2":120,"f3":99,"f4":118]

@MainActor func sendKey(_ view: VZVirtualMachineView, code: UInt16, chars: String, shift: Bool, mods: NSEvent.ModifierFlags = []) {
    var f = mods; if shift { f.insert(.shift) }
    let wn = view.window?.windowNumber ?? 0
    let ts = { ProcessInfo.processInfo.systemUptime }
    // modifier keys must be pressed as real flagsChanged events for the guest to see them
    let modKeys: [(NSEvent.ModifierFlags, UInt16)] = [(.command, 55), (.shift, 56), (.option, 58), (.control, 59)]
    var held: NSEvent.ModifierFlags = []
    func dev(_ m: NSEvent.ModifierFlags) -> NSEvent.ModifierFlags {   // add device-dependent left-key bits
        var r = m
        if m.contains(.shift) { r.formUnion(NSEvent.ModifierFlags(rawValue: 0x2)) }
        if m.contains(.control) { r.formUnion(NSEvent.ModifierFlags(rawValue: 0x1)) }
        if m.contains(.option) { r.formUnion(NSEvent.ModifierFlags(rawValue: 0x20)) }
        if m.contains(.command) { r.formUnion(NSEvent.ModifierFlags(rawValue: 0x8)) }
        return r
    }
    for (m, kc) in modKeys where f.contains(m) {
        held.insert(m)
        if let e = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: dev(held), timestamp: ts(), windowNumber: wn, context: nil,
                                    characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: kc) { view.flagsChanged(with: e) }
    }
    if !f.isEmpty { usleep(15000) }
    for type in [NSEvent.EventType.keyDown, .keyUp] {
        if type == .keyUp && !f.isEmpty { usleep(15000) }
        if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: dev(f), timestamp: ts(),
                                    windowNumber: wn, context: nil, characters: chars, charactersIgnoringModifiers: chars.lowercased(),
                                    isARepeat: false, keyCode: code) {
            if type == .keyDown { view.keyDown(with: e) } else { view.keyUp(with: e) }
        }
    }
    for (m, kc) in modKeys.reversed() where f.contains(m) {
        held.remove(m)
        if let e = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: dev(held), timestamp: ts(), windowNumber: wn, context: nil,
                                    characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: kc) { view.flagsChanged(with: e) }
    }
}

@MainActor func sendClick(_ view: VZVirtualMachineView, x: Double, y: Double, count: Int = 1) {
    let tb = (view.window?.frame.height ?? view.bounds.height) - view.bounds.height   // screenshot includes the title bar
    let p = NSPoint(x: x, y: view.bounds.height - (y - tb))
    let wp = view.convert(p, to: nil)
    let wn = view.window?.windowNumber ?? 0
    for _ in 0..<count {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let e = NSEvent.mouseEvent(with: type, location: wp, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: wn, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                if type == .leftMouseDown { view.mouseDown(with: e) } else { view.mouseUp(with: e) }
            }
        }
    }
}

@MainActor func sendMove(_ view: VZVirtualMachineView, x: Double, y: Double) {
    let tb = (view.window?.frame.height ?? view.bounds.height) - view.bounds.height
    let wp = view.convert(NSPoint(x: x, y: view.bounds.height - (y - tb)), to: nil)
    if let e = NSEvent.mouseEvent(with: .mouseMoved, location: wp, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                  windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
        view.mouseMoved(with: e)
    }
}

@MainActor func screenshot(_ d: VMDelegate, to path: String) -> String {
    guard let w = d.window, let v = d.view else { return "error: no window (run without --headless)" }
    var img: CGImage? = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(w.windowNumber), [.boundsIgnoreFraming, .nominalResolution])
    if img == nil || img!.width < 10 {
        if let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) { v.cacheDisplay(in: v.bounds, to: rep); img = rep.cgImage }
    }
    guard let cg = img else { return "error: capture failed" }
    let rep = NSBitmapImageRep(cgImage: cg)
    guard let png = rep.representation(using: .png, properties: [:]) else { return "error: png" }
    do { try png.write(to: URL(fileURLWithPath: path)) } catch { return "error: \(error)" }
    return "ok \(cg.width)x\(cg.height) \(path)"
}

@MainActor func handleControl(_ d: VMDelegate, _ line: String) -> String {
    guard let v = d.view else { return "error: no view" }
    let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
    let cmd = parts[0], arg = parts.count > 1 ? parts[1] : ""
    switch cmd {
    case "type":
        let text = arg.replacingOccurrences(of: "\\n", with: "\n")
        for ch in text {
            guard let (code, shift) = keyCodes[ch] else { return "error: no keycode for '\(ch)'" }
            sendKey(v, code: code, chars: String(ch), shift: shift)
        }
        return "ok"
    case "key":
        // "cmd+shift+a" / "return" / "tab"
        var mods: NSEvent.ModifierFlags = []; var name = ""
        for p in arg.lowercased().split(separator: "+").map(String.init) {
            switch p { case "cmd", "command": mods.insert(.command); case "shift": mods.insert(.shift)
                       case "ctrl", "control": mods.insert(.control); case "opt", "alt", "option": mods.insert(.option)
                       default: name = p }
        }
        if let c = namedKeys[name] { sendKey(v, code: c, chars: name == "return" ? "\r" : (name == "delete" || name == "backspace" ? "\u{7f}" : (name == "tab" ? "\t" : (name == "escape" || name == "esc" ? "\u{1b}" : ""))), shift: false, mods: mods); return "ok" }
        if name.count == 1, let (c, _) = keyCodes[Character(name)] { sendKey(v, code: c, chars: name, shift: false, mods: mods); return "ok" }
        return "error: unknown key \(name)"
    case "click", "dblclick", "move":
        let n = arg.split(separator: " ").compactMap { Double($0) }
        guard n.count == 2 else { return "error: usage \(cmd) x y" }
        sendMove(v, x: n[0], y: n[1])
        if cmd != "move" { sendClick(v, x: n[0], y: n[1], count: cmd == "dblclick" ? 2 : 1) }
        return "ok"
    case "screenshot": return screenshot(d, to: arg)
    case "size": return "ok \(Int(v.bounds.width))x\(Int(v.bounds.height))"
    default: return "error: unknown command"
    }
}

var controlThread: Thread?
func startControlServer(_ d: VMDelegate) {
    let path = d.b.dir.appendingPathComponent("control.sock").path
    unlink(path)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    var addr = sockaddr_un(); addr.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutablePointer(to: &addr.sun_path.0) { p in _ = path.withCString { strncpy(p, $0, 103) } }
    let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    guard ok == 0, listen(fd, 4) == 0 else { log("control socket failed"); return }
    chmod(path, 0o600)
    let t = Thread {
        while true {
            let c = accept(fd, nil, nil); if c < 0 { continue }
            var buf = [UInt8](repeating: 0, count: 65536)
            let n = read(c, &buf, buf.count)
            if n > 0 {
                let line = String(decoding: buf[0..<n], as: UTF8.self).trimmingCharacters(in: .newlines)
                var reply = ""
                DispatchQueue.main.sync { reply = MainActor.assumeIsolated { handleControl(d, line) } }
                _ = reply.withCString { write(c, $0, strlen($0)) }
            }
            close(c)
        }
    }
    controlThread = t; t.start()
}

func controlClient(_ b: Bundle_, _ line: String) -> String {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    var addr = sockaddr_un(); addr.sun_family = sa_family_t(AF_UNIX)
    let path = b.dir.appendingPathComponent("control.sock").path
    withUnsafeMutablePointer(to: &addr.sun_path.0) { p in _ = path.withCString { strncpy(p, $0, 103) } }
    let r = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    if r != 0 { fail("cannot reach VM control socket (is `vmrunner run` active in GUI/--background mode?)") }
    _ = line.withCString { write(fd, $0, strlen($0)) }
    var buf = [UInt8](repeating: 0, count: 4096)
    let n = read(fd, &buf, buf.count); close(fd)
    return n > 0 ? String(decoding: buf[0..<n], as: UTF8.self) : "error: no reply"
}

// MARK: - network helpers (ip / ssh / scp)

func normMAC(_ s: String) -> String { s.split(separator: ":").map { String(Int($0, radix: 16) ?? 0, radix: 16) }.joined(separator: ":") }

func guestIP(_ b: Bundle_) -> String? {
    guard let mac = b.loadConfig().macAddress, let txt = try? String(contentsOfFile: "/var/db/dhcpd_leases", encoding: .utf8) else { return nil }
    let want = normMAC(mac)
    var best: (UInt64, String)?
    for block in txt.components(separatedBy: "}") {
        var ip = "", hw = "", lease: UInt64 = 0
        for l in block.split(separator: "\n") {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("ip_address=") { ip = String(t.dropFirst(11)) }
            if t.hasPrefix("hw_address=1,") { hw = String(t.dropFirst(13)) }
            if t.hasPrefix("lease=0x") { lease = UInt64(t.dropFirst(8), radix: 16) ?? 0 }
        }
        if !ip.isEmpty, normMAC(hw) == want, best == nil || lease >= best!.0 { best = (lease, ip) }
    }
    return best?.1
}

func sshBaseArgs(_ ip: String) -> [String] {
    ["-i", root.appendingPathComponent("ssh/id_ed25519").path, "-o", "IdentitiesOnly=yes", "-o", "StrictHostKeyChecking=no",
     "-o", "UserKnownHostsFile=/dev/null", "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=5"]
}

func runTool(_ path: String, _ args: [String]) -> Never {
    let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
    do { try p.run() } catch { fail("\(error)") }
    p.waitUntilExit(); exit(p.terminationStatus)
}

func cmdWait(_ b: Bundle_, timeout: Int) -> Never {
    let end = Date().addingTimeInterval(Double(timeout))
    while Date() < end {
        if let ip = guestIP(b) {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            p.arguments = sshBaseArgs(ip) + ["tester@\(ip)", "true"]
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            if (try? p.run()) != nil { p.waitUntilExit(); if p.terminationStatus == 0 { print(ip); exit(0) } }
        }
        sleep(3)
    }
    fail("timed out waiting for ssh")
}

// MARK: - main

let usage = """
vmrunner — minimal macOS VM runner (Virtualization.framework only)

  vmrunner install [--dry-run] [--ipsw <file>] [--cpus 4] [--memory 8] [--disk 64] [--width 1920] [--height 1200]
  vmrunner run [--headless | --background]   (--background: window behind others, no focus steal, controllable)
  vmrunner type "text" | key <name[+mods]> | click x y | dblclick x y | move x y | screenshot out.png   (drive a running GUI/--background VM)
  vmrunner ip | wait-ssh [--timeout 180] | ssh <command...> | scp <src...> :<guest-dest>   (guest user tester, key ~/LucidVMs/ssh/id_ed25519)
  vmrunner share <host-folder> [--read-only] | --clear
  vmrunner snapshot [tag]      (default tag: clean; VM must be stopped)
  vmrunner restore  [tag]
  vmrunner list
  vmrunner stop [--force]

All commands accept --name <vm> (default: lucid-test). Bundles live in ~/LucidVMs/<name>/.
"""

let all = Array(CommandLine.arguments.dropFirst())
guard let sub = all.first else { print(usage); exit(0) }
let (pos, opts, flags) = parseArgs(Array(all.dropFirst()))
let bundle = Bundle_(name: opts["--name"] ?? "lucid-test", dir: root.appendingPathComponent(opts["--name"] ?? "lucid-test"))

do {
    switch sub {
    case "install":
        Task { do { try await cmdInstall(bundle, opts: opts, flags: flags); exit(0) } catch { fail("\(error)") } }
        RunLoop.main.run()
    case "run": try cmdRun(bundle, flags: flags)
    case "share": cmdShare(bundle, pos: pos, flags: flags)
    case "snapshot": try cmdSnapshot(bundle, pos: pos)
    case "restore": try cmdRestore(bundle, pos: pos)
    case "list": cmdList(bundle)
    case "stop": cmdStop(bundle, flags: flags)
    case "type": print(controlClient(bundle, "type " + pos.joined(separator: " ")))
    case "ip": if let ip = guestIP(bundle) { print(ip) } else { fail("no DHCP lease for this VM yet") }
    case "wait-ssh": cmdWait(bundle, timeout: Int(opts["--timeout"] ?? "") ?? 180)
    case "ssh":
        guard let ip = guestIP(bundle) else { fail("no DHCP lease; is the VM running?") }
        runTool("/usr/bin/ssh", sshBaseArgs(ip) + ["tester@\(ip)"] + pos)
    case "scp":   // vmrunner scp <local...> :<remote-dir-or-file>   or   vmrunner scp :<remote> <local>
        guard let ip = guestIP(bundle) else { fail("no DHCP lease; is the VM running?") }
        let a = pos.map { $0.hasPrefix(":") ? "tester@\(ip)" + $0 : $0 }
        runTool("/usr/bin/scp", sshBaseArgs(ip) + ["-r"] + a)
    case "size": print(controlClient(bundle, "size"))
    case "key": print(controlClient(bundle, "key " + pos.joined(separator: " ")))
    case "click", "dblclick", "move": print(controlClient(bundle, "\(sub) " + pos.joined(separator: " ")))
    case "screenshot": print(controlClient(bundle, "screenshot " + URL(fileURLWithPath: pos.first ?? "shot.png").standardizedFileURL.path))
    case "-h", "--help", "help": print(usage)
    default: print(usage); exit(2)
    }
} catch { fail("\(error)") }
