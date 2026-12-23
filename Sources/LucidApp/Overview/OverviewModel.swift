import AppKit
import Observation
import LucidCore
import LucidCosmos
import LucidInstruments
import LucidDesign
import LucidInsight
import LucidPanels
import LucidVitals

/// One ranked app row.
struct OVApp: Identifiable, Equatable {
    let id: String
    let name: String
    let bundlePath: String?
    let value: Double
    let text: String
    let fraction: Double
    /// Changes only when the row moved up in the ranking (drives the soft flash).
    let flash: Int
    /// Second line: the app's biggest named parts, e.g. "Example chat prompt 517 MB \u{00B7} file watcher 2.4 GB". "" when none.
    var detail = ""
    /// Hover text: the full list of named parts.
    var full = ""
}

/// The structural part of a ranked row (what SwiftUI lays out). Values (text, bar, flash) are live.
struct OVRow: Identifiable, Equatable {
    let id: String
    let name: String
    let bundlePath: String?
}

/// What can be read at all (nil-ness decides between a number and a dash with a reason): changes rarely.
struct OVAvail: Equatable {
    var coresUsed = false, coreLoads = false, memory = false
    var systemPower = false, cpuPower = false, gpuPower = false, anePower = false
    var hottest = false, gpu = false
    var netIn = false, netOut = false, disk = false
}

/// Values that change on every sample. Views subscribe and update Core Animation layers directly; SwiftUI never sees them.
@MainActor
final class OVLive {
    let processCount = Live<Int>(0)
    let nodeCount = Live<Int>(0)
    let coresUsed = Live<Double?>(nil)
    let coreLoads = Live<[Double]>([])
    let memory = Live<SystemMemory?>(nil)
    let system = Live<SystemStats>(SystemStats())
    let netIn = Live<Double?>(nil), netOut = Live<Double?>(nil), disk = Live<Double?>(nil)
    let netInHist = Live<[Double]>([]), netOutHist = Live<[Double]>([]), diskHist = Live<[Double]>([])
    let rank: [OVMetric: Live<[OVApp]>] = [.cpu: Live([]), .memory: Live([]), .energy: Live([]), .gpu: Live([])]
    /// The GPU card: top 3 users (WindowServer by name, apps as a whole).
    let gpuTop = Live<[OVApp]>([])
    /// The GPU as the pages and pictures read it, and the last 10 minutes: busy share (0...1) and watts (-1 = not measured at that time).
    let gpu = Live<GPUState>(.none)
    let gpuUtilHist = Live<[Double]>([]), gpuWattHist = Live<[Double]>([])
    let gpuProcs = Live<[GPUProc]>([])
    /// The CPU card: top 3 apps only (no System / Other group).
    let cpuTop = Live<[OVApp]>([])
    let eventTexts = Live<[Int: EventText]>([:])
    /// Fans: the smoothed cooling state of the latest sample, and the last 10 minutes of the busiest fan's share of its top speed (0...1).
    let cooling = Live<CoolingState>(.none)
    let fanHist = Live<[Double]>([])
    /// The last 60 s of the page metrics (hero sparklines): CPU busy share 0...1, memory used share 0...1, system watts.
    let cpuHist = Live<[Double]>([]), memHist = Live<[Double]>([]), powerHist = Live<[Double]>([])
}

enum OVMetric: String, CaseIterable, Identifiable {
    case cpu = "CPU", memory = "Memory", energy = "Energy", gpu = "GPU"
    var id: String { rawValue }
}

