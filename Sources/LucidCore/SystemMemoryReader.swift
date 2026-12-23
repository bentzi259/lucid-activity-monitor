import Foundation
import Darwin

enum SystemMemoryReader {
    /// One send right for the life of the process: `mach_host_self()` adds a user reference on every call.
    static let hostPort: mach_port_t = mach_host_self()
    static let totalRAM: UInt64 = UInt64(Libproc.sysctlInt("hw.memsize") ?? 0)
    static let pageSize: UInt64 = UInt64(Libproc.sysctlInt("hw.pagesize") ?? 16384)

    /// Formulas from research 02 section 4 (host_statistics64, classic Activity Monitor definitions).
    /// `previous`: returned when the kernel calls fail, so a failed read does not show "all memory free".
    static func read(previous: SystemMemory? = nil) -> SystemMemory {
        var cnt = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        var vs = vm_statistics64_data_t()
        let rc = withUnsafeMutablePointer(to: &vs) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(cnt)) {
                host_statistics64(hostPort, HOST_VM_INFO64, $0, &cnt)
            }
        }
        if rc != KERN_SUCCESS, let previous { return previous }
        let ps = pageSize
        let purgeable = UInt64(vs.purgeable_count)
        let app = (UInt64(vs.internal_page_count) > purgeable ? UInt64(vs.internal_page_count) - purgeable : 0) &* ps
        let wired = UInt64(vs.wire_count) &* ps
        let compressed = UInt64(vs.compressor_page_count) &* ps
        let cached = (UInt64(vs.external_page_count) &+ purgeable) &* ps
        let used = app &+ wired &+ compressed &+ cached
        let free = totalRAM > used ? totalRAM - used : 0

        var sw = xsw_usage()
        var sz = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &sw, &sz, nil, 0) != 0 { sw = xsw_usage() }
        let pressure = Int(Libproc.sysctlInt("kern.memorystatus_vm_pressure_level") ?? 1)
        return SystemMemory(total: totalRAM, app: app, wired: wired, compressed: compressed, cached: cached, free: free,
                            swapUsedMiB: Double(sw.xsu_used) / 1_048_576, swapTotalMiB: Double(sw.xsu_total) / 1_048_576,
                            pressureLevel: pressure)
    }
}
