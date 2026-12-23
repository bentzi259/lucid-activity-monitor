import Foundation
import Darwin
import LucidShared

/// Optional sources of the sampler. The default is everything; LucidBench switches them one by one to
/// measure what each costs.
public struct SamplerSources: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    /// Per-process GPU time and device utilization (IOAccelerator).
    public static let gpu = SamplerSources(rawValue: 1)
    /// Per-process network bytes (NetworkStatistics).
    public static let network = SamplerSources(rawValue: 2)
    /// Threads, cwd, listening ports of own processes.
    public static let details = SamplerSources(rawValue: 4)
    /// host_processor_info.
    public static let cpuHost = SamplerSources(rawValue: 8)
    /// IOReport CPU/GPU/ANE watts.
    public static let power = SamplerSources(rawValue: 16)
    /// SMC system watts.
    public static let smc = SamplerSources(rawValue: 32)
    /// IOHID hottest SoC sensor.
    public static let hid = SamplerSources(rawValue: 64)
    /// Ring buffers (SeriesSource, cpuHistory).
    public static let history = SamplerSources(rawValue: 128)
    /// AppleSmartBattery (about 0.2 ms per pass); the sidebar row needs it on every page.
    public static let battery = SamplerSources(rawValue: 256)
    /// SMC fan speeds (read only, about 0.5 ms for two fans).
    public static let fans = SamplerSources(rawValue: 512)
    public static let all: SamplerSources = [.gpu, .network, .details, .cpuHost, .power, .smc, .hid, .history, .battery, .fans]
    public static let none: SamplerSources = []
}