/// Everything the Overview shows, already formatted from the latest Snapshot. Real values only: nil stays nil.
@Observable
@MainActor
final class OverviewModel {
    // published (changes drive SwiftUI)
    // Structure only: these change rarely (set sizes, order of a top list, what is readable at all).
    var coresTotal = 0
    var avail = OVAvail()
    var memTotal: UInt64?
    var pressureLevel = 0
    var thermalState = 0
    /// This Mac has fans (an Air has none): decides whether the Cooling card exists.
    var hasFans = false
    var fanCount = 0
    var rowsCPU: [OVRow] = []
    var rowsMemory: [OVRow] = []
    var rowsEnergy: [OVRow] = []
    var rowsGPU: [OVRow] = []
    var rowsGPUTop: [OVRow] = []
    var gpuProcIDs: [String] = []
    /// The GPU page: whether the GPU could be read at all (changes the page between numbers and one honest line).
    var gpuAvailable = false
    var gpuCores: Int?
    var rowsCPUTop: [OVRow] = []
    var finding: Finding?
    var findingNames: [String: String] = [:]
    var eventRows: [EventRow] = []
    var animates = true { didSet { OVFlags.animates = animates; OVFlags.spins = animates } }   // tests and shots set it directly; the host refines both flags per window and motion
    /// Full motion only: SwiftUI list animations (they re-render every frame on the main thread, so Calm skips them).
    var richMotion = false
    /// The big picture: Neural cosmos (default) or the process cloud (View > Overview Picture).
    var picture = OverviewPicture.current

    // not observed
    @ObservationIgnored let live = OVLive()
    @ObservationIgnored var onSelect: (String) -> Void = { _ in }
    @ObservationIgnored let cloud = ProcessCloudView()
    /// Created when first needed (the Metal renderer compiles its shaders on creation).
    @ObservationIgnored private var cosmosView: CosmosPanelView?
    @ObservationIgnored private var cosmosMotion = CosmosMotion.calm
    @ObservationIgnored private var cosmosLive = false
    var cosmos: CosmosPanelView {
        if let v = cosmosView { return v }
        let v = CosmosPanelView()
        v.onSelectProcess = { [weak self] id in self?.onSelect(id) }
        v.onSelectApp = { [weak self] id in self?.onSelect(id) }
        v.motion = cosmosMotion; v.live = cosmosLive
        cosmosView = v
        return v
    }
    /// The host says how the picture may move (Motion setting, Reduce Motion) and whether the page is shown.
    func applyCosmos(motion: CosmosMotion, live: Bool) {
        cosmosMotion = motion; cosmosLive = live
        cosmosView?.motion = motion; cosmosView?.live = live
    }
    /// Glass instruments: created when first needed (the Metal renderer compiles its shaders on creation).
    @ObservationIgnored private var instrumentsView: InstrumentsPanelView?
    @ObservationIgnored private var instrumentsMotion = CosmosMotion.calm
    @ObservationIgnored private var instrumentsLive = false
    var instruments: InstrumentsPanelView {
        if let v = instrumentsView { return v }
        let v = InstrumentsPanelView()
        v.onSelectApp = { [weak self] id in self?.onSelect(id) }
        v.motion = instrumentsMotion; v.live = instrumentsLive
        instrumentsView = v
        return v
    }
    func applyInstruments(motion: CosmosMotion, live: Bool) {
        instrumentsMotion = motion; instrumentsLive = live
        instrumentsView?.motion = motion; instrumentsView?.live = live
    }
    /// Holographic vitals: created when first needed (it compiles its own shaders). Its sparklines read `vitalsHistory`, kept on every sample.
    @ObservationIgnored private var vitalsView: VitalsPanelView?
    @ObservationIgnored private var vitalsMotion = CosmosMotion.calm
    @ObservationIgnored private var vitalsLive = false
    @ObservationIgnored private var vitalsHistory = VitalsHistory()
    var vitals: VitalsPanelView {
        if let v = vitalsView { return v }
        let v = VitalsPanelView()
        v.onSelectProcess = { [weak self] id in self?.onSelect(id) }
        v.onSelectApp = { [weak self] id in self?.onSelect(id) }
        v.motion = vitalsMotion; v.live = vitalsLive
        vitalsView = v
        return v
    }
    func applyVitals(motion: CosmosMotion, live: Bool) {
        vitalsMotion = motion; vitalsLive = live
        vitalsView?.motion = motion; vitalsView?.live = live
    }
    @ObservationIgnored private var lastSnapshot: Snapshot?
    @ObservationIgnored private var differ = SampleDiffer()
    @ObservationIgnored private var coalescer = EventCoalescer()
    @ObservationIgnored private var ranker = OverviewRanker()
    @ObservationIgnored private var membership = CloudMembership()
    @ObservationIgnored private var selectedID: String?
    @ObservationIgnored private var liners: [String: String?] = [:]
    @ObservationIgnored private var histIn: [Double] = []
    @ObservationIgnored private var histOut: [Double] = []
    @ObservationIgnored private var histDisk: [Double] = []
    @ObservationIgnored private var histCPU: [Double] = []
    @ObservationIgnored private var histMem: [Double] = []
    @ObservationIgnored private var histPower: [Double] = []
    @ObservationIgnored private var fanTracker = FanTracker()
    @ObservationIgnored private var histFan: [Double] = []
    @ObservationIgnored private(set) var cooling = CoolingState.none
    static let fanHistLen = 300   // 10 minutes at one sample every 2 s
    @ObservationIgnored private var gpuTracker = GPUTracker()
    @ObservationIgnored private var histGPU: [Double] = []
    @ObservationIgnored private var histGPUW: [Double] = []
    @ObservationIgnored private var lastGPUResets: Int?
    @ObservationIgnored private(set) var gpuState = GPUState.none
    static let gpuHistLen = 300

