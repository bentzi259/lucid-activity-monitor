import Foundation
import IOKit

// Battery and charger numbers from the AppleSmartBattery IOKit service. Readable without root.
// Fields are read one key at a time (IORegistryEntryCreateCFProperty): the full property dictionary carries
// kilobytes of raw blobs (BatteryData, PortControllerInfo, FedDetails) that nothing here needs.
// Units as read from AppleSmartBattery on macOS 26: mV, mA, mW, minutes, centi-degrees C.

public struct AdapterInfo: Sendable, Equatable {
    public var name: String
    public var manufacturer: String?
    /// Rated watts the charger announced.
    public var watts: Int
    public var voltageMV: Int?
    public var currentMA: Int?
    public var isWireless: Bool
    public init(name: String, manufacturer: String? = nil, watts: Int, voltageMV: Int? = nil, currentMA: Int? = nil, isWireless: Bool = false) {
        self.name = name; self.manufacturer = manufacturer; self.watts = watts
        self.voltageMV = voltageMV; self.currentMA = currentMA; self.isWireless = isWireless
    }
}

public struct BatterySnapshot: Sendable, Equatable {
    public var externalConnected: Bool
    public var isCharging: Bool
    public var fullyCharged: Bool
    /// CurrentCapacity: percent on this hardware.
    public var percent: Int
    public var voltageMV: Int
    /// Signed: positive = into the battery, negative = out of it.
    public var amperageMA: Int
    /// Minutes; nil when the battery reports 65535 (unknown).
    public var minutesToFull: Int?
    public var minutesToEmpty: Int?
    public var temperatureC: Double?
    public var cycleCount: Int?
    public var designCycleCount: Int?
    public var nominalCapacityMAh: Int?
    public var designCapacityMAh: Int?
    public var adapter: AdapterInfo?
    // PowerTelemetryData, mW
    public var systemPowerInMW: Int?
    public var systemLoadMW: Int?
    public var batteryPowerMW: Int?
    public var adapterLossMW: Int?
    // ChargerData
    public var chargingCurrentMA: Int?
    public var chargingVoltageMV: Int?
    /// TimeChargingThermallyLimited: a counter whose unit and reset rule Apple does not document.
    public var thermallyLimitedCounter: Int?
    /// ChargerData.SlowChargingReason / NotChargingReason / ChargerInhibitReason: 0 = none. The codes are undocumented:
    /// only zero / not zero is interpreted.
    public var slowChargingReason: Int?
    public var notChargingReason: Int?
    public var chargerInhibitReason: Int?
    /// Highest of the cell voltages (mV per cell); nil when not reported.
    public var cellVoltageMaxMV: Int?
    /// Sum of PowerTelemetryData's accumulator counts: it changes only when macOS refreshed the telemetry (every 20-60 s),
    /// so an unchanged value means the watts are old.
    public var telemetryStamp: Int?
    /// macOS "Maximum Capacity" percent (system_profiler), nil until first read. Not derived from the fields above.
    public var healthPercent: Int?
    /// hw.model of this Mac (for example "Mac14,2"); picks the charger rule in LucidInsight.
    public var modelIdentifier: String?
    /// Number of cells in the pack (the length of the CellVoltage list); nil when not reported.
    public var cellCount: Int?

    public init(externalConnected: Bool = false, isCharging: Bool = false, fullyCharged: Bool = false, percent: Int = 0,
                voltageMV: Int = 0, amperageMA: Int = 0, minutesToFull: Int? = nil, minutesToEmpty: Int? = nil,
                temperatureC: Double? = nil, cycleCount: Int? = nil, designCycleCount: Int? = nil,
                nominalCapacityMAh: Int? = nil, designCapacityMAh: Int? = nil, adapter: AdapterInfo? = nil,
                systemPowerInMW: Int? = nil, systemLoadMW: Int? = nil, batteryPowerMW: Int? = nil, adapterLossMW: Int? = nil,
                chargingCurrentMA: Int? = nil, chargingVoltageMV: Int? = nil, thermallyLimitedCounter: Int? = nil,
                healthPercent: Int? = nil, slowChargingReason: Int? = nil, notChargingReason: Int? = nil,
                chargerInhibitReason: Int? = nil, cellVoltageMaxMV: Int? = nil, telemetryStamp: Int? = nil) {
        self.slowChargingReason = slowChargingReason; self.notChargingReason = notChargingReason
        self.chargerInhibitReason = chargerInhibitReason; self.cellVoltageMaxMV = cellVoltageMaxMV; self.telemetryStamp = telemetryStamp
        self.externalConnected = externalConnected; self.isCharging = isCharging; self.fullyCharged = fullyCharged
        self.percent = percent; self.voltageMV = voltageMV; self.amperageMA = amperageMA
        self.minutesToFull = minutesToFull; self.minutesToEmpty = minutesToEmpty; self.temperatureC = temperatureC
        self.cycleCount = cycleCount; self.designCycleCount = designCycleCount
        self.nominalCapacityMAh = nominalCapacityMAh; self.designCapacityMAh = designCapacityMAh; self.adapter = adapter
        self.systemPowerInMW = systemPowerInMW; self.systemLoadMW = systemLoadMW
        self.batteryPowerMW = batteryPowerMW; self.adapterLossMW = adapterLossMW
        self.chargingCurrentMA = chargingCurrentMA; self.chargingVoltageMV = chargingVoltageMV
        self.thermallyLimitedCounter = thermallyLimitedCounter; self.healthPercent = healthPercent
    }

