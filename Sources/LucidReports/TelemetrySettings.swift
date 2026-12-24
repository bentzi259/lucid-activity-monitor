import Foundation

/// The two switches and the install id, all in UserDefaults (domain io.github.bentzi259.lucid). Settings > Privacy reads and writes these.
/// Usage statistics: `usageEnabled`. Problem reports (also the anonymous error counts): `problemReportsEnabled`. Both start undecided
/// and are answered together by the first-launch question.
public struct TelemetrySettings: @unchecked Sendable {
    public static let usageKey = "UsageStatsEnabled"
    public static let installIDKey = "UsageStatsInstallID"
    /// Posted (object nil) whenever a switch or the install id changes.
    public static let didChange = Notification.Name("LucidTelemetrySettingsDidChange")

    public let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// The instance the app uses (the app replaces it at launch when test runs must keep their own choice).
    nonisolated(unsafe) public static var current = TelemetrySettings()

    public var usageConsent: ReportConsent {
        get { defaults.object(forKey: Self.usageKey) == nil ? .undecided : (defaults.bool(forKey: Self.usageKey) ? .on : .off) }
        nonmutating set {
            switch newValue { case .undecided: defaults.removeObject(forKey: Self.usageKey); case .on: defaults.set(true, forKey: Self.usageKey); case .off: defaults.set(false, forKey: Self.usageKey) }
            NotificationCenter.default.post(name: Self.didChange, object: nil)
        }
    }
    /// Switch "Usage statistics". Reading: true only after an explicit yes. Writing also records the answer.
    public var usageEnabled: Bool {
        get { usageConsent == .on }
        nonmutating set { usageConsent = newValue ? .on : .off }
    }
    public static var usageEnabled: Bool {
        get { current.usageEnabled }
        set { current.usageEnabled = newValue }
    }

    /// Switch "Problem reports" (the existing ReportsEnabled answer).
    public var problemReportsEnabled: Bool {
        get { ReportsSettings(defaults: defaults).consent == .on }
        nonmutating set { ReportsSettings(defaults: defaults).consent = newValue ? .on : .off; NotificationCenter.default.post(name: Self.didChange, object: nil) }
    }
    public static var problemReportsEnabled: Bool {
        get { current.problemReportsEnabled }
        set { current.problemReportsEnabled = newValue }
    }

    /// True until both questions have an answer: the first-launch box is shown while this is true.
    public var needsAnswer: Bool { usageConsent == .undecided || ReportsSettings(defaults: defaults).consent == .undecided }

    /// The one answer of the first-launch box: sets whichever switch is still undecided (an earlier answer is kept).
    public func answerFirstLaunch(share: Bool) {
        if usageConsent == .undecided { usageEnabled = share }
        if ReportsSettings(defaults: defaults).consent == .undecided { problemReportsEnabled = share }
    }

    /// A random id made once on this Mac and kept (it does not rotate). Never derived from the Mac, the user or the Apple ID. Lower-case UUID.
    public func installID() -> String {
        if let s = defaults.string(forKey: Self.installIDKey), UUID(uuidString: s) != nil { return s }
        let s = UUID().uuidString.lowercased()
        defaults.set(s, forKey: Self.installIDKey)
        return s
    }
    /// Settings > Privacy "Reset install ID": a new random id from now on. The old one cannot be linked to the new one.
    @discardableResult
    public func resetInstallID() -> String {
        defaults.removeObject(forKey: Self.installIDKey)
        let s = installID()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
        return s
    }
}