    init() {
        HeroSparks.live = live
        // Charging events (charger connected, unplugged, slowed by heat) join the event log; shown at the next publish.
        BatteryModel.shared.onEvent = { [weak self] e in
            guard let self else { return }
            let k: EventKind = e.kind == .chargerConnected ? .powerIn : (e.kind == .unplugged ? .powerOut : .powerWarn)
            self.coalescer.note(k, title: e.title, now: Date())
        }
    }

    /// Where identities come from (a test replaces it).
    @ObservationIgnored var identityView: () -> IdentityView = { IdentityStore.shared.view() }

    static let histLen = 30
    static let window: TimeInterval = 60

    // MARK: every sample

    /// Event log and histories: runs on every sample, also while another page is shown, so the log and the
    /// sparklines are complete when the Overview is opened.
    func ingest(_ s: Snapshot) {
        for id in differ.ingest(s, now: Date(), coalescer: &coalescer) where picture == .processCloud { cloud.pulse(id: id, kind: .exit) }

        func sum(_ f: (GroupRecord) -> Double?) -> Double? {
            var t: Double?
            for g in s.groups { if let v = f(g) { t = (t ?? 0) + v } }
            return t
        }
        func push(_ h: inout [Double], _ v: Double?) { h.append(v ?? 0); if h.count > Self.histLen { h.removeFirst(h.count - Self.histLen) } }
        push(&histIn, sum { $0.netInBytesPerSec })
        push(&histOut, sum { $0.netOutBytesPerSec })
        push(&histDisk, sum { $0.diskBytesPerSec })
        let totalCores = Double(s.system.cpuCoresTotal > 0 ? s.system.cpuCoresTotal : ProcessInfo.processInfo.activeProcessorCount)
        push(&histCPU, s.system.cpuCoresUsed.map { min(1, $0 / max(1, totalCores)) })
        push(&histMem, s.memory.total > 0 ? Double(s.memory.used) / Double(s.memory.total) : nil)
        push(&histPower, s.system.systemPowerW)
        live.cpuHist.set(histCPU); live.memHist.set(histMem); live.powerHist.set(histPower)
        vitalsHistory.push(s)
        // Fans: one tracker step per sample (also while another page is shown), so the 10-minute trace is complete.
        cooling = fanTracker.update(s)
        if cooling.hasFans {
            histFan.append(cooling.ratioOfMax)
            if histFan.count > Self.fanHistLen { histFan.removeFirst(histFan.count - Self.fanHistLen) }
        } else if !histFan.isEmpty { histFan = [] }
        put(\.hasFans, cooling.hasFans); put(\.fanCount, cooling.fans.count)
        live.cooling.set(cooling)
        live.fanHist.set(histFan)
        // GPU: one tracker step per sample (also while another page is shown), so the 10-minute trace is complete.
        gpuState = gpuTracker.update(s)
        if gpuState.available {
            histGPU.append(gpuState.ratio); histGPUW.append(gpuState.watts ?? -1)
            if histGPU.count > Self.gpuHistLen { histGPU.removeFirst(histGPU.count - Self.gpuHistLen); histGPUW.removeFirst(histGPUW.count - Self.gpuHistLen) }
        } else if !histGPU.isEmpty { histGPU = []; histGPUW = [] }
        if let r = gpuState.resets {
            if let l = lastGPUResets, r > l { coalescer.note(.powerWarn, title: "GPU was reset (the graphics driver recovered)", now: Date()) }
            lastGPUResets = r
        }
        put(\.gpuAvailable, gpuState.available); put(\.gpuCores, gpuState.cores)
        live.gpu.set(gpuState)
        live.gpuUtilHist.set(histGPU); live.gpuWattHist.set(histGPUW)
        let gprocs = GPUTracker.processes(s)
        put(\.gpuProcIDs, gprocs.map(\.id))
        live.gpuProcs.set(gprocs)
    }

