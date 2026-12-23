import Foundation

// Public initializers, so that other targets and tests can build records (for example synthetic
// snapshots in the diagnosis tests). The sampler may keep using the internal memberwise inits.

extension ProcessRecord {
    public init(id: String, pid: Int32, ppid: Int32, uid: UInt32, name: String, path: String, startSec: Int,
                responsiblePid: Int32 = -1, coalitionID: UInt64 = 0, groupID: String, source: DataSource,
                footprint: UInt64? = nil, cpuCores: Double? = nil, energyW: Double? = nil,
                diskBytesPerSec: Double? = nil, wakeupsPerSec: Double? = nil,
                cumCPUns: UInt64? = nil, cumEnergyNJ: UInt64? = nil, readAtNs: UInt64 = 0) {
        self.id = id; self.pid = pid; self.ppid = ppid; self.uid = uid; self.name = name; self.path = path
        self.startSec = startSec; self.responsiblePid = responsiblePid; self.coalitionID = coalitionID
        self.groupID = groupID; self.source = source; self.footprint = footprint; self.cpuCores = cpuCores
        self.energyW = energyW; self.diskBytesPerSec = diskBytesPerSec; self.wakeupsPerSec = wakeupsPerSec
        self.cumCPUns = cumCPUns; self.cumEnergyNJ = cumEnergyNJ; self.readAtNs = readAtNs
    }
}

extension GroupRecord {
    public init(id: String, name: String, kind: GroupKind, bundlePath: String? = nil, processes: [ProcessRecord],
                footprint: UInt64? = nil, cpuCores: Double? = nil, energyW: Double? = nil,
                diskBytesPerSec: Double? = nil, unavailableCount: Int = 0, startSec: Int = 0) {
        self.id = id; self.name = name; self.kind = kind; self.bundlePath = bundlePath; self.processes = processes
        self.footprint = footprint; self.cpuCores = cpuCores; self.energyW = energyW
        self.diskBytesPerSec = diskBytesPerSec; self.unavailableCount = unavailableCount; self.startSec = startSec
    }
}

// SystemMemory and Snapshot declare their public init inside the struct (Records.swift).
