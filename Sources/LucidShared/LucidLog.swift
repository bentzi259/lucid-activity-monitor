import Foundation
import os

/// Where the app writes its own failures. Every call goes to the unified log (Console.app, subsystem `io.github.bentzi259.lucid`) with the
/// full message, which never leaves the Mac. Only the typed pieces (subsystem, category, code, level) can be counted for the optional
/// anonymous usage statistics: the code list below is the whole vocabulary, mirrored in relay/src/events.ts. Add a code here AND there.
public enum LucidLog {
    public static let osSubsystem = "io.github.bentzi259.lucid"

    public enum Subsystem: String, CaseIterable, Codable, Sendable { case app, core, helper, cosmos, instruments, vitals, reports, telemetry }
    public enum Category: String, CaseIterable, Codable, Sendable { case render, sensors, helper, network, reports, safety, process, telemetry }
    public enum Level: String, CaseIterable, Codable, Sendable { case warning, error, fault }

    public enum Code: String, CaseIterable, Codable, Sendable {
        case shaderCompileFailed, sensorReadFailed, sensorMissing, helperXPCError, helperRegisterFailed, helperNotAnswering
        case watchdogRebuild, speedTestFailed, reportSendFailed, telemetrySendFailed, safeOutputRefused, processActionFailed

        public var category: Category {
            switch self {
            case .shaderCompileFailed, .watchdogRebuild: .render
            case .sensorReadFailed, .sensorMissing: .sensors
            case .helperXPCError, .helperRegisterFailed, .helperNotAnswering: .helper
            case .speedTestFailed: .network
            case .reportSendFailed: .reports
            case .telemetrySendFailed: .telemetry
            case .safeOutputRefused: .safety
            case .processActionFailed: .process
            }
        }
    }

    /// What a sink (the telemetry counter) sees. No message.
    public struct Entry: Equatable, Sendable {
        public var subsystem: Subsystem, category: Category, code: Code, level: Level
        public init(subsystem: Subsystem, category: Category, code: Code, level: Level) { self.subsystem = subsystem; self.category = category; self.code = code; self.level = level }
    }

    private final class SinkBox: @unchecked Sendable {
        let lock = NSLock()
        var sink: (@Sendable (Entry) -> Void)?
    }
    private static let box = SinkBox()

    /// The one consumer of counted entries (set by the telemetry engine at launch; nil = nothing is counted).
    public static func setSink(_ sink: (@Sendable (Entry) -> Void)?) { box.lock.lock(); box.sink = sink; box.lock.unlock() }

    public static func warning(_ code: Code, in s: Subsystem = .app, _ message: @autoclosure () -> String = "") { emit(code, .warning, s, message()) }
    public static func error(_ code: Code, in s: Subsystem = .app, _ message: @autoclosure () -> String = "") { emit(code, .error, s, message()) }
    public static func fault(_ code: Code, in s: Subsystem = .app, _ message: @autoclosure () -> String = "") { emit(code, .fault, s, message()) }

    public static func emit(_ code: Code, _ level: Level, _ s: Subsystem, _ message: String) {
        let logger = Logger(subsystem: osSubsystem, category: code.category.rawValue)
        switch level {
        case .warning: logger.warning("[\(code.rawValue, privacy: .public)] \(s.rawValue, privacy: .public): \(message, privacy: .private)")
        case .error: logger.error("[\(code.rawValue, privacy: .public)] \(s.rawValue, privacy: .public): \(message, privacy: .private)")
        case .fault: logger.fault("[\(code.rawValue, privacy: .public)] \(s.rawValue, privacy: .public): \(message, privacy: .private)")
        }
        box.lock.lock(); let sink = box.sink; box.lock.unlock()
        sink?(Entry(subsystem: s, category: code.category, code: code, level: level))
    }
}