    // MARK: when visible

    func publish(_ s: Snapshot, findings: [Finding]) {
        // The same sample again (a findings change right after it): only the banner may change, nothing is ranked twice.
        let fresh = ranker.begin(timestampNs: s.timestampNs)
        OVCount.publish()
        // Per-sample values go to `live` (Core Animation views update themselves, no SwiftUI). Only structure is put
        // into observed properties, and only when it changed.
        let sys = s.system
        let mem: SystemMemory? = s.memory.total > 0 ? s.memory : nil
        func sum(_ f: (GroupRecord) -> Double?) -> Double? {
            var t: Double?
            for g in s.groups { if let v = f(g) { t = (t ?? 0) + v } }
            return t
        }
        let nIn = sum { $0.netInBytesPerSec }, nOut = sum { $0.netOutBytesPerSec }, dsk = sum { $0.diskBytesPerSec }
        put(\.coresTotal, sys.cpuCoresTotal > 0 ? sys.cpuCoresTotal : ProcessInfo.processInfo.activeProcessorCount)
        put(\.avail, OVAvail(coresUsed: sys.cpuCoresUsed != nil, coreLoads: !sys.coreLoads.isEmpty, memory: mem != nil,
                             systemPower: sys.systemPowerW != nil, cpuPower: sys.cpuPowerW != nil, gpuPower: sys.gpuPowerW != nil,
                             anePower: sys.anePowerW != nil, hottest: sys.hottestSensorC != nil, gpu: sys.gpuUtilization != nil,
                             netIn: nIn != nil, netOut: nOut != nil, disk: dsk != nil))
        put(\.memTotal, mem?.total)
        put(\.pressureLevel, mem?.pressureLevel ?? 0)
        put(\.thermalState, sys.thermalState)

        // Identity lines (what the biggest parts of an app are): one lock and a copy, only on a new sample.
        let ids = identityView()
        var cpuRows = live.rank[.cpu]!.value, memRows = live.rank[.memory]!.value, enRows = live.rank[.energy]!.value, cpuTop = live.cpuTop.value
        var gpuRows = live.rank[.gpu]!.value, gpuTop = live.gpuTop.value
        if fresh {
            cpuRows = rank("cpu", s.groups, { $0.cpuCores }, { Fmt.cores($0) }, minV: 0.0005, floor: 0.02, limit: 6, ids: ids, metric: .cpu)
            memRows = rank("memory", s.groups, { $0.footprint.map { Double($0) } }, { Fmt.bytes(UInt64($0)) }, minV: 1, floor: 32 * 1_048_576, limit: 6, ids: ids, metric: .memory)
            enRows = rank("energy", s.groups, { $0.energyW }, { Fmt.watts($0) }, minV: 0.0005, floor: 0.02, limit: 6, ids: ids, metric: .energy)
            cpuTop = rank("cpuTop", s.groups, { $0.cpuCores }, { Fmt.cores($0) }, minV: 0.0005, floor: 0.02, limit: 3, appsOnly: true)
            let gg = GPUTracker.rankable(s), why = GPUTracker.whyByID(s, selfPid: gpuTracker.selfPid)
            func gfmt(_ v: Double) -> String { GPUText.percent(v) }
            gpuRows = rank("gpu", gg, { $0.gpuPercent }, gfmt, minV: 0.05, floor: 0.5, limit: 6, why: why)
            gpuTop = rank("gpuTop", gg, { $0.gpuPercent }, gfmt, minV: 0.4, floor: 0.5, limit: 3, why: why)
        }
        func rows(_ a: [OVApp]) -> [OVRow] { a.map { OVRow(id: $0.id, name: $0.name, bundlePath: $0.bundlePath) } }
        put(\.rowsCPU, rows(cpuRows)); put(\.rowsMemory, rows(memRows)); put(\.rowsEnergy, rows(enRows)); put(\.rowsCPUTop, rows(cpuTop))
        put(\.rowsGPU, rows(gpuRows)); put(\.rowsGPUTop, rows(gpuTop))

        // live values (write after the structure so a view rebuilt by the structure change finds current values)
        live.processCount.set(s.processCount)
        live.coresUsed.set(sys.cpuCoresUsed)
        live.coreLoads.set(sys.coreLoads)
        if !sys.coreLoads.isEmpty { CPUCoreHistory.shared.push(sys.coreLoads) }
        live.memory.set(mem)
        live.system.set(sys)
        live.netIn.set(nIn); live.netOut.set(nOut); live.disk.set(dsk)
        live.netInHist.set(histIn); live.netOutHist.set(histOut); live.diskHist.set(histDisk)
        live.rank[.cpu]!.set(cpuRows); live.rank[.memory]!.set(memRows); live.rank[.energy]!.set(enRows); live.cpuTop.set(cpuTop)
        live.rank[.gpu]!.set(gpuRows); live.gpuTop.set(gpuTop)

        // banner: the most severe finding
        let top = findings.max { $0.severity < $1.severity }
        if top != finding { finding = top }
        if let top {
            var names: [String: String] = [:]
            for g in s.groups where top.relatedIDs.contains(g.id) { names[g.id] = g.name }
            for p in s.processes where top.relatedIDs.contains(p.id) { names[p.id] = p.name }
            if names != findingNames { findingNames = names }
        } else if !findingNames.isEmpty { findingNames = [:] }

        put(\.eventRows, coalescer.rows)
        live.eventTexts.set(coalescer.texts)

        // the picture (once per sample: a repeat of the same snapshot changes nothing there)
        guard fresh else { return }
        lastSnapshot = s
        feedPicture(s)
        let pulses = differ.takePulses(now: Date())
        switch picture {
        case .processCloud:
            for (id, k) in pulses { cloud.pulse(id: id, kind: k == .start ? .start : (k == .spike ? .spike : .exit)) }
        case .neuralCosmos:
            for (id, k) in pulses where k == .spike { cosmos.pulse(processID: id) }
        case .glassInstruments:
            for (id, k) in pulses where k == .spike { instruments.pulse(processID: id) }
        case .holographicVitals:
            for (id, k) in pulses where k == .spike { vitals.pulse(processID: id) }
        }
    }

