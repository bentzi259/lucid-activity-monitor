import Foundation
import Darwin

/// The per-socket counters of NetReader and the arithmetic on them, with no NStat in it (so it can be tested).
/// A socket that closes between two polls is removed from `sources`; its bytes since the last poll are moved into
/// `closed` (per pid) first and reported with the next poll, so rates do not undercount short-lived connections.
struct NetLedger<Key: Hashable> {
    struct Source {
        var pid: Int32 = -1
        var rx: UInt64 = 0
        var tx: UInt64 = 0
        var prevRx: UInt64 = 0
        var prevTx: UInt64 = 0
        var seen = false
    }
    private(set) var sources: [Key: Source] = [:]
    /// pid -> bytes of removed sockets not yet reported.
    private var closed: [Int32: (rx: UInt64, tx: UInt64)] = [:]
    private var baselineDone = false

    var needsDescriptions: Bool { sources.isEmpty || sources.values.contains { $0.pid < 0 } }

    mutating func add(_ k: Key) { sources[k] = Source() }
    mutating func setPid(_ k: Key, _ pid: Int32) { sources[k]?.pid = pid }
    mutating func setCounts(_ k: Key, rx: UInt64, tx: UInt64) { sources[k]?.rx = rx; sources[k]?.tx = tx }

    /// The socket closed. Bytes it moved since the last poll are kept for the pid (when the pid is known).
    mutating func remove(_ k: Key) {
        guard let s = sources.removeValue(forKey: k), s.pid >= 0 else { return }
        // A socket first seen after the baseline counts from 0; one the baseline never saw has nothing to report.
        let base: (UInt64, UInt64) = s.seen ? (s.prevRx, s.prevTx) : (baselineDone ? (0, 0) : (s.rx, s.tx))
        let drx = s.rx >= base.0 ? s.rx - base.0 : 0
        let dtx = s.tx >= base.1 ? s.tx - base.1 : 0
        if drx > 0 || dtx > 0 {
            let o = closed[s.pid] ?? (0, 0)
            closed[s.pid] = (o.rx &+ drx, o.tx &+ dtx)
        }
    }

    /// Bytes per second per pid since the previous call over `dt` seconds (0 = the baseline call: nothing is reported).
    mutating func finish(dt: Double) -> [Int32: (rx: Double, tx: Double)] {
        var byPid: [Int32: (rx: Double, tx: Double)] = [:]
        for (key, var s) in sources {
            if !s.seen {
                s.seen = true
                // Sources that exist at the first poll are the baseline; later ones count from 0.
                if !baselineDone { s.prevRx = s.rx; s.prevTx = s.tx }
            }
            let drx = s.rx >= s.prevRx ? s.rx - s.prevRx : 0
            let dtx = s.tx >= s.prevTx ? s.tx - s.prevTx : 0
            s.prevRx = s.rx; s.prevTx = s.tx
            sources[key] = s
            if dt > 0, s.pid >= 0, drx > 0 || dtx > 0 {
                let o = byPid[s.pid] ?? (0, 0)
                byPid[s.pid] = (o.rx + Double(drx) / dt, o.tx + Double(dtx) / dt)
            }
        }
        if dt > 0 {
            for (pid, c) in closed {
                let o = byPid[pid] ?? (0, 0)
                byPid[pid] = (o.rx + Double(c.rx) / dt, o.tx + Double(c.tx) / dt)
            }
        }
        closed = [:]
        baselineDone = true
        return byPid
    }
}

/// Per-process network bytes per second for ALL users, no root: private NetworkStatistics.framework
/// (NStatManager, TCP + UDP sources). Own dispatch queue; `poll()` never blocks the caller.
/// Rates come from per-source counter deltas, so a closed connection does not make a negative delta.
final class NetReader: @unchecked Sendable {
    private typealias Create = @convention(c) (CFAllocator?, DispatchQueue, @escaping @convention(block) (UnsafeRawPointer?, UnsafeRawPointer?) -> Void) -> UnsafeRawPointer?
    private typealias AddAll = @convention(c) (UnsafeRawPointer?) -> Int32
    private typealias SetBlk = @convention(c) (UnsafeRawPointer?, @escaping @convention(block) (CFDictionary?) -> Void) -> Void
    private typealias SetVoidBlk = @convention(c) (UnsafeRawPointer?, @escaping @convention(block) () -> Void) -> Void
    private typealias QueryAll = @convention(c) (UnsafeRawPointer?, @escaping @convention(block) () -> Void) -> Void

    struct Rates: Sendable {
        /// pid -> (in, out) bytes per second over the last completed poll interval.
        var byPid: [Int32: (rx: Double, tx: Double)]
        var atNs: UInt64
    }

