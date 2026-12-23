import Foundation

/// One anonymous problem report. The fields, names and limits are exactly the relay's schema (relay/src/schema.ts):
/// enums, numbers and fixed-pattern strings only. There is no free-text field, so no process name, path or
/// user name has anywhere to go. `ReportValidator` repeats the relay's rules so a bad report never leaves the Mac.
public struct ProblemReport: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case crash, hang, sensorFailure, watchdog, helperDown }
    public enum Chip: String, Codable, CaseIterable, Sendable { case m1, m2, m3, m4, m5, other }
    public enum Sensor: String, Codable, CaseIterable, Sendable {
        case cpuTemp, gpuTemp, ssdTemp, batteryTemp, fans, power, cpuFrequency, gpuUtilization, battery
    }
    /// One stack frame inside Lucid's own binary: the binary's image UUID and the offset in it. Encoded as `[uuid, offset]`.
    public struct Frame: Codable, Equatable, Sendable {
        public var imageUUID: String
        public var offset: Int
        public init(imageUUID: String, offset: Int) { self.imageUUID = imageUUID; self.offset = offset }
        public init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            imageUUID = try c.decode(String.self); offset = try c.decode(Int.self)
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.unkeyedContainer()
            try c.encode(imageUUID); try c.encode(offset)
        }
    }

    public var appVersion: String
    public var build: Int
    public var macOS: String
    public var model: String
    public var chip: Chip
    public var cpuP: Int
    public var cpuE: Int
    public var gpuCores: Int
    public var hasBattery: Bool
    public var fanCount: Int
    public var missingSensors: [Sensor]
    public var kind: Kind
    public var signature: String
    public var frames: [Frame]
    public var installId: String
    public var timestamp: Int

    public init(appVersion: String, build: Int, macOS: String, model: String, chip: Chip, cpuP: Int, cpuE: Int, gpuCores: Int,
                hasBattery: Bool, fanCount: Int, missingSensors: [Sensor], kind: Kind, signature: String, frames: [Frame],
                installId: String, timestamp: Int) {
        self.appVersion = appVersion; self.build = build; self.macOS = macOS; self.model = model; self.chip = chip
        self.cpuP = cpuP; self.cpuE = cpuE; self.gpuCores = gpuCores; self.hasBattery = hasBattery; self.fanCount = fanCount
        self.missingSensors = missingSensors; self.kind = kind; self.signature = signature; self.frames = frames
        self.installId = installId; self.timestamp = timestamp
    }

    /// Exactly the bytes that are sent (and shown by "View last report"): stable key order, pretty-printed.
    public func json(pretty: Bool = true) -> String {
        let e = JSONEncoder()
        e.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: (try? e.encode(self)) ?? Data("{}".utf8), as: UTF8.self)
    }
    public func body() -> Data { Data(json(pretty: false).utf8) }
}

/// The relay's validation rules, repeated on the Mac (relay/src/schema.ts is the source of truth; a shared fixture test keeps them in step).
public enum ReportValidator {
    public static let maxBodyBytes = 8 * 1024
    public static let maxFrames = 32
    private static func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil && s.count <= 64 }

    /// nil when valid, else the name of the first bad field.
    public static func problem(_ r: ProblemReport, now: Int) -> String? {
        if !matches(r.appVersion, "^[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}(-(alpha|beta|rc)\\.[0-9]{1,3})?$") { return "appVersion" }
        if !(0...1_000_000).contains(r.build) { return "build" }
        if !matches(r.macOS, "^[0-9]{1,2}\\.[0-9]{1,2}(\\.[0-9]{1,2})?$") { return "macOS" }
        if !matches(r.model, "^[A-Za-z]{3,12}[0-9]{1,2},[0-9]{1,2}$") { return "model" }
        if !(0...64).contains(r.cpuP) { return "cpuP" }
        if !(0...64).contains(r.cpuE) { return "cpuE" }
        if !(0...256).contains(r.gpuCores) { return "gpuCores" }
        if !(0...16).contains(r.fanCount) { return "fanCount" }
        if Set(r.missingSensors).count != r.missingSensors.count { return "missingSensors" }
        if !matches(r.signature, "^[0-9a-f]{16,64}$") { return "signature" }
        if r.frames.count > maxFrames { return "frames" }
        let uuid = "^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$"
        for f in r.frames where !matches(f.imageUUID, uuid) || !(0...(1 << 40)).contains(f.offset) { return "frames" }
        if !r.frames.isEmpty && r.kind != .crash && r.kind != .hang { return "frames only for crash/hang" }
        if !matches(r.installId, uuid) { return "installId" }
        if !(0...4_000_000_000).contains(r.timestamp) { return "timestamp" }
        if abs(r.timestamp - now) > 2 * 86_400 { return "timestamp out of range" }
        if r.body().count > maxBodyBytes { return "size" }
        return nil
    }
}
