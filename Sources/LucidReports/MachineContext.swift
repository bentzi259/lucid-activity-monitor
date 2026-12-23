import Foundation
import CryptoKit
import LucidCore

/// What every report says about the Mac and the app: version numbers, a model identifier, a chip family and counts. Nothing that names a person or a machine.
public struct MachineContext: Equatable, Sendable {
    public var appVersion: String
    public var build: Int
    public var macOS: String
    public var model: String
    public var chip: ProblemReport.Chip
    public var cpuP: Int
    public var cpuE: Int
    public var gpuCores: Int
    public var hasBattery: Bool
    public var fanCount: Int
    public var missingSensors: [ProblemReport.Sensor]

    public init(appVersion: String, build: Int, macOS: String, model: String, chip: ProblemReport.Chip, cpuP: Int, cpuE: Int,
                gpuCores: Int, hasBattery: Bool, fanCount: Int, missingSensors: [ProblemReport.Sensor]) {
        self.appVersion = appVersion; self.build = build; self.macOS = macOS; self.model = model; self.chip = chip; self.cpuP = cpuP
        self.cpuE = cpuE; self.gpuCores = gpuCores; self.hasBattery = hasBattery; self.fanCount = fanCount; self.missingSensors = missingSensors
    }

    /// "Apple M3 Pro" -> m3; anything else (a VM, a future chip) -> other.
    public static func chipFamily(_ brand: String?) -> ProblemReport.Chip {
        guard let brand, let r = brand.range(of: "Apple M[1-5]", options: .regularExpression) else { return .other }
        return ProblemReport.Chip(rawValue: "m" + String(brand[r].last!)) ?? .other
    }

    /// Sensors this Mac does not offer at all (a Mac without fans lists "fans"), from the capability dump.
    public static func missing(_ c: Capabilities) -> [ProblemReport.Sensor] {
        var m: [ProblemReport.Sensor] = []
        if c.dieTemperatureSensors.isEmpty { m.append(.cpuTemp) }
        if c.fanCount < 1 { m.append(.fans) }
        if c.powerChannelsUsed.isEmpty { m.append(.power) }
        if !c.batteryPresent { m.append(.battery) }
        if c.gpuCores == nil { m.append(.gpuUtilization) }
        return m.sorted { $0.rawValue < $1.rawValue }
    }

    /// `version` / `build` come from Info.plist; a value that does not fit the relay's pattern becomes 0.0.0 / 0.
    public static func from(_ c: Capabilities, version: String?, build: String?) -> MachineContext {
        let efficiency = c.perfLevels.filter { $0.name.lowercased().contains("efficiency") }.reduce(0) { $0 + $1.cores }
        let performance = c.perfLevels.reduce(0) { $0 + $1.cores } - efficiency
        let v = (version ?? "").range(of: "^[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}(-(alpha|beta|rc)\\.[0-9]{1,3})?$", options: .regularExpression) != nil ? version! : "0.0.0"
        let model = (c.modelIdentifier ?? "").range(of: "^[A-Za-z]{3,12}[0-9]{1,2},[0-9]{1,2}$", options: .regularExpression) != nil ? c.modelIdentifier! : "Unknown0,0"
        return MachineContext(appVersion: v, build: Int(build ?? "") ?? 0, macOS: c.macOS, model: model, chip: chipFamily(c.chip),
                              cpuP: min(64, max(0, performance)), cpuE: min(64, efficiency), gpuCores: min(256, c.gpuCores ?? 0),
                              hasBattery: c.batteryPresent, fanCount: min(16, max(0, c.fanCount)), missingSensors: missing(c))
    }

    public static func current(bundle: Bundle = .main) -> MachineContext {
        from(Capabilities.current(), version: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
             build: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
    }

    public func report(kind: ProblemReport.Kind, signature: String, frames: [ProblemReport.Frame] = [], extraMissing: [ProblemReport.Sensor] = [],
                       installId: String, timestamp: Int) -> ProblemReport {
        let missing = Array(Set(missingSensors + extraMissing)).sorted { $0.rawValue < $1.rawValue }
        return ProblemReport(appVersion: appVersion, build: build, macOS: macOS, model: model, chip: chip, cpuP: cpuP, cpuE: cpuE,
                             gpuCores: gpuCores, hasBattery: hasBattery, fanCount: fanCount, missingSensors: missing, kind: kind,
                             signature: signature, frames: frames, installId: installId, timestamp: timestamp)
    }
}

/// A stable hash that groups the same problem: the first 5 frames inside Lucid (image UUID + offset), or for a problem without frames the kind and a short seed.
public enum ReportSignature {
    public static func make(kind: ProblemReport.Kind, frames: [ProblemReport.Frame], seed: String = "") -> String {
        var text = kind.rawValue
        for f in frames.prefix(5) { text += "|\(f.imageUUID.lowercased()):\(f.offset)" }
        if frames.isEmpty { text += "|" + seed }
        return SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