    /// The disk numbers of the Storage card, for the pictures (space is read every 30 s, the rate every sample).
    private var storagePicture: StoragePicture? {
        let m = StorageModel.shared
        let r = m.live.rate.value
        return StoragePicture(space: m.space, read: r?.read, write: r?.write, segments: m.segments, busy: m.live.busy.value?.percent, latencyMs: m.live.busy.value?.latencyMs)
    }

    /// Gives the shown picture the newest sample.
    private func feedPicture(_ s: Snapshot) {
        switch picture {
        case .neuralCosmos:
            var i = CosmosInput(s); i.cooling = cooling; i.gpu = gpuState; i.storage = storagePicture
            cosmos.ingest(i)
        case .glassInstruments:
            var i = InstrumentsInput(s); i.cooling = cooling; i.gpu = gpuState; i.storage = storagePicture
            instruments.ingest(i)
        case .holographicVitals:
            vitals.ingest(s, history: vitalsHistory, cooling: cooling, gpu: gpuState, storage: storagePicture)
        case .processCloud:
            let nodes = membership.make(from: s, selected: selectedID) { [unowned self] p in self.oneLiner(p) }
            live.nodeCount.set(nodes.count)
            cloud.accessibilitySummary = Self.cloudSummary(nodes)
            if !OVDiag.noCloud {
                cloud.update(nodes: nodes, animated: animates)
                cloud.setSelected(membership.resolvedSelected)
            }
        }
    }

