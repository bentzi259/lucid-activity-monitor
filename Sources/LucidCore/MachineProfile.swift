import Foundation

// A test / diagnostic stand-in for another Mac. LUCID_MACHINE=<air|mini|m1|studio|nosensors> makes the capability and sensor
// sources in this module (SMC fans, battery, IOHID temperatures, IOReport watts, GPU core count, CPU topology sysctls) answer
// like that Mac. Unset (the normal case) nothing here is consulted beyond one dictionary lookup at start-up: `active` is nil.
// Nothing is faked above these sources: the UI sees exactly what it would see on that Mac, nil sensors included.
//
// Values come from Apple's public specifications unless a line says UNCERTAIN. This is NOT a measurement of those Macs: only the
// Mac the author built this on has been measured; reports from other Macs are welcome (see CONTRIBUTING.md).

public struct MachineProfile: Sendable, Equatable {
    /// One `hw.perflevelN` entry. Level 0 is the most powerful, like the sysctl.
    public struct Level: Sendable, Equatable, Codable {
        public var name: String
        public var cores: Int
        /// hw.perflevelN.cpusperl2: cores that share one L2 (= cores per cluster).
        public var cpusPerL2: Int
        public var l2Bytes: Int
    }

    public let name: String
    /// hw.model
    public let modelIdentifier: String
    /// machdep.cpu.brand_string
    public let chip: String
    /// Empty = the Mac reports no `hw.perflevel*` (the app then shows one cluster of "Cores").
    public let levels: [Level]
    /// Logical CPUs when `levels` is empty.
    public let plainCores: Int
    /// nil = no `gpu-core-count` property.
    public let gpuCores: Int?
    public let hasBattery: Bool
    /// What SMC `FNum` says. 0 = no fans.
    public let fanCount: Int
    /// false = no AppleSMC user client at all.
    public let hasSMC: Bool
    /// false = no IOHID "tdie" temperature services.
    public let hasDieTemperature: Bool
    /// false = no IOReport "Energy Model" group (no CPU / GPU / ANE watts).
    public let hasEnergyModel: Bool
    /// false = the optional root helper is not installed: the app runs without it (profile "nohelper").
    public var helperAvailable: Bool = true

    public var totalCores: Int { levels.isEmpty ? plainCores : levels.reduce(0) { $0 + $1.cores } }

    // MARK: the profiles

    /// MacBook Air M2 13": fanless (public spec). 4P + 4E (spec). GPU: 8 or 10 cores, the 10-core one is used.
    /// L2 sizes: P cluster 16 MB, E cluster 4 MB (UNCERTAIN: from teardown / benchmark write-ups, not from Apple).
    public static let air = MachineProfile(
        name: "air", modelIdentifier: "Mac14,2", chip: "Apple M2",
        levels: [Level(name: "Performance", cores: 4, cpusPerL2: 4, l2Bytes: 16 << 20), Level(name: "Efficiency", cores: 4, cpusPerL2: 4, l2Bytes: 4 << 20)],
        plainCores: 8, gpuCores: 10, hasBattery: true, fanCount: 0, hasSMC: true, hasDieTemperature: true, hasEnergyModel: true)

    /// Mac mini M2: no battery, one fan (public spec). 4P + 4E, 10 GPU cores (spec). L2 as the Air (UNCERTAIN).
    public static let mini = MachineProfile(
        name: "mini", modelIdentifier: "Mac14,3", chip: "Apple M2",
        levels: [Level(name: "Performance", cores: 4, cpusPerL2: 4, l2Bytes: 16 << 20), Level(name: "Efficiency", cores: 4, cpusPerL2: 4, l2Bytes: 4 << 20)],
        plainCores: 8, gpuCores: 10, hasBattery: false, fanCount: 1, hasSMC: true, hasDieTemperature: true, hasEnergyModel: true)

    /// MacBook Pro 13" M1 (2020): 4P + 4E, 8 GPU cores, one fan (public spec). L2: P 12 MB, E 4 MB (UNCERTAIN, benchmark write-ups).
    /// "Older cluster naming": the level names are "Performance" / "Efficiency" with no "Super" level (as on every chip before the M5 Pro / Max).
    public static let m1 = MachineProfile(
        name: "m1", modelIdentifier: "MacBookPro17,1", chip: "Apple M1",
        levels: [Level(name: "Performance", cores: 4, cpusPerL2: 4, l2Bytes: 12 << 20), Level(name: "Efficiency", cores: 4, cpusPerL2: 4, l2Bytes: 4 << 20)],
        plainCores: 8, gpuCores: 8, hasBattery: true, fanCount: 1, hasSMC: true, hasDieTemperature: true, hasEnergyModel: true)