    /// Power through the battery in watts from Voltage x Amperage (+ into the battery, - out of it).
    public var batteryWatts: Double { Double(voltageMV) * Double(amperageMA) / 1_000_000 }
}

/// Reads AppleSmartBattery. nil from `init` = this Mac has no battery (desktop).
public final class BatterySource: @unchecked Sendable {
    private let service: io_service_t

    public convenience init?(profile: MachineProfile? = MachineProfile.active) {
        if let p = profile, !p.hasBattery { return nil }   // LUCID_MACHINE: a desktop (or VM)
        self.init(adopting: IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery")))
    }

    /// Takes over one reference to `s` (0 = none). nil, with the reference released exactly once, when there is no pack.
    /// `installedOverride` stands in for the BatteryInstalled property (tests).
    init?(adopting s: io_service_t, installedOverride: Bool? = nil) {
        guard s != 0 else { return nil }
        // A desktop can still publish the service; BatteryInstalled says whether a pack is there.
        // Decided before `service` is assigned: once every stored property is set, a `return nil` still runs deinit,
        // which would release the service a second time.
        let installed = installedOverride ?? ((Self.prop(s, "BatteryInstalled") as? NSNumber)?.boolValue ?? true)
        if !installed { IOObjectRelease(s); return nil }
        service = s
    }
    deinit { IOObjectRelease(service) }

    private static func prop(_ s: io_service_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(s, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    /// IOKit stores negative currents as unsigned 64-bit; reinterpret them.
    static func signed(_ n: NSNumber) -> Int {
        let u = n.uint64Value
        if u > UInt64(Int64.max) { return Int(Int64(bitPattern: u)) }
        return n.intValue
    }
    static func int(_ d: [String: Any]?, _ key: String) -> Int? { (d?[key] as? NSNumber).map(signed) }

    public func read() -> BatterySnapshot? {
        Self.snapshot { Self.prop(self.service, $0) }
    }

    /// Maps registry properties to a snapshot. `get` returns the property for a top-level key (one IOKit call each
    /// in `read()`; a dictionary lookup in tests). nil when CurrentCapacity is missing.
    private static let model = MachineInfo.sysctl("hw.model")

    static func snapshot(_ get: (String) -> Any?) -> BatterySnapshot? {
        func int(_ key: String) -> Int? { (get(key) as? NSNumber).map(signed) }
        func flag(_ key: String) -> Bool { (get(key) as? NSNumber)?.boolValue ?? false }
        guard let pct = int("CurrentCapacity") else { return nil }
        var b = BatterySnapshot()
        b.modelIdentifier = Self.model
        b.percent = pct
        b.externalConnected = flag("ExternalConnected")
        b.isCharging = flag("IsCharging")
        b.fullyCharged = flag("FullyCharged")
        b.voltageMV = int("Voltage") ?? 0
        b.amperageMA = int("Amperage") ?? 0
        func minutes(_ k: String) -> Int? { int(k).flatMap { $0 >= 0 && $0 < 65535 ? $0 : nil } }
        b.minutesToFull = minutes("AvgTimeToFull")
        b.minutesToEmpty = minutes("AvgTimeToEmpty")
        b.temperatureC = int("Temperature").map { Double($0) / 100 }
        b.cycleCount = int("CycleCount")
        b.designCycleCount = int("DesignCycleCount9C")
        b.nominalCapacityMAh = int("NominalChargeCapacity")
        b.designCapacityMAh = int("DesignCapacity")
        if b.externalConnected, let a = get("AdapterDetails") as? [String: Any], let w = Self.int(a, "Watts") {
            b.adapter = AdapterInfo(name: (a["Name"] as? String) ?? (a["Description"] as? String) ?? "Charger",
                                    manufacturer: a["Manufacturer"] as? String, watts: w,
                                    voltageMV: Self.int(a, "AdapterVoltage"), currentMA: Self.int(a, "Current"),
                                    isWireless: (a["IsWireless"] as? NSNumber)?.boolValue ?? false)
        }
        if let t = get("PowerTelemetryData") as? [String: Any] {
            b.systemPowerInMW = Self.int(t, "SystemPowerIn"); b.systemLoadMW = Self.int(t, "SystemLoad")
            b.batteryPowerMW = Self.int(t, "BatteryPower"); b.adapterLossMW = Self.int(t, "AdapterEfficiencyLoss")
            if let a = Self.int(t, "SystemPowerInAccumulatorCount"), let l = Self.int(t, "SystemLoadAccumulatorCount") { b.telemetryStamp = a &+ l }
        }
        if let c = get("ChargerData") as? [String: Any] {
            b.chargingCurrentMA = Self.int(c, "ChargingCurrent"); b.chargingVoltageMV = Self.int(c, "ChargingVoltage")
            b.thermallyLimitedCounter = Self.int(c, "TimeChargingThermallyLimited")
            b.slowChargingReason = Self.int(c, "SlowChargingReason"); b.notChargingReason = Self.int(c, "NotChargingReason")
            b.chargerInhibitReason = Self.int(c, "ChargerInhibitReason")
        }
        if let cells = get("CellVoltage") as? [Any] {
            b.cellVoltageMaxMV = cells.compactMap { ($0 as? NSNumber).map(signed) }.max()
            if !cells.isEmpty { b.cellCount = cells.count }
        }
        return b
    }
}

/// macOS's own "Maximum Capacity" (what System Settings shows). It is not a ratio of any IOKit field we could find
/// (Nominal/Design gives 89.5% where macOS says 94%), so it is read from `system_profiler SPPowerDataType` at launch
/// and at most once an hour, on a background queue.
public final class BatteryHealthReader: @unchecked Sendable {
    public static let shared = BatteryHealthReader()
    private let lock = NSLock()
    private var value: Int?
    private var lastStart: Date?
    private let every: TimeInterval = 3600

    /// Latest known value; starts a refresh in the background when it is older than an hour. Never blocks.
    public func current() -> Int? {
        lock.lock()
        let due = lastStart.map { Date().timeIntervalSince($0) >= every } ?? true
        if due { lastStart = Date() }
        let v = value
        lock.unlock()
        if due { DispatchQueue.global(qos: .utility).async { [self] in refresh() } }
        return v
    }

    private func refresh() {
        guard let r = Self.run(), !r.timedOut, let v = Self.parseJSON(r.out) ?? Self.parse(r.out) else { return }
        lock.lock(); value = v; lock.unlock()
    }

    /// `system_profiler -json SPPowerDataType`: the key does not depend on the system language.
    /// "sppower_battery_health_maximum_capacity": "93%" -> 93.
    public static func parseJSON(_ text: String) -> Int? {
        guard let root = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let items = root["SPPowerDataType"] as? [[String: Any]] else { return nil }
        for item in items {
            guard let info = item["spbattery_information"] as? [String: Any],
                  let h = info["sppower_battery_health_info"] as? [String: Any],
                  let s = h["sppower_battery_health_maximum_capacity"] as? String else { continue }
            if let v = Int(s.filter(\.isNumber)), (1...100).contains(v) { return v }
        }
        return nil
    }

    /// Fallback for the plain-text output: "Maximum Capacity: 94%" -> 94 (English labels only).
    public static func parse(_ text: String) -> Int? {
        for line in text.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("Maximum Capacity:") else { continue }
            let digits = t.dropFirst("Maximum Capacity:".count).prefix { $0 == " " || $0.isNumber }.filter(\.isNumber)
            if let v = Int(digits), (1...100).contains(v) { return v }
        }
        return nil
    }

    private static func run() -> ProcessRun.Result? {
        ProcessRun.run("/usr/sbin/system_profiler", ["-json", "SPPowerDataType"], timeout: 20, background: true)
    }
}
