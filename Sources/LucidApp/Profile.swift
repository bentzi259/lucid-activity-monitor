import Foundation

/// LUCID_PROFILE=1: CPU time per part of the 1 Hz update, printed every 60 s (measurement only; off by default).
@MainActor
enum Prof {
    nonisolated static let on = ProcessInfo.processInfo.environment["LUCID_PROFILE"] == "1"
    private static var totals: [String: UInt64] = [:]
    private static var order: [String] = []
    private static var startedNs: UInt64 = 0
    private static var mainStartNs: UInt64 = 0
    private static var procStartNs: UInt64 = 0
    private static var ticks = 0

    nonisolated static func threadNs() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }
    nonisolated static func procNs() -> UInt64 { clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) }
    nonisolated static func wallNs() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    /// Times `body` on the calling (main) thread.
    @inline(__always)
    static func time<R>(_ name: String, _ body: () -> R) -> R {
        guard on else { return body() }
        let t = threadNs()
        let r = body()
        add(name, threadNs() &- t)
        return r
    }

    private static var counts: [String: Int] = [:]
    static func count(_ name: String) { if on { counts[name, default: 0] += 1 } }
    static func add(_ name: String, _ ns: UInt64) {
        if totals[name] == nil { order.append(name) }
        totals[name, default: 0] &+= ns
    }

    /// Call once per tick on the main thread.
    static func tick() {
        guard on else { return }
        let now = wallNs()
        if startedNs == 0 { startedNs = now; mainStartNs = threadNs(); procStartNs = procNs(); totals = [:]; order = []; ticks = 0; _ = ThreadCPU.delta(); return }
        ticks += 1
        let secs = Double(now &- startedNs) / 1e9
        guard secs >= 60 else { return }
        func pct(_ ns: UInt64) -> String { String(format: "%.2f%%", Double(ns) / 1e9 / secs * 100) }
        var line = "LUCID_PROFILE \(String(format: "%.0f", secs)) s, \(ticks) ticks: process \(pct(procNs() &- procStartNs)), main thread \(pct(threadNs() &- mainStartNs))"
        for k in order { line += ", \(k) \(pct(totals[k] ?? 0))" }
        for (k, v) in counts.sorted(by: { $0.key < $1.key }) { line += ", \(k) x\(v)" }
        counts = [:]
        print(line)
        print("LUCID_PROFILE threads: " + ThreadCPU.delta().prefix(12).map { "\($0.label) \(pct($0.ns))" }.joined(separator: ", "))
        fflush(stdout)
        startedNs = 0
    }
}

/// LUCID_PROFILE=1: CPU time per thread (by name or dispatch queue label) over the same 60 s window.
/// Diagnostics only: it reads another thread's `dispatch_qaddr`, which is racy, so a rare crash is possible while profiling (LUCID_PROFILE=1).
enum ThreadCPU {
    struct Row { var label: String; var ns: UInt64 }
    /// thread id -> (label, cpu ns at last read)
    nonisolated(unsafe) private static var last: [UInt64: (String, UInt64)] = [:]

    /// Returns per-label CPU since the previous call (threads that ended in between are missed).
    static func delta() -> [Row] {
        var list: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return [] }
        defer {
            for i in 0..<Int(count) { mach_port_deallocate(mach_task_self_, list[i]) }
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), vm_size_t(Int(count) * MemoryLayout<thread_t>.size))
        }
        var now: [UInt64: (String, UInt64)] = [:]
        var by: [String: UInt64] = [:]
        for i in 0..<Int(count) {
            let th = list[i]
            var ext = thread_extended_info()
            var n = mach_msg_type_number_t(MemoryLayout<thread_extended_info>.size / MemoryLayout<natural_t>.size)
            let r1 = withUnsafeMutablePointer(to: &ext) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { thread_info(th, thread_flavor_t(THREAD_EXTENDED_INFO), $0, &n) } }
            guard r1 == KERN_SUCCESS else { continue }
            var idi = thread_identifier_info()
            var n2 = mach_msg_type_number_t(MemoryLayout<thread_identifier_info>.size / MemoryLayout<natural_t>.size)
            let r2 = withUnsafeMutablePointer(to: &idi) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n2)) { thread_info(th, thread_flavor_t(THREAD_IDENTIFIER_INFO), $0, &n2) } }
            guard r2 == KERN_SUCCESS else { continue }
            var name = withUnsafeBytes(of: ext.pth_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if name.isEmpty, idi.dispatch_qaddr != 0, let qp = UnsafePointer<UnsafeRawPointer?>(bitPattern: UInt(idi.dispatch_qaddr))?.pointee {
                let q = unsafeBitCast(qp, to: DispatchQueue.self)
                name = String(cString: __dispatch_queue_get_label(q))
            }
            if name.isEmpty { name = "unnamed" }
            let cpu = ext.pth_user_time + ext.pth_system_time
            let prev = last[idi.thread_id]
            now[idi.thread_id] = (prev?.0 == "unnamed" || prev == nil ? name : prev!.0, cpu)
            let label = now[idi.thread_id]!.0
            by[label, default: 0] += cpu &- (prev?.1 ?? cpu)
        }
        last = now
        return by.map { Row(label: $0.key, ns: $0.value) }.sorted { $0.ns > $1.ns }
    }
}
