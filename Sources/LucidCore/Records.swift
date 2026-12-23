import Foundation
import LucidShared

/// Where the numbers of a process came from.
public enum DataSource: Sendable, Equatable {
    /// Read by this app with its own uid (libproc).
    case own
    /// Filled in from the root helper.
    case helper
    /// Nothing could read this process (other user, no helper yet).
    case unavailable
}

/// One process in one sample. A nil value means "could not read", never 0.
public struct ProcessRecord: Sendable, Identifiable {
    /// "pid-startSeconds": stays unique when a pid is reused.
    public let id: String
    public let pid: Int32
    public let ppid: Int32
    public let uid: UInt32
    public let name: String
    public let path: String
    /// Unix start time in seconds.
    public let startSec: Int
    public let responsiblePid: Int32
    public let coalitionID: UInt64
    public let groupID: String
    public let source: DataSource
    /// ri_phys_footprint, bytes: what Activity Monitor shows as "Memory".
    public var footprint: UInt64?
    /// CPU in cores over the last interval (1.0 = one core fully busy).
    public var cpuCores: Double?
    /// ri_energy_nj delta / dt, in watts.
    public var energyW: Double?
    public var diskBytesPerSec: Double?
    /// Idle + interrupt wakeups per second.
    public var wakeupsPerSec: Double?
    /// Cumulative counters (for tools that want their own windows).
    public var cumCPUns: UInt64?
    public var cumEnergyNJ: UInt64?
    /// CLOCK_UPTIME_RAW ns when the counters were read.
    public var readAtNs: UInt64

    // nil = not read / not readable; never 0 for "unknown".
    /// GPU time share over the last interval, percent of the whole GPU (IOAccelerator AppUsage).
    public var gpuPercent: Double? = nil
    /// Network bytes per second (NetworkStatistics), all users.
    public var netInBytesPerSec: Double? = nil
    public var netOutBytesPerSec: Double? = nil
    public var threads: Int? = nil
    /// Current working folder (own processes; cached, refreshed slowly).
    public var cwd: String? = nil
    /// TCP ports this process listens on (own processes; refreshed slowly).
    public var listeningPorts: [UInt16] = []
}

public enum GroupKind: Sendable, Equatable {
    case app
    case system
    case other
}

/// One row of the table: an app (or System / Other) and its processes.
public struct GroupRecord: Sendable, Identifiable {
    public let id: String
    public let name: String
    public let kind: GroupKind
    /// Outermost .app path, nil for System / Other.
    public let bundlePath: String?
    public var processes: [ProcessRecord]
    /// Sums over the processes that could be read; nil when none could.
    public var footprint: UInt64?
    public var cpuCores: Double?
    public var energyW: Double?
    public var diskBytesPerSec: Double?
    /// Processes in this group with no memory reading.
    public var unavailableCount: Int
    /// Start of the oldest process.
    public var startSec: Int

    public var gpuPercent: Double? = nil
    public var netInBytesPerSec: Double? = nil
    public var netOutBytesPerSec: Double? = nil
    /// CPU cores, one value per second, oldest first, up to 60 values (sparklines).
    public var cpuHistory: [Float] = []
    /// Synthetic groups (Project / Task grouping): the small line, e.g. "Claude Code session"; nil for an app group.
    public var detail: String? = nil
}

public struct SystemMemory: Sendable, Equatable {
    public var total: UInt64
    /// internal - purgeable
    public var app: UInt64
    public var wired: UInt64
    /// compressor occupied pages
    public var compressed: UInt64
    /// external + purgeable
    public var cached: UInt64
    /// total - (app + wired + compressed + cached), never below 0
    public var free: UInt64
    public var swapUsedMiB: Double
    public var swapTotalMiB: Double
    /// kern.memorystatus_vm_pressure_level: 1 normal, 2 warning, 4 critical.
    public var pressureLevel: Int
    public var used: UInt64 { app + wired + compressed }

    public init(total: UInt64, app: UInt64, wired: UInt64, compressed: UInt64, cached: UInt64, free: UInt64,
                swapUsedMiB: Double, swapTotalMiB: Double, pressureLevel: Int) {
        self.total = total; self.app = app; self.wired = wired; self.compressed = compressed; self.cached = cached
        self.free = free; self.swapUsedMiB = swapUsedMiB; self.swapTotalMiB = swapTotalMiB; self.pressureLevel = pressureLevel
    }
}

