import Foundation
import LucidShared

/// Reads the app's own crash file (~/Library/Logs/DiagnosticReports/Lucid-*.ips) and keeps ONLY what a report may carry:
/// the frames of the crashing thread that lie in Lucid's own binary, as [image UUID, offset], plus the version and time.
/// The raw file is never uploaded: it holds a per-machine id (crashReporterKey), the process path, the user id and every loaded image path.
public enum CrashReportParser {
    public struct Parsed: Equatable, Sendable {
        public var frames: [ProblemReport.Frame]
        public var appVersion: String?
        public var build: Int?
        public var timestamp: Int?
        /// Only used inside the hash; never sent.
        public var exceptionSeed: String
    }

    public static let maxFileBytes = 8 * 1024 * 1024
    public static let maxFrames = 16

    static func parseTimestamp(_ s: String?) -> Int? {
        guard let s else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SS Z"
        return f.date(from: s).map { Int($0.timeIntervalSince1970) }
    }

    /// nil when the file is not a crash of this app (other app, other bug type, malformed).
    public static func parse(_ data: Data, bundleID: String = LucidIDs.appBundleID, appName: String = LucidIDs.appName) -> Parsed? {
        guard data.count <= maxFileBytes, let nl = data.firstIndex(of: 0x0A) else { return nil }
        guard let head = try? JSONSerialization.jsonObject(with: data[..<nl]) as? [String: Any],
              head["bundleID"] as? String == bundleID, "\(head["bug_type"] ?? "")" == "309",
              let body = try? JSONSerialization.jsonObject(with: data[data.index(after: nl)...]) as? [String: Any],
              let images = body["usedImages"] as? [[String: Any]], let threads = body["threads"] as? [[String: Any]] else { return nil }
        let own = Set(images.indices.filter { i in
            images[i]["CFBundleIdentifier"] as? String == bundleID || (images[i]["source"] as? String == "P" && images[i]["name"] as? String == appName)
        })
        let faulting = (body["faultingThread"] as? Int) ?? 0
        var frames: [ProblemReport.Frame] = []
        if threads.indices.contains(faulting), let fs = threads[faulting]["frames"] as? [[String: Any]] {
            for f in fs {
                guard let idx = f["imageIndex"] as? Int, own.contains(idx), let off = f["imageOffset"] as? Int, off >= 0,
                      let uuid = images[idx]["uuid"] as? String else { continue }
                frames.append(.init(imageUUID: uuid.uppercased(), offset: off))
                if frames.count == maxFrames { break }
            }
        }
        let ex = body["exception"] as? [String: Any]
        let seed = "\(ex?["type"] ?? "")/\(ex?["signal"] ?? "")"
        let build = (head["build_version"] as? String).flatMap { Int($0) }
        return Parsed(frames: frames, appVersion: head["app_version"] as? String, build: build,
                      timestamp: parseTimestamp(head["timestamp"] as? String), exceptionSeed: seed)
    }
}

/// Finds Lucid's crash files that are new since the last scan.
public enum CrashScanner {
    public static var defaultDir: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports") }

    /// Files named "Lucid-*.ips" (the process name the system uses) modified after `since`, newest last, at most `limit`.
    public static func newFiles(in dir: URL = defaultDir, since: Date, limit: Int = 10, appName: String = LucidIDs.appName) -> [(url: URL, modified: Date)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var found: [(URL, Date)] = []
        for n in names where n.hasPrefix(appName + "-") && n.hasSuffix(".ips") {
            let u = dir.appendingPathComponent(n)
            if let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, m > since { found.append((u, m)) }
        }
        return found.sorted { $0.1 < $1.1 }.suffix(limit).map { (url: $0.0, modified: $0.1) }
    }
}