/// Unprivileged sampler. Call `sample()` once per second from a background task.
/// Static data per pid (name, path, bundle, responsible pid, coalition) is read once and cached;
/// per pass only proc_listallpids and one proc_pid_rusage per own-uid pid are called.
public actor Sampler: SeriesSource {
    private struct StaticInfo {
        var name: String
        var path: String
        var ppid: Int32
        var uid: UInt32
        var startSec: Int
        var responsible: Int32
        var coalition: UInt64
        var bundlePath: String?
        var refreshedAtPass: Int
        var startAbsNs: UInt64 = 0
        var exec = ExecID()
    }

    private var cache: [Int32: StaticInfo] = [:]
    private var prev: [Int32: CounterSample] = [:]
    private var bundleNames: [String: String] = [:]
    private var pass = 0
    private let privileged: (any PrivilegedSource)?
    private let ownUID = getuid()
    /// Other users' pids get their ppid/start re-read this often (passes), to catch pid reuse.
    private let refreshEvery = 15

    /// One dedicated thread for all passes (warm caches, no thread hopping).
    private let queue = DispatchSerialQueue(label: "io.github.bentzi259.lucid.sampler", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let sources: SamplerSources
    private var hostCPU = HostCPUReader()
    private var gpuPrev: [Int32: UInt64] = [:]
    private var gpuPrevAt: UInt64 = 0
    private var gpuRates: [Int32: Double]?
    private var gpuUtil: Double?
    private var gpuDetail: GPUDetail?
    private let gpuClock: GPUClockReader?
    private var gpuClockMHz: Double?
    private var nextGPUNs: UInt64 = 0
    private let net: NetReader?
    private var netRates: NetReader.Rates?
    private var nextNetNs: UInt64 = 0
    private let powerReader: PowerReader?
    private var lastWatts: PowerReader.Watts?
    private var nextPowerNs: UInt64 = 0
    private var nextSMCNs: UInt64 = 0
    private let smc: SMCReader?
    private let fanReader: FanReader?
    private var lastFans: [Fan] = []
    private var lastSystemW: Double?
    private let hid: HIDTempReader?
    private let batterySource: BatterySource?
    private var lastHottest: Double?
    private var nextHIDNs: UInt64 = 0
    private var lastCPUHost: Double?
    private var lastCoreLoads: [Double] = []
    private var lastHelperHealth: HelperHealth = .unknown

    private struct Extras {
        var startSec: Int
        var threads: Int?
        var cwd: String?
        var ports: [UInt16] = []
        var threadsAt: UInt64 = 0
        var cwdAt: UInt64 = 0
        var portsAt: UInt64
    }
    private var extras: [Int32: Extras] = [:]
    private var lastRates: [Int32: RateSet] = [:]
    private let historyStore = HistoryStore()

    // Cadences of the slower sources (the last value is kept in between).
    /// A source is read when its due time is at most this far ahead: ticks come at whole seconds
    /// (every 2 s in the app), and a few ms of jitter must not push a read to the tick after.
    private let slackNs: UInt64 = 250_000_000
    private let netEveryNs: UInt64 = 3_000_000_000
    private let powerEveryNs: UInt64 = 4_000_000_000
    private let gpuEveryNs: UInt64 = 2_000_000_000
    private let hidEveryNs: UInt64 = 5_000_000_000
    private let threadsEveryNs: UInt64 = 2_000_000_000
    private var lastFreshNs: UInt64 = 0
    private static let freshEveryNs: UInt64 = 2_500_000_000
    private var lastMemory: SystemMemory?
    private let cwdEveryNs: UInt64 = 10_000_000_000
    private let portsEveryNs: UInt64 = 5_000_000_000
    /// Ports and working folder of processes the inspector does not show (reading them for every own
    /// process took a third of the sampler thread's time in the Apps view).
    private let backgroundExtrasEveryNs: UInt64 = 60_000_000_000
    private var focus: Set<Int32> = []

    /// Sources the screen shows right now. `.power` (IOReport) and `.hid` cost CPU on every read and only the
    /// Overview shows them, so they are read only while they are in demand (hid also when macOS reports heat,
    /// for the thermal finding). Default: everything.
    private var demand: SamplerSources = .all
    private var powerFastNext = false

    /// The processes the inspector shows (the selected process, or every process of the selected app): their
    /// ports and working folder are read every 5 s and 10 s, the others' every 60 s. Newly focused ones are read
    /// on the next pass.
    public func setFocus(_ pids: Set<Int32>) {
        for pid in pids.subtracting(focus) { extras[pid]?.portsAt = 0; extras[pid]?.cwdAt = 0 }
        focus = pids
    }

    /// Sets the sources the screen needs. A source that comes back is read on the next pass.
    public func setDemand(_ d: SamplerSources) {
        let added = d.subtracting(demand)
        let removed = demand.subtracting(d)
        demand = d
        if added.contains(.power) { nextPowerNs = 0; powerFastNext = true }
        if added.contains(.hid) { nextHIDNs = 0 }
        if removed.contains(.power) { powerReader?.reset(); lastWatts = nil; gpuClock?.forget(); gpuClockMHz = nil }
        if removed.contains(.hid) { lastHottest = nil }
    }

    public init(privileged: (any PrivilegedSource)? = nil, sources: SamplerSources = .all) {
        self.privileged = privileged
        self.sources = sources
        net = sources.contains(.network) ? NetReader() : nil
        powerReader = sources.contains(.power) ? PowerReader() : nil
        gpuClock = sources.contains(.power) && sources.contains(.gpu) ? GPUClockReader() : nil
        smc = sources.contains(.smc) ? SMCReader() : nil
        fanReader = sources.contains(.fans) ? FanReader() : nil
        hid = sources.contains(.hid) ? HIDTempReader() : nil
        batterySource = sources.contains(.battery) ? BatterySource() : nil
        _ = hostCPU.read()   // baseline for the first delta
    }

    /// SeriesSource: recent values for a group id or process id (empty when unknown).
    public nonisolated func series(id: String, metric: Metric, seconds: Int) async -> [Float] {
        historyStore.series(id: id, metric: metric, seconds: seconds)
    }

    /// One pass. Single caller only: the pass suspends while it waits for the helper, and a second pass started
    /// meanwhile would interleave with this one and corrupt `prev`, `cache` and `pass` (the app's one sampling loop is the only caller).
    public func sample() async -> Snapshot {
        let t0 = Libproc.nowNs()
        pass += 1
        (privileged as? any PrivilegedPrefetching)?.prefetch()
        let pids = Libproc.allPids()
        let slowNow0 = Libproc.nowNs()
        readGPU(at: slowNow0)
        let helper = await privileged?.latest()
        if let r = privileged as? any HelperHealthReporting { lastHelperHealth = await r.helperHealth() }
        var helperByPid: [Int32: ProcSample] = [:]
        if let helper { for s in helper.samples { helperByPid[s.pid] = s } }

        let slowNow = Libproc.nowNs()
        if let net, slowNow &+ slackNs >= nextNetNs {
            net.poll()
            nextNetNs = slowNow + netEveryNs
        }
        if let n = net?.latest() { netRates = n }

        var alive = Set<Int32>()
        alive.reserveCapacity(pids.count)
        var raw: [(pid: Int32, rec: Partial)] = []
        raw.reserveCapacity(pids.count)

        for pid in pids {
            let readAt = Libproc.nowNs()
            var ru: rusage_info_v6?
            var info = cache[pid]
            let isOwn = info.map { $0.uid == ownUID }
            if isOwn != false { ru = Libproc.rusage(pid) }
            var reload = false
            if let i = info, let ru {
                // Own-uid pids are checked every pass: start time (pid reuse: a different process), executable UUID
                // (exec: new name and path) and parent pid (reparent), all from data already read or one cheap call.
                let now = SamplerMath.Identity(startAbsNs: Libproc.machToNs(ru.ri_proc_start_abstime), exec: ExecID(ru.ri_uuid),
                                               ppid: Libproc.ppid(pid) ?? -1)
                switch SamplerMath.change(cached: SamplerMath.Identity(startAbsNs: i.startAbsNs, exec: i.exec, ppid: i.ppid), now: now) {
                case .reused: info = nil; prev[pid] = nil
                case .reload: reload = true
                case .none: break
                }
            }
            if info == nil || reload || (info!.uid != ownUID && pass - info!.refreshedAtPass >= refreshEvery + Int(pid) % refreshEvery) {
                let fresh = loadStatic(pid, pass: pass, startAbs: ru.map { Libproc.machToNs($0.ri_proc_start_abstime) } ?? 0,
                                       exec: ru.map { ExecID($0.ri_uuid) } ?? ExecID())
                if let fresh, let old = info, old.startSec != fresh.startSec { prev[pid] = nil }
                info = fresh ?? info
                cache[pid] = info
            }
            guard let info else { continue }
            alive.insert(pid)

            var p = Partial(info: info, readAt: readAt)
            var counters: CounterSample?
            if let ru {
                p.source = .own
                p.footprint = ru.ri_phys_footprint
                let cpu = Libproc.machToNs(ru.ri_user_time &+ ru.ri_system_time)
                p.cumCPU = cpu
                p.cumEnergy = ru.ri_energy_nj
                counters = CounterSample(cpuNs: cpu, energyNJ: ru.ri_energy_nj,
                                    diskBytes: ru.ri_diskio_bytesread &+ ru.ri_diskio_byteswritten,
                                    wakeups: ru.ri_pkg_idle_wkups &+ ru.ri_interrupt_wkups, atNs: readAt)
                if sources.contains(.details) { readExtras(pid, startSec: info.startSec, now: readAt, into: &p) }
                if prev[pid] == nil, info.startAbsNs != 0 {
                    // A process seen for the first time: its counters were 0 at its start.
                    prev[pid] = CounterSample(cpuNs: 0, energyNJ: 0, diskBytes: 0, wakeups: 0, atNs: info.startAbsNs)
                }
            } else if let h = helperByPid[pid] {
                p.source = .helper
                p.footprint = h.physFootprint
                p.cumCPU = h.cpuTimeNs
                p.cumEnergy = h.energyNJ
                if h.cpuTimeNs != nil, h.energyNJ != nil {
                    p.readAt = helper?.takenAtNs ?? readAt
                    counters = SamplerMath.counters(from: h, atNs: p.readAt)
                }
            }
            if let c = counters {
                if let o = prev[pid], let r = SamplerMath.rates(from: o, to: c) {
                    p.cpu = r.cpu; p.energy = r.energy; p.disk = r.disk; p.wakeups = r.wakeups
                    lastRates[pid] = r
                    prev[pid] = c
                } else if let o = prev[pid], c.atNs == o.atNs, p.source == .helper, let r = lastRates[pid] {
                    // The helper snapshot has not advanced since the last pass: keep the last rates.
                    p.cpu = r.cpu; p.energy = r.energy; p.disk = r.disk; p.wakeups = r.wakeups
                } else {
                    prev[pid] = c
                }
            }
            raw.append((pid, p))
        }
        // A process born after the helper snapshot we hold: ask for a newer snapshot once (bounded wait).
        // At most once per `freshEveryNs`: during a build every pass has such a process, and each wait costs up to 150 ms.
        let wantFresh = slowNow &- lastFreshNs >= Self.freshEveryNs && raw.contains(where: { $0.rec.source == .unavailable })
        if wantFresh { lastFreshNs = slowNow }
        if wantFresh, let f = privileged as? any PrivilegedFresh, let fresh = await f.fresh() {
            var by: [Int32: ProcSample] = [:]
            for s in fresh.samples { by[s.pid] = s }
            for i in raw.indices where raw[i].rec.source == .unavailable {
                guard let h = by[raw[i].pid] else { continue }
                var p = raw[i].rec
                p.source = .helper
                p.footprint = h.physFootprint
                p.cumCPU = h.cpuTimeNs
                p.cumEnergy = h.energyNJ
                p.readAt = fresh.takenAtNs
                if let c = SamplerMath.counters(from: h, atNs: fresh.takenAtNs) { prev[raw[i].pid] = c }
                raw[i].rec = p
            }
        }
        // forget exited pids
        if cache.count > alive.count {
            for pid in cache.keys where !alive.contains(pid) { cache[pid] = nil; prev[pid] = nil }
        }
        if extras.count > alive.count { for pid in extras.keys where !alive.contains(pid) { extras[pid] = nil } }
        if lastRates.count > alive.count { for pid in lastRates.keys where !alive.contains(pid) { lastRates[pid] = nil } }
        if gpuPrev.count > 0, pass % 30 == 0 { gpuPrev = gpuPrev.filter { alive.contains($0.key) } }

        var groups = buildGroups(raw)
        let memory = SystemMemoryReader.read(previous: lastMemory)
        lastMemory = memory
        var system = await readSystem(now: slowNow)
        system.helper = lastHelperHealth
        if sources.contains(.history) { recordHistory(&groups, at: slowNow) }
        let done = Libproc.nowNs()
        return Snapshot(timestampNs: done, groups: groups, memory: memory, processCount: raw.count,
                        passMs: Double(done - t0) / 1e6, system: system)
    }

    // MARK: Whole-Mac sources

    private func readGPU(at now: UInt64) {
        guard sources.contains(.gpu), now &+ slackNs >= nextGPUNs else { return }
        nextGPUNs = now + gpuEveryNs
        guard let r = GPUReader.read() else { return }
        gpuUtil = r.deviceUtilization
        gpuDetail = r.detail
        if let gpuClock, demand.contains(.power) { gpuClockMHz = gpuClock.read()?.avgMHz }
        if gpuPrevAt != 0, now > gpuPrevAt {
            let dt = Double(now - gpuPrevAt)
            var rates: [Int32: Double] = [:]
            for (pid, cum) in r.cumNsByPid {
                let old = gpuPrev[pid] ?? 0
                let d = cum >= old ? cum - old : 0       // a closed client makes the sum drop: clamp at 0
                if d > 0 { rates[pid] = min(100, Double(d) / dt * 100) }
            }
            gpuRates = rates
        }
        gpuPrev = r.cumNsByPid
        gpuPrevAt = now
    }

    /// Threads, cwd and listening ports of one own-uid process, each on its own slow cadence
    /// (staggered by pid so the cost is spread over the seconds).
    private func readExtras(_ pid: Int32, startSec: Int, now: UInt64, into p: inout Partial) {
        var e = extras[pid] ?? Extras(startSec: startSec, portsAt: now + UInt64(pid % 5000) * 1_000_000)
        if e.startSec != startSec { e = Extras(startSec: startSec, portsAt: now + UInt64(pid % 5000) * 1_000_000) }
        let jitter = UInt64(pid % 500) * 1_000_000
        let focused = focus.contains(pid)
        if now >= e.threadsAt {
            if let t = Libproc.threadCount(pid) { e.threads = t }
            e.threadsAt = now + threadsEveryNs + jitter
        }
        if now >= e.cwdAt {
            if let c = Libproc.cwd(pid) { e.cwd = c }
            e.cwdAt = now + (focused ? cwdEveryNs : backgroundExtrasEveryNs) + jitter * 4
        }
        if now >= e.portsAt {
            if let ports = Libproc.listeningPorts(pid) { e.ports = ports }
            e.portsAt = now + (focused ? portsEveryNs : backgroundExtrasEveryNs) + jitter * 2
        }
        extras[pid] = e
        p.threads = e.threads; p.cwd = e.cwd; p.ports = e.ports
    }

    private func readSystem(now: UInt64) async -> SystemStats {
        var s = SystemStats()
        s.cpuCoresTotal = hostCPU.total
        if sources.contains(.cpuHost) {
            (lastCPUHost, lastCoreLoads) = SamplerMath.hostCPU(read: hostCPU.readAll(), previous: (lastCPUHost, lastCoreLoads))
        }
        s.cpuCoresUsed = lastCPUHost
        s.coreLoads = lastCoreLoads
        if now &+ slackNs >= nextSMCNs, let smc {
            lastSystemW = smc.readFloat("PSTR")
            nextSMCNs = now + powerEveryNs
        }
        if let powerReader, demand.contains(.power), now &+ slackNs >= nextPowerNs {
            if let w = powerReader.read() { lastWatts = w }
            // The first read after a pause is only a baseline: take the next one after 1 s, not 4 s.
            nextPowerNs = now + (powerFastNext ? 1_000_000_000 : powerEveryNs)
            powerFastNext = false
        }
        s.cpuPowerW = lastWatts?.cpu; s.gpuPowerW = lastWatts?.gpu; s.anePowerW = lastWatts?.ane
        s.systemPowerW = lastSystemW
        if let fanReader {
            if let f = fanReader.read() { lastFans = f }   // a failed read keeps the last speeds for one more sample
        }
        s.fans = lastFans
        s.gpuUtilization = gpuUtil
        if var d = gpuDetail {
            d.freqMHz = demand.contains(.power) ? gpuClockMHz : nil
            d.maxFreqMHz = gpuClock?.table.last
            s.gpu = d
        }
        s.thermalState = ProcessInfo.processInfo.thermalState.rawValue
        if let hid, demand.contains(.hid) || s.thermalState >= ProcessInfo.ThermalState.serious.rawValue {
            if now &+ slackNs >= nextHIDNs { hid.poll(); nextHIDNs = now + hidEveryNs }
            lastHottest = hid.latest
        }
        s.hottestSensorC = lastHottest
        if sources.contains(.battery), let batterySource {
            s.battery = batterySource.read()
            s.battery?.healthPercent = BatteryHealthReader.shared.current()
        }
        return s
    }

    /// Pushes one value per Metric for every group and process, then fills GroupRecord.cpuHistory.
    private func recordHistory(_ groups: inout [GroupRecord], at now: UInt64) {
        let slots = historyStore.slots(at: now)
        if slots > 0 {
            @inline(__always) func net(_ i: Double?, _ o: Double?) -> Float { Float((i ?? 0) + (o ?? 0)) }
            let gs = groups
            historyStore.push(slots: slots, at: now) { add in
                for g in gs {
                    add(g.id, Float(g.cpuCores ?? 0), Float(g.footprint ?? 0), Float(g.energyW ?? 0), Float(g.gpuPercent ?? 0),
                        Float(g.diskBytesPerSec ?? 0), net(g.netInBytesPerSec, g.netOutBytesPerSec))
                    for p in g.processes {
                        add(p.id, Float(p.cpuCores ?? 0), Float(p.footprint ?? 0), Float(p.energyW ?? 0), Float(p.gpuPercent ?? 0),
                            Float(p.diskBytesPerSec ?? 0), net(p.netInBytesPerSec, p.netOutBytesPerSec))
                    }
                }
            }
        }
        for i in groups.indices { groups[i].cpuHistory = historyStore.series(id: groups[i].id, metric: .cpu, seconds: 60) }
    }


    // MARK: static info

    private func loadStatic(_ pid: Int32, pass: Int, startAbs: UInt64, exec: ExecID) -> StaticInfo? {
        let k = Libproc.kinfo(pid)
        let path = Libproc.path(pid)
        if k == nil && path == nil { return nil }
        let comm = k?.comm ?? ""
        var name = comm
        if let path, let last = path.split(separator: "/").last { name = String(last) }
        if name.isEmpty { name = pid == 0 ? "kernel_task" : "pid \(pid)" }
        let rp = Libproc.respFn?(pid) ?? -1
        return StaticInfo(name: name, path: path ?? "", ppid: k?.ppid ?? 0, uid: k?.uid ?? UInt32.max,
                          startSec: k?.startSec ?? 0, responsible: rp, coalition: Libproc.coalition(pid),
                          bundlePath: path.flatMap(AppPaths.appFolder(ofExecutable:)).map(canonicalApp), refreshedAtPass: pass, startAbsNs: startAbs, exec: exec)
    }

    /// A temporary copy of an installed app (Chrome's code_sign_clone) counts as the installed app.
    private var canonicalApps: [String: String] = [:]
    private func canonicalApp(_ app: String) -> String {
        if let c = canonicalApps[app] { return c }
        let c = AppPaths.installedApp(forTemporaryCopy: app) ?? app
        canonicalApps[app] = c
        return c
    }

    private func bundleName(_ bundlePath: String) -> String {
        if let n = bundleNames[bundlePath] { return n }
        var name = ((bundlePath as NSString).lastPathComponent as NSString).deletingPathExtension
        if let b = Bundle(path: bundlePath) {
            let i = b.infoDictionary
            let loc = b.localizedInfoDictionary
            if let n = (loc?["CFBundleDisplayName"] as? String) ?? (i?["CFBundleDisplayName"] as? String)
                ?? (loc?["CFBundleName"] as? String) ?? (i?["CFBundleName"] as? String), !n.isEmpty { name = n }
        }
        bundleNames[bundlePath] = name
        return name
    }

    // MARK: grouping

    private struct Partial {
        var info: StaticInfo
        var readAt: UInt64
        var source: DataSource = .unavailable
        var footprint: UInt64?
        var cumCPU: UInt64?
        var cumEnergy: UInt64?
        var cpu: Double?
        var energy: Double?
        var disk: Double?
        var wakeups: Double?
        var threads: Int?
        var cwd: String?
        var ports: [UInt16] = []
        init(info: StaticInfo, readAt: UInt64) { self.info = info; self.readAt = readAt }
    }

    /// App of a pid: responsible process's app, else its own .app, else the first .app up the parent chain.
    private func appBundle(of pid: Int32) -> String? {
        guard let info = cache[pid] else { return nil }
        if info.responsible > 0, info.responsible != pid, let b = cache[info.responsible]?.bundlePath { return b }
        if let b = info.bundlePath { return b }
        var p = info.ppid
        var steps = 0
        while p > 1, steps < 16, let a = cache[p] {
            if let b = a.bundlePath { return b }
            p = a.ppid
            steps += 1
        }
        return nil
    }

    private func buildGroups(_ raw: [(pid: Int32, rec: Partial)]) -> [GroupRecord] {
        var order: [String] = []
        var byGroup: [String: (kind: GroupKind, bundle: String?, procs: [ProcessRecord])] = [:]
        for (pid, p) in raw {
            let bundle = appBundle(of: pid)
            let gid: String
            let kind: GroupKind
            if let bundle { gid = bundle; kind = .app }
            else if p.info.uid != ownUID { gid = "group:system"; kind = .system }
            else { gid = "group:other"; kind = .other }
            var rec = ProcessRecord(
                id: "\(pid)-\(p.info.startSec)", pid: pid, ppid: p.info.ppid, uid: p.info.uid, name: p.info.name,
                path: p.info.path, startSec: p.info.startSec, responsiblePid: p.info.responsible,
                coalitionID: p.info.coalition, groupID: gid, source: p.source, footprint: p.footprint,
                cpuCores: p.cpu, energyW: p.energy, diskBytesPerSec: p.disk, wakeupsPerSec: p.wakeups,
                cumCPUns: p.cumCPU, cumEnergyNJ: p.cumEnergy, readAtNs: p.readAt)
            rec.threads = p.threads
            rec.cwd = p.cwd
            rec.listeningPorts = p.ports
            if let g = gpuRates { rec.gpuPercent = g[pid] ?? 0 }
            if let n = netRates { let r = n.byPid[pid]; rec.netInBytesPerSec = r?.rx ?? 0; rec.netOutBytesPerSec = r?.tx ?? 0 }
            if byGroup[gid] == nil { order.append(gid); byGroup[gid] = (kind, bundle, []) }
            byGroup[gid]!.procs.append(rec)
        }
        return order.map { gid in
            let g = byGroup[gid]!
            let name: String
            switch g.kind {
            case .app: name = bundleName(g.bundle!)
            case .system: name = "System"
            case .other: name = "Other"
            }
            var fp: UInt64?, cpu: Double?, en: Double?, disk: Double?, gpu: Double?, nin: Double?, nout: Double?
            var unavailable = 0
            var start = Int.max
            for p in g.procs {
                if let v = p.footprint { fp = (fp ?? 0) &+ v } else { unavailable += 1 }
                if let v = p.cpuCores { cpu = (cpu ?? 0) + v }
                if let v = p.energyW { en = (en ?? 0) + v }
                if let v = p.diskBytesPerSec { disk = (disk ?? 0) + v }
                if let v = p.gpuPercent { gpu = (gpu ?? 0) + v }
                if let v = p.netInBytesPerSec { nin = (nin ?? 0) + v }
                if let v = p.netOutBytesPerSec { nout = (nout ?? 0) + v }
                if p.startSec > 0 { start = min(start, p.startSec) }
            }
            var gr = GroupRecord(id: gid, name: name, kind: g.kind, bundlePath: g.bundle, processes: g.procs,
                               footprint: fp, cpuCores: cpu, energyW: en, diskBytesPerSec: disk,
                               unavailableCount: unavailable, startSec: start == Int.max ? 0 : start)
            gr.gpuPercent = gpu; gr.netInBytesPerSec = nin; gr.netOutBytesPerSec = nout
            return gr
        }
    }
}