public struct Snapshot: Sendable {
    public var timestampNs: UInt64
    public var groups: [GroupRecord]
    public var memory: SystemMemory
    public var processCount: Int
    /// Wall time spent inside the sampler for this pass.
    public var passMs: Double
    /// Whole-Mac numbers and helper state.
    public var system: SystemStats = SystemStats()
    public var processes: [ProcessRecord] { groups.flatMap(\.processes) }

    public init(timestampNs: UInt64, groups: [GroupRecord], memory: SystemMemory, processCount: Int,
                passMs: Double = 0, system: SystemStats = SystemStats()) {
        self.timestampNs = timestampNs; self.groups = groups; self.memory = memory
        self.processCount = processCount; self.passMs = passMs; self.system = system
    }
}

/// State of the root helper, as the app sees it.
public enum HelperHealth: Sendable, Equatable {
    /// Not checked yet.
    case unknown
    case notRegistered
    /// Registered; the user must turn it on in Login Items.
    case needsApproval
    /// SMAppService says enabled but the helper does not answer: macOS needs a new approval
    /// (the helper file changed) or it is starting. The UI must say "turn it off and on again".
    case enabledNotAnswering
    case running(version: String)
}

/// One fan, read from the SMC (read only). Speeds in rpm.
public struct Fan: Sendable, Equatable {
    public var index: Int
    public var actual: Double
    public var min: Double
    public var max: Double
    public var target: Double?
    public init(index: Int, actual: Double, min: Double, max: Double, target: Double? = nil) {
        self.index = index; self.actual = actual; self.min = min; self.max = max; self.target = target
    }
    /// 0 at the idle speed, 1 at the top speed (clamped).
    public var effort: Double { max > min ? Swift.min(1, Swift.max(0, (actual - min) / (max - min))) : 0 }
    /// Share of the top speed (0...1).
    public var ratioOfMax: Double { max > 0 ? Swift.min(1.2, Swift.max(0, actual / max)) : 0 }
}

/// Whole-Mac numbers for one sample. nil = could not read.
public struct SystemStats: Sendable, Equatable {
    /// Sum of all CPU use in cores (host_processor_info deltas).
    public var cpuCoresUsed: Double? = nil
    public var cpuCoresTotal: Int = 0
    /// Busy fraction (0...1) of each logical CPU over the last interval (host_processor_info); empty = not read.
    public var coreLoads: [Double] = []
    /// IOReport Energy Model, watts over the last interval.
    public var cpuPowerW: Double? = nil
    public var gpuPowerW: Double? = nil
    public var anePowerW: Double? = nil
    /// SMC PSTR (whole system), watts.
    public var systemPowerW: Double? = nil
    /// GPU device utilization percent (IOAccelerator PerformanceStatistics).
    public var gpuUtilization: Double? = nil
    /// Memory, core count, clock and resets of the GPU (nil when the accelerator could not be read).
    public var gpu: GPUDetail? = nil
    /// ProcessInfo.thermalState rawValue: 0 nominal, 1 fair, 2 serious, 3 critical.
    public var thermalState: Int = 0
    /// Hottest CPU/SoC sensor in degrees C, if read.
    public var hottestSensorC: Double? = nil
    /// Every fan of this Mac; empty on a Mac without fans (or when they could not be read).
    public var fans: [Fan] = []
    public var helper: HelperHealth = .unknown
    /// AppleSmartBattery reading; nil on a Mac without a battery.
    public var battery: BatterySnapshot? = nil
    public init() {}
}

public enum Metric: String, Sendable, CaseIterable {
    case cpu, memory, energy, gpu, disk, network
}

/// Recent values for one group or process id (inspector charts).
public protocol SeriesSource: Sendable {
    /// Up to `seconds` values, one per second, oldest first. Empty when unknown.
    func series(id: String, metric: Metric, seconds: Int) async -> [Float]
}

/// Fills in the numbers this app cannot read itself (other users' processes).
/// The root helper client implements this; the sampler merges what it returns.
public protocol PrivilegedSource: Sendable {
    /// Latest helper reading, or nil when the helper is not approved or not running.
    func latest() async -> HelperSnapshot?
}
