import Foundation
import Darwin

/// Start-up check of the root helper's own environment.
///
/// The launchd plist inside the app bundle is writable by the user who installed the app, and launchd re-reads it
/// at boot without a new Login Items approval (observed on macOS 26: an added `EnvironmentVariables` entry reaches
/// the helper's environment). What launchd does pin is the helper program itself: a swapped program fails with
/// EX_CONFIG. The hardened runtime makes dyld ignore `DYLD_*` variables, so injection does not work; this check
/// is a second layer that refuses to run at all when such a variable is present, so a changed plist cannot
/// even try.
public enum HelperGuard {
    /// Names of the environment variables that change what code the process loads.
    public static func dangerousVariables(in env: [String: String]) -> [String] {
        env.keys.filter { $0.hasPrefix("DYLD_") || $0 == "LD_LIBRARY_PATH" }.sorted()
    }

    public static func environmentIsClean(_ env: [String: String]) -> Bool {
        dangerousVariables(in: env).isEmpty
    }

    /// The environment the process was started with. dyld removes `DYLD_*` variables from `environ` of a hardened
    /// process (observed on macOS 26), so `ProcessInfo.environment` would never show them; the kernel's copy of the
    /// start-up arguments (KERN_PROCARGS2, the same one `ps eww` prints) still has them.
    public static func startupEnvironment(pid: pid_t = getpid()) -> [String: String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 8 else { return ProcessInfo.processInfo.environment }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 8 else { return ProcessInfo.processInfo.environment }
        return parseEnvironment(Array(buf.prefix(size)))
    }

    /// Parses a KERN_PROCARGS2 buffer: argc, exec path, padding, argv[argc], then the environment strings.
    static func parseEnvironment(_ buf: [UInt8]) -> [String: String] {
        guard buf.count > 8 else { return [:] }
        let argc = Int(buf.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var i = 4
        while i < buf.count, buf[i] != 0 { i += 1 }          // exec path
        while i < buf.count, buf[i] == 0 { i += 1 }          // NUL padding
        var skipped = 0
        while skipped < argc, i < buf.count {                // argv
            while i < buf.count, buf[i] != 0 { i += 1 }
            i += 1; skipped += 1
        }
        var env: [String: String] = [:]
        while i < buf.count {
            var j = i
            while j < buf.count, buf[j] != 0 { j += 1 }
            if j > i, let eq = buf[i..<j].firstIndex(of: UInt8(ascii: "=")) {
                env[String(decoding: buf[i..<eq], as: UTF8.self)] = String(decoding: buf[(eq + 1)..<j], as: UTF8.self)
            }
            i = j + 1
        }
        return env
    }

    /// Exit status when the helper refuses to start (EX_CONFIG, the same one launchd uses for a bad job).
    public static let refusalStatus: Int32 = 78
}
