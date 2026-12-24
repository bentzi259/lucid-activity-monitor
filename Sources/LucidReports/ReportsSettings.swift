import Foundation
import LucidShared

/// The user's choice. Stored as one Bool under `ReportsEnabled`; no value at all means "not asked yet".
public enum ReportConsent: Equatable, Sendable { case undecided, on, off }

/// Everything about reports that lives in UserDefaults (domain io.github.bentzi259.lucid), see docs/PRIVACY.md.
public struct ReportsSettings: @unchecked Sendable {
    public static let enabledKey = "ReportsEnabled"
    public static let relayURLKey = "ReportsRelayURL"
    public static let installIDKey = "ReportsInstallID"
    public static let lastScanKey = "ReportsLastCrashScan"

    /// Where Lucid's relay will live. A clearly marked placeholder until the maintainer deploys it: while it is the placeholder, nothing is ever sent.
    public static let placeholderRelay = "https://lucid-relay.example.workers.dev"
    public static let defaultRelay = "https://lucid-relay.bentzi259.workers.dev"

    public let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var consent: ReportConsent {
        get { defaults.object(forKey: Self.enabledKey) == nil ? .undecided : (defaults.bool(forKey: Self.enabledKey) ? .on : .off) }
        nonmutating set { switch newValue { case .undecided: defaults.removeObject(forKey: Self.enabledKey); case .on: defaults.set(true, forKey: Self.enabledKey); case .off: defaults.set(false, forKey: Self.enabledKey) } }
    }

    /// Random id made once, never derived from the Mac, the user or the Apple ID. Lower-case UUID.
    public func installID() -> String {
        if let s = defaults.string(forKey: Self.installIDKey), UUID(uuidString: s) != nil { return s }
        let s = UUID().uuidString.lowercased()
        defaults.set(s, forKey: Self.installIDKey)
        return s
    }

    /// The relay base URL: the `ReportsRelayURL` default if it is an https URL, else the built-in one.
    public var relayBase: String {
        if let local = Self.localRelayOverride() { return local }
        if let s = defaults.string(forKey: Self.relayURLKey), let u = URL(string: s), u.scheme == "https", u.host != nil { return s }
        return Self.defaultRelay
    }
    /// Test-only: `LUCID_RELAY_LOCAL=http://127.0.0.1:<port>` points sending at a relay on this Mac. Honoured ONLY when diagnostics are on and the URL
    /// is plain http to 127.0.0.1 or localhost (no credentials, path or query); anything else is ignored. ATS does not apply to IP addresses
    /// or unqualified host names, so no Info.plist exception is needed and https is still required for every other host.
    public static func localRelayOverride(env: [String: String] = ProcessInfo.processInfo.environment, diagnostics: Bool = Diagnostics.enabled) -> String? {
        guard diagnostics, let s = env["LUCID_RELAY_LOCAL"], let u = URL(string: s), u.scheme == "http",
              let host = u.host, host == "127.0.0.1" || host == "localhost", u.user == nil, u.password == nil,
              u.query == nil, u.fragment == nil, u.path.isEmpty || u.path == "/" else { return nil }
        return "http://\(host)" + (u.port.map { ":\($0)" } ?? "")
    }

    public var isPlaceholderRelay: Bool { URL(string: relayBase)?.host == URL(string: Self.placeholderRelay)?.host }
    public var endpoint: URL? { URL(string: relayBase.hasSuffix("/") ? String(relayBase.dropLast()) : relayBase)?.appendingPathComponent("v1/report") }

    public var lastScan: Date? {
        get { (defaults.object(forKey: Self.lastScanKey) as? Double).map { Date(timeIntervalSince1970: $0) } }
        nonmutating set { defaults.set(newValue?.timeIntervalSince1970, forKey: Self.lastScanKey) }
    }

    /// Where reports may be sent from: a release build, not diagnostics, running from /Applications.
    public static func isSendingBuild(diagnostics: Bool = Diagnostics.enabled, debugBuild: Bool = Diagnostics.isDebugBuild,
                                      bundlePath: String = Bundle.main.bundlePath,
                                      env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        if localRelayOverride(env: env, diagnostics: diagnostics || debugBuild) != nil { return true }   // a test run talking to a relay on this Mac
        return !diagnostics && !debugBuild && bundlePath == LucidIDs.installedAppPath
    }
}
