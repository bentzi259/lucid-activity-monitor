import LucidShared
import Foundation

/// Where the diagnostic hooks may write files (LUCID_PERF_FILE, LUCID_SNAPSHOT, LUCID_SNAP_DIR): under the
/// temporary folder, ~/Library/Caches or ~/Library/Logs, never at an arbitrary path an environment variable names.
public enum SafeOutput {
    public static func roots(home: String = NSHomeDirectory(), temp: String = NSTemporaryDirectory()) -> [String] {
        [temp, home + "/Library/Caches", home + "/Library/Logs", "/private/tmp", "/tmp"].map(real)
    }

    /// The path with every symlink resolved by the file system (realpath), for a path whose last components may not exist yet:
    /// the deepest existing folder is resolved and the rest appended. Foundation's resolvingSymlinksInPath is not used because it
    /// maps /private/tmp to /tmp for existing paths but leaves a path to a file that does not exist yet as /private/tmp/…, so the two never matched.
    static func real(_ path: String) -> String {
        var head = URL(fileURLWithPath: path).standardized.path
        var tail: [String] = []
        while head != "/" {
            if let r = realpath(head, nil) {
                defer { free(r) }
                let base = String(cString: r)
                return tail.isEmpty ? base : (base == "/" ? "" : base) + "/" + tail.reversed().joined(separator: "/")
            }
            tail.append((head as NSString).lastPathComponent)
            head = (head as NSString).deletingLastPathComponent
        }
        return "/" + tail.reversed().joined(separator: "/")
    }

    /// The standardized path when it is inside an allowed folder, else nil.
    public static func allowed(_ path: String, roots: [String] = SafeOutput.roots()) -> String? {
        guard path.hasPrefix("/") else { return nil }
        // Resolve ".." and every symlink, the final component too (a link planted at the file name must not leave the allowed folders). The file itself may not exist yet.
        // A symlink as the file itself is refused, dangling or not: realpath cannot follow a dangling one, and the write would.
        var st = stat()
        if lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK { return nil }
        let resolved = real(path)
        for r in roots where resolved == r || resolved.hasPrefix(r.hasSuffix("/") ? r : r + "/") { return resolved }
        return nil
    }

    /// `allowed`, with a one-line note on stderr when the path is refused.
    public static func checked(_ path: String, for what: String) -> String? {
        if let ok = allowed(path) { return ok }
        LucidLog.warning(.safeOutputRefused, in: .app, "\(what)")
        FileHandle.standardError.write(Data("Lucid: \(what) must point into the temporary folder, ~/Library/Caches or ~/Library/Logs; ignored: \(path)\n".utf8))
        return nil
    }
}
