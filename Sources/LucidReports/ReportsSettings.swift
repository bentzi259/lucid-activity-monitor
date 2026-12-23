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
    public static let defaultRelay = placeholderRelay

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
        if let s = defaults.string(forKey: Self.relayURLKey), let u = URL(string: s), u.scheme == "https", u.host != nil { return s }
        return Self.defaultRelay
    }
    public var isPlaceholderRelay: Bool { URL(string: relayBase)?.host == URL(string: Self.placeholderRelay)?.host }
    public var endpoint: URL? { URL(string: relayBase.hasSuffix("/") ? String(relayBase.dropLast()) : relayBase)?.appendingPathComponent("v1/report") }

    public var lastScan: Date? {
        get { (defaults.object(forKey: Self.lastScanKey) as? Double).map { Date(timeIntervalSince1970: $0) } }
        nonmutating set { defaults.set(newValue?.timeIntervalSince1970, forKey: Self.lastScanKey) }
    }

    /// Where reports may be sent from: a release build, not diagnostics, running from /Applications.
    public static func isSendingBuild(diagnostics: Bool = Diagnostics.enabled, debugBuild: Bool = Diagnostics.isDebugBuild,
                                      bundlePath: String = Bundle.main.bundlePath) -> Bool {
        !diagnostics && !debugBuild && bundlePath == LucidIDs.installedAppPath
    }
}