    /// Mac Studio M2 Ultra: 16P + 8E, 76 GPU cores (the top option), two fans, no battery (public spec).
    /// Cluster layout 4 clusters of 4 P and 2 clusters of 4 E, L2 16 MB / 4 MB per cluster (UNCERTAIN: two M2 Max dies; Apple does not publish it).
    public static let studio = MachineProfile(
        name: "studio", modelIdentifier: "Mac14,14", chip: "Apple M2 Ultra",
        levels: [Level(name: "Performance", cores: 16, cpusPerL2: 4, l2Bytes: 16 << 20), Level(name: "Efficiency", cores: 8, cpusPerL2: 4, l2Bytes: 4 << 20)],
        plainCores: 24, gpuCores: 76, hasBattery: false, fanCount: 2, hasSMC: true, hasDieTemperature: true, hasEnergyModel: true)

    /// A macOS virtual machine on Apple silicon. Model "VirtualMac2,1" and a brand string ending in "(Virtual)" are what guests report
    /// (UNCERTAIN: remembered from VM guests, not measured here). No SMC, no IOHID temperatures, no IOReport energy channels, no battery,
    /// no perflevels (UNCERTAIN: a guest may report one level), no gpu-core-count. 4 CPUs is only an example.
    public static let nosensors = MachineProfile(
        name: "nosensors", modelIdentifier: "VirtualMac2,1", chip: "Apple M2 (Virtual)",
        levels: [], plainCores: 4, gpuCores: nil, hasBattery: false, fanCount: 0, hasSMC: false, hasDieTemperature: false, hasEnergyModel: false)

    /// A MacBook Air M2 on which the optional root helper was never installed: the first-run state of every new user.
    public static let nohelper = MachineProfile(
        name: "nohelper", modelIdentifier: air.modelIdentifier, chip: air.chip, levels: air.levels, plainCores: air.plainCores,
        gpuCores: air.gpuCores, hasBattery: true, fanCount: 0, hasSMC: true, hasDieTemperature: true, hasEnergyModel: true, helperAvailable: false)

    public static let all: [MachineProfile] = [air, mini, m1, studio, nosensors, nohelper]

    public static func named(_ n: String) -> MachineProfile? { all.first { $0.name == n } }

    /// The profile chosen with LUCID_MACHINE for this process, nil when unset (or unknown: a typo must not silently fake a Mac, so it is reported on stderr).
    public static let active: MachineProfile? = {
        guard let v = ProcessInfo.processInfo.environment["LUCID_MACHINE"], !v.isEmpty else { return nil }
        guard let p = named(v) else {
            FileHandle.standardError.write(Data("LUCID_MACHINE=\(v) is not a profile (\(all.map(\.name).joined(separator: ", "))): ignored\n".utf8))
            return nil
        }
        FileHandle.standardError.write(Data("LUCID_MACHINE=\(p.name): sources answer like \(p.modelIdentifier) (\(p.chip)). Test only.\n".utf8))
        return p
    }()

    // MARK: what the sources ask

    /// Whether `key` is one this profile answers (when it is, the real value is never used, even if the profile says "missing").
    public func owns(_ key: String) -> Bool {
        key == "hw.model" || key == "machdep.cpu.brand_string" || key == "hw.nperflevels" || key.hasPrefix("hw.perflevel")
            || key == "hw.ncpu" || key == "hw.physicalcpu" || key == "hw.logicalcpu" || key == "hw.physicalcpu_max" || key == "hw.logicalcpu_max"
    }

    /// The sysctl value as text, in the form `CPUTopology.parse` reads (numbers as decimal). nil = the key does not exist on that Mac.
    public func sysctl(_ key: String) -> String? {
        switch key {
        case "hw.model": return modelIdentifier
        case "machdep.cpu.brand_string": return chip
        case "hw.ncpu", "hw.physicalcpu", "hw.logicalcpu", "hw.physicalcpu_max", "hw.logicalcpu_max": return String(totalCores)
        case "hw.nperflevels": return levels.isEmpty ? nil : String(levels.count)
        default:
            // hw.perflevelN.<field>
            guard key.hasPrefix("hw.perflevel"), levels.isEmpty == false else { return nil }
            let rest = key.dropFirst("hw.perflevel".count)
            guard let dot = rest.firstIndex(of: "."), let n = Int(rest[..<dot]), n >= 0, n < levels.count else { return nil }
            let l = levels[n]
            switch rest[rest.index(after: dot)...] {
            case "name": return l.name
            case "physicalcpu", "logicalcpu", "physicalcpu_max", "logicalcpu_max": return String(l.cores)
            case "cpusperl2": return String(l.cpusPerL2)
            case "l2cachesize": return String(l.l2Bytes)
            default: return nil
            }
        }
    }

    /// Per-core loads of the real Mac reshaped to this profile's core count (the real list repeats; order = host_processor_info order).
    public func reshape(loads: [Double]) -> [Double] {
        guard !loads.isEmpty else { return [] }
        return (0..<totalCores).map { loads[$0 % loads.count] }
    }
}
