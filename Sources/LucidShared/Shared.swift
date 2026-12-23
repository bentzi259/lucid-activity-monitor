import Foundation

/// Identifiers that the app bundle, the helper plist and the code must agree on.
/// Resources/Info.plist and Resources/<helperPlistName> are the files that ship; the build script reads its
/// identifiers from them and Tests/LucidAppTests/IdentifierConsistencyTests checks that every value here matches.
public enum LucidIDs {
    public static let appName = "Lucid"
    public static let appBundleID = "io.github.bentzi259.lucid"
    public static let helperLabel = "io.github.bentzi259.lucid.roothelper"
    public static let helperMachService = "io.github.bentzi259.lucid.helper"
    public static let helperPlistName = "io.github.bentzi259.lucid.roothelper.plist"
    /// Code identifier the build script signs the embedded helper with.
    public static let helperCodeID = helperMachService
    /// Code identifier of the dev probe tool. It is not part of the app, and the helper must refuse it.
    public static let probeCodeID = "io.github.bentzi259.lucid.probe"
    /// Helper revision reported by its ping (not the app's release version). Bump when the helper's behaviour or XPC protocol changes.
    public static let helperVersion = "0.1.1"
    /// Where the sudo fallback installs the helper binary.
    public static let helperSudoPath = "/Library/PrivilegedHelperTools/io.github.bentzi259.lucid.helper"
    /// The only place the app may run from when it registers the helper, and the only place the helper accepts a client from.
    public static let installedAppPath = "/Applications/\(appName).app"
    /// Code requirement the helper applies to every XPC client (identifier pin; see docs/HELPER.md).
    public static let clientRequirement = "identifier \"\(appBundleID)\""
    /// Path the connecting client's executable must have (second check after the code requirement; both must pass).
    public static let clientExecutablePath = "\(installedAppPath)/Contents/MacOS/\(appName)"
}

/// One reading of one process. Counters are cumulative since the process started;
/// the app computes rates from two readings. A nil field means "could not read",
/// which the UI shows as "unavailable", never as 0.
public struct ProcSample: Codable, Sendable, Equatable {
    public var pid: Int32
    /// ri_phys_footprint: the number Activity Monitor shows as "Memory".
    public var physFootprint: UInt64?
    /// User + system CPU time in nanoseconds (converted from mach ticks).
    public var cpuTimeNs: UInt64?
    /// ri_energy_nj.
    public var energyNJ: UInt64?
    public var diskBytesRead: UInt64?
    public var diskBytesWritten: UInt64?
    public var idleWakeups: UInt64?
    public var interruptWakeups: UInt64?

    public init(pid: Int32) { self.pid = pid }
}

/// What the helper returns for one request.
public struct HelperSnapshot: Codable, Sendable {
    /// mach_absolute_time converted to ns, taken when the helper read the counters.
    public var takenAtNs: UInt64
    /// The uid the helper ran as (0 proves root).
    public var helperUID: UInt32
    public var samples: [ProcSample]

    public init(takenAtNs: UInt64, helperUID: UInt32, samples: [ProcSample]) {
        self.takenAtNs = takenAtNs
        self.helperUID = helperUID
        self.samples = samples
    }
}

/// XPC interface of the root helper. Read-only: no call changes anything on the Mac.
@objc public protocol LucidHelperProtocol {
    /// Returns "uid=<n> pid=<n> version=<s>".
    func ping(withReply reply: @escaping (String) -> Void)
    /// Returns a property-list-encoded HelperSnapshot for every pid, or an error text.
    func sampleAll(withReply reply: @escaping (Data?, String?) -> Void)
}
