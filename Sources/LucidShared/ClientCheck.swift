import Foundation
import Darwin

/// The helper's check of who is on the other end of an XPC connection. Lives in LucidShared so tests can run it.
public enum ClientCheck {
    /// The audit token of a connection, or nil when this macOS does not expose it.
    /// `auditToken` is not public API on NSXPCConnection, so it is read only after a selector check
    /// (a plain KVC call on a missing key would crash the daemon). The audit token names the exact
    /// process incarnation, so unlike a pid it cannot be reused by another process.
    public static func auditToken(of connection: NSXPCConnection) -> audit_token_t? {
        let sel = NSSelectorFromString("auditToken")
        guard connection.responds(to: sel), let boxed = connection.value(forKey: "auditToken") as? NSValue else { return nil }
        var token = audit_token_t()
        // Only accept a box that holds exactly an audit_token_t: another struct would fill `token` with garbage.
        var size = 0, align = 0
        NSGetSizeAndAlignment(boxed.objCType, &size, &align)
        guard size == MemoryLayout<audit_token_t>.size else { return nil }
        boxed.getValue(&token, size: MemoryLayout<audit_token_t>.size)
        return token
    }

    /// Executable path of the process behind an audit token. `proc_pidpath_audittoken` fails when the token
    /// no longer names a live process incarnation, so a reused pid cannot lend its path to another process.
    public static func executablePath(of token: audit_token_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        var t = token
        let n = proc_pidpath_audittoken(&t, &buf, UInt32(buf.count))
        guard n > 0 else { return nil }
        return String(decoding: buf.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Path of a pid via proc_pidpath.
    public static func pidPath(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard n > 0 else { return nil }
        return String(decoding: buf.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Path of the process on the other end of a connection: through the audit token when available,
    /// otherwise through the pid (documented in docs/HELPER.md: the pid can be reused in a short window).
    public static func clientPath(of connection: NSXPCConnection) -> String? {
        if let t = auditToken(of: connection) { return executablePath(of: t) }
        return pidPath(connection.processIdentifier)
    }

    /// Second check, after the code requirement: the client must run from the installed app.
    public static func isInstalledClient(path: String?) -> Bool { path == LucidIDs.clientExecutablePath }
}