    private let queue = DispatchQueue(label: "io.github.bentzi259.lucid.nstat", qos: .utility)
    private let lock = NSLock()
    private var manager: UnsafeRawPointer?
    private var ledger = NetLedger<UnsafeRawPointer>()      // queue-confined
    private var qDesc: QueryAll?, qCounts: QueryAll?
    private var inFlight = false                           // lock
    private var pollStartedNs: UInt64 = 0                  // lock
    /// A poll that has not completed after this long is given up (NStat stopped calling back, for example after nsstatd restarted).
    private static let pollTimeoutNs: UInt64 = 10_000_000_000
    /// Rates older than this are not returned: the Network column then shows "unavailable" instead of old numbers as live.
    private static let maxRateAgeNs: UInt64 = 9_000_000_000     // three 3 s poll intervals
    private var lastDoneNs: UInt64 = 0                     // queue-confined
    private var latestRates: Rates?                        // lock

    init?() {
        guard let h = dlopen("/System/Library/PrivateFrameworks/NetworkStatistics.framework/NetworkStatistics", RTLD_NOW) else { return nil }
        func sym<T>(_ n: String, _ t: T.Type) -> T? { dlsym(h, n).map { unsafeBitCast($0, to: t) } }
        guard let create = sym("NStatManagerCreate", Create.self), let addTCP = sym("NStatManagerAddAllTCP", AddAll.self),
              let addUDP = sym("NStatManagerAddAllUDP", AddAll.self), let setDesc = sym("NStatSourceSetDescriptionBlock", SetBlk.self),
              let setCounts = sym("NStatSourceSetCountsBlock", SetBlk.self), let qd = sym("NStatManagerQueryAllSourcesDescriptions", QueryAll.self),
              let qc = sym("NStatManagerQueryAllSources", QueryAll.self) else { return nil }
        let setRemoved = sym("NStatSourceSetRemovedBlock", SetVoidBlk.self)
        qDesc = qd; qCounts = qc
        guard let mgr = create(kCFAllocatorDefault, queue, { [weak self] src, _ in
            guard let self, let src else { return }
            self.ledger.add(src)
            // Read the keys straight from the CFDictionary (toll-free NSDictionary): bridging it to a Swift
            // dictionary copied every key of every source on every poll.
            setDesc(src) { [weak self] d in
                guard let self, let d else { return }
                let pid = ((d as NSDictionary)["processID"] as? NSNumber)?.int32Value ?? -1
                self.ledger.setPid(src, pid)
            }
            setCounts(src) { [weak self] d in
                guard let self, let d else { return }
                let nd = d as NSDictionary
                self.ledger.setCounts(src, rx: (nd["rxBytes"] as? NSNumber)?.uint64Value ?? 0, tx: (nd["txBytes"] as? NSNumber)?.uint64Value ?? 0)
            }
            setRemoved?(src) { [weak self] in self?.ledger.remove(src) }
        }) else { return nil }
        manager = mgr
        _ = addTCP(mgr)
        _ = addUDP(mgr)
    }

    /// Asks NStat for fresh counters. Returns at once; the result shows up in `latest()`.
    func poll() {
        lock.lock()
        let now = Libproc.nowNs()
        if inFlight, now &- pollStartedNs < Self.pollTimeoutNs { lock.unlock(); return }
        inFlight = true
        pollStartedNs = now
        lock.unlock()
        guard manager != nil, qDesc != nil, qCounts != nil else { return }
        queue.async { [self] in
            guard let mgr = manager, let qDesc, let qCounts else { return }
            // A socket keeps its process: descriptions are needed only while some source has no pid yet.
            let needDesc = ledger.needsDescriptions
            let counts = { [self] in
                guard let mgr = manager else { return }
                qCounts(mgr) { [self] in
                    // Completion blocks run on `queue`.
                    finish()
                }
            }
            if needDesc { qDesc(mgr) { counts() } } else { counts() }
        }
    }

    private func finish() {
        let now = Libproc.nowNs()
        let dt = lastDoneNs == 0 ? 0 : Double(now - lastDoneNs) / 1e9
        let byPid = ledger.finish(dt: dt)
        lastDoneNs = now
        lock.lock()
        if dt > 0 { latestRates = Rates(byPid: byPid, atNs: now) }
        inFlight = false
        lock.unlock()
    }

    deinit {
        // Stop NStat from calling into a dead object: destroy the manager when the symbol exists.
        if let mgr = manager, let h = dlopen("/System/Library/PrivateFrameworks/NetworkStatistics.framework/NetworkStatistics", RTLD_NOW),
           let d = dlsym(h, "NStatManagerDestroy") {
            unsafeBitCast(d, to: (@convention(c) (UnsafeRawPointer?) -> Void).self)(mgr)
        }
    }

    func latest() -> Rates? {
        lock.lock(); defer { lock.unlock() }
        guard let r = latestRates, Libproc.nowNs() &- r.atNs <= Self.maxRateAgeNs else { return nil }
        return r
    }

    var sourceCount: Int { queue.sync { ledger.sources.count } }
}