    /// View > Overview Picture: the other picture shows the newest sample at once.
    func setPicture(_ p: OverviewPicture) {
        guard p != picture else { return }
        picture = p
        if let s = lastSnapshot { feedPicture(s) }
    }

    /// The app's selected process or app (from the shell): the cloud highlights it and always keeps it as a node.
    func setSelected(_ id: String?) {
        selectedID = id
        cloud.setSelected(id)
    }

    /// "Process cloud, 122 processes, top: Code, Chrome, ..." for VoiceOver.
    static func cloudSummary(_ nodes: [CloudNode]) -> String {
        let top = nodes.sorted { ($0.footprintBytes ?? 0) > ($1.footprintBytes ?? 0) }.prefix(3).map(\.name)
        return "Process cloud, \(nodes.count) processes" + (top.isEmpty ? "" : ", largest: " + top.joined(separator: ", "))
    }

    private func put<T: Equatable>(_ kp: ReferenceWritableKeyPath<OverviewModel, T>, _ v: T) { if self[keyPath: kp] != v { self[keyPath: kp] = v } }

    private func oneLiner(_ p: ProcessRecord) -> String? {
        if let c = liners[p.id] { return c }
        let v = KB.entry(for: p)?.oneLiner
        liners[p.id] = v
        if liners.count > 4000 { liners.removeAll() }
        return v
    }

    /// Click on an event row: selects the process or app it points at.
    func selectEvent(_ id: Int) { if let t = coalescer.targets[id] { onSelect(t) } }

    private func rank(_ key: String, _ groups: [GroupRecord], _ value: (GroupRecord) -> Double?, _ fmt: (Double) -> String,
                      minV: Double, floor: Double, limit: Int, appsOnly: Bool = false, ids: IdentityView? = nil, metric: RollupMetric? = nil, why: [String: String]? = nil) -> [OVApp] {
        ranker.rank(key, groups, value: value, minV: minV, floor: floor, limit: limit, appsOnly: appsOnly).map { r in
            var a = OVApp(id: r.id, name: r.name, bundlePath: r.bundlePath, value: r.value, text: fmt(r.value), fraction: r.fraction, flash: r.flash)
            if let why { a.detail = why[r.id] ?? ""; a.full = a.detail }
            if let ids, let metric, ids.hasAnything, let g = groups.first(where: { $0.id == r.id }) {
                let parts = IdentityRollup.contributors(of: g, ids: ids, metric: metric)
                a.detail = IdentityRollup.line(parts, format: fmt)
                a.full = IdentityRollup.list(parts, format: fmt)
            }
            return a
        }
    }
}
