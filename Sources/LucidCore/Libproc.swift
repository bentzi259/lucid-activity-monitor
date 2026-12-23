import Foundation
import Darwin
import LucidShared

/// Thin wrappers over libproc / sysctl. Every call can fail for other users' processes.
enum Libproc {
    @inline(__always) static func machToNs(_ t: UInt64) -> UInt64 { MachTime.toNs(t) }

    @inline(__always) static func nowNs() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    typealias RespFn = @convention(c) (pid_t) -> pid_t
    static let respFn: RespFn? = {
        guard let sym = dlsym(dlopen(nil, RTLD_NOW), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(sym, to: RespFn.self)
    }()

    static func allPids() -> [Int32] {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [] }
        var a = [Int32](repeating: 0, count: Int(n) + 64)
        let r = proc_listallpids(&a, Int32(a.count * MemoryLayout<Int32>.size))
        guard r > 0 else { return [] }
        return Array(a.prefix(Int(r)))
    }

    static func path(_ pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(pid, &buf, 4096)
        guard n > 0 else { return nil }
        return String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    struct KInfo {
        var ppid: Int32
        var uid: UInt32
        var startSec: Int
        var comm: String
    }

    static func kinfo(_ pid: Int32) -> KInfo? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var ki = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &ki, &size, nil, 0) == 0, size > 0 else { return nil }
        let comm = withUnsafeBytes(of: &ki.kp_proc.p_comm) { raw -> String in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
        return KInfo(ppid: ki.kp_eproc.e_ppid, uid: ki.kp_eproc.e_ucred.cr_uid,
                     startSec: Int(ki.kp_proc.p_starttime.tv_sec), comm: comm)
    }

    /// Parent pid from the short BSD info (one proc_pidinfo call, no sysctl). nil when unreadable.
    static func ppid(_ pid: Int32) -> Int32? {
        var bi = proc_bsdshortinfo()
        let r = proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &bi, Int32(MemoryLayout<proc_bsdshortinfo>.size))
        return r == Int32(MemoryLayout<proc_bsdshortinfo>.size) ? Int32(bitPattern: bi.pbsi_ppid) : nil
    }

    /// Resource coalition id (PROC_PIDCOALITIONINFO = 20, not in the SDK headers; the struct starts with two u64 ids, the 72-byte buffer is larger than needed). 0 when unreadable.
    static func coalition(_ pid: Int32) -> UInt64 {
        var buf = [UInt64](repeating: 0, count: 9)
        let r = proc_pidinfo(pid, 20, 0, &buf, 72)
        return r > 0 ? buf[0] : 0
    }

    static func rusage(_ pid: Int32) -> rusage_info_v6? {
        var ru = rusage_info_v6()
        let r = withUnsafeMutablePointer(to: &ru) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
        }
        return r == 0 ? ru : nil
    }

    static func sysctlInt(_ name: String) -> Int64? {
        if let p = MachineProfile.active, p.owns(name) { return p.sysctl(name).flatMap { Int64($0) } }   // LUCID_MACHINE
        var v: Int64 = 0
        var s = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &v, &s, nil, 0) == 0 else { return nil }
        return s == 4 ? Int64(Int32(truncatingIfNeeded: v)) : v
    }

    /// Outermost ".app" directory in a path, e.g. /Applications/Foo.app for .../Foo.app/Contents/.../Helper.app/....
    static func outerAppBundle(_ path: String) -> String? {
        if let r = path.range(of: ".app/") { return String(path[..<r.lowerBound]) + ".app" }
        return path.hasSuffix(".app") ? path : nil
    }
}

// MARK: Per-process extras (own-uid processes only)

extension Libproc {
    /// Thread count (PROC_PIDTASKINFO). nil when unreadable.
    static func threadCount(_ pid: Int32) -> Int? {
        var ti = proc_taskinfo()
        let r = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, Int32(MemoryLayout<proc_taskinfo>.size))
        return r > 0 ? Int(ti.pti_threadnum) : nil
    }

    /// Current working folder (PROC_PIDVNODEPATHINFO). nil when unreadable or empty.
    static func cwd(_ pid: Int32) -> String? {
        var vi = proc_vnodepathinfo()
        let r = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vi, Int32(MemoryLayout<proc_vnodepathinfo>.size))
        guard r > 0 else { return nil }
        let s = withUnsafeBytes(of: &vi.pvi_cdir.vip_path) { raw -> String in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return s.isEmpty ? nil : s
    }

    /// TCP LISTEN ports of a process (PROC_PIDLISTFDS, then PROC_PIDFDSOCKETINFO for each socket fd).
    /// nil when the fd list cannot be read.
    static func listeningPorts(_ pid: Int32) -> [UInt16]? {
        let need = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard need > 0 else { return need == 0 ? [] : nil }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(need) / stride + 8)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride))
        guard got > 0 else { return nil }
        var ports = Set<UInt16>()
        for i in 0..<(Int(got) / stride) where fds[i].proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var si = socket_fdinfo()
            let r = proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDSOCKETINFO, &si, Int32(MemoryLayout<socket_fdinfo>.size))
            guard r > 0, si.psi.soi_kind == Int32(SOCKINFO_TCP), si.psi.soi_proto.pri_tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { continue }
            let p = UInt16(truncatingIfNeeded: si.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport)
            ports.insert(UInt16(bigEndian: p))
        }
        return ports.sorted()
    }
}
