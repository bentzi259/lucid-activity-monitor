import Foundation
import Darwin
import LucidShared

// Root helper daemon. Strictly read-only: it answers "ping" and "sampleAll" and does nothing else.
// It takes no arguments and touches no files or processes (only proc_listallpids / proc_pid_rusage reads).

// The plist that starts this daemon can be edited by the user who installed the app. Refuse to run with a
// variable that changes which code is loaded (see HelperGuard).
let startupEnv = HelperGuard.startupEnvironment()
guard HelperGuard.environmentIsClean(startupEnv) else {
    FileHandle.standardError.write(Data("LucidHelper: refusing to start, unsafe environment: \(HelperGuard.dangerousVariables(in: startupEnv).joined(separator: ", "))\n".utf8))
    exit(HelperGuard.refusalStatus)
}

func ticksToNs(_ t: UInt64) -> UInt64 { MachTime.toNs(t) }

func readSample(pid: Int32) -> ProcSample? {
    var ri = rusage_info_v6()
    let rc = withUnsafeMutablePointer(to: &ri) { p -> Int32 in
        p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
    }
    guard rc == 0 else { return nil }
    var s = ProcSample(pid: pid)
    s.physFootprint = ri.ri_phys_footprint
    s.cpuTimeNs = ticksToNs(ri.ri_user_time &+ ri.ri_system_time)
    s.energyNJ = ri.ri_energy_nj
    s.diskBytesRead = ri.ri_diskio_bytesread
    s.diskBytesWritten = ri.ri_diskio_byteswritten
    s.idleWakeups = ri.ri_pkg_idle_wkups
    s.interruptWakeups = ri.ri_interrupt_wkups
    return s
}

func allPids() -> [Int32] {
    var cap = 4096
    while true {
        var buf = [Int32](repeating: 0, count: cap)
        // proc_listallpids returns a pid COUNT (unlike proc_listpids, which returns bytes).
        let count = proc_listallpids(&buf, Int32(cap * MemoryLayout<Int32>.size))
        if count < 0 { return [] }
        let n = Int(count)
        if n < cap { return Array(buf[0..<n]).filter { $0 > 0 } }
        cap *= 2
    }
}

func snapshot() -> HelperSnapshot {
    let now = ticksToNs(mach_absolute_time())
    var samples: [ProcSample] = []
    for pid in [Int32(0)] + allPids() {
        if let s = readSample(pid: pid) { samples.append(s) }
        else { samples.append(ProcSample(pid: pid)) } // all fields nil = could not read
    }
    return HelperSnapshot(takenAtNs: now, helperUID: getuid(), samples: samples)
}

final class Service: NSObject, LucidHelperProtocol {
    func ping(withReply reply: @escaping (String) -> Void) {
        reply("uid=\(getuid()) pid=\(getpid()) version=\(LucidIDs.helperVersion)")
    }
    func sampleAll(withReply reply: @escaping (Data?, String?) -> Void) {
        let enc = PropertyListEncoder()
        enc.outputFormat = .binary
        do { reply(try enc.encode(snapshot()), nil) }
        catch { reply(nil, "encode failed: \(error)") }
    }
}

let idle = IdleExit()

final class Delegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        // 1. Code requirement, evaluated by the system before any message is delivered.
        c.setCodeSigningRequirement(LucidIDs.clientRequirement)
        // 2. Extra pin: the client must run from the installed app path (ad-hoc signatures have no
        //    certificate to pin, so the identifier alone can be faked). Both checks must pass. The path is read
        //    through the connection's audit token where macOS exposes it (no pid reuse), else through the pid.
        guard ClientCheck.isInstalledClient(path: ClientCheck.clientPath(of: c)) else { return false }
        c.exportedInterface = NSXPCInterface(with: LucidHelperProtocol.self)
        c.exportedObject = Service()
        idle.opened()
        // invalidationHandler runs once per connection (interruption is followed by invalidation
        // only for client-side connections; on the listener side a closed peer invalidates).
        c.invalidationHandler = { idle.closed() }
        c.resume()
        return true
    }
}

let delegate = Delegate()
let listener = NSXPCListener(machServiceName: LucidIDs.helperMachService)
listener.delegate = delegate
listener.resume()
idle.start()
dispatchMain()
