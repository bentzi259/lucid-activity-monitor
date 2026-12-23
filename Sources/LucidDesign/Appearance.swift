import AppKit

/// View > Appearance: System (default), Dark, Light. Stored in UserDefaults "appearance". One place applies it:
/// `NSApp.appearance` (nil = follow the system), which every window and every hosted SwiftUI view inherits, live.
public enum AppearanceSetting: String, CaseIterable, Sendable {
    case system, dark, light
    public static let key = "appearance"
    public static let didChange = Notification.Name("LucidAppearanceDidChange")

    public var title: String { rawValue.capitalized }

    /// The appearance to force, or nil to follow the system.
    public var appearanceName: NSAppearance.Name? {
        switch self { case .system: nil; case .dark: .darkAqua; case .light: .aqua }
    }

    /// Pure resolution. The environment value (test hook LUCID_APPEARANCE) wins over the stored choice; anything
    /// unknown falls back to System.
    public static func resolve(stored: String?, env: String? = nil) -> AppearanceSetting {
        if let e = env, let s = AppearanceSetting(rawValue: e) { return s }
        if let s = stored, let v = AppearanceSetting(rawValue: s) { return v }
        return .system
    }

    @MainActor public static var current: AppearanceSetting {
        get { resolve(stored: UserDefaults.standard.string(forKey: key), env: ProcessInfo.processInfo.environment["LUCID_APPEARANCE"]) }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
            apply()
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    /// The single place that sets the app-wide appearance.
    @MainActor public static func apply() {
        NSApp.appearance = current.appearanceName.flatMap { NSAppearance(named: $0) }
    }
}

/// How much the app may move. The user's choice (View > Motion) and the system Reduce Motion switch combine here.
public enum MotionLevel: String, CaseIterable, Sendable {
    case full, calm, still
    public var title: String { rawValue.capitalized }

    /// Reduce Motion on means Still, whatever was chosen.
    public func effective(reduceMotion: Bool) -> MotionLevel { reduceMotion ? .still : self }
}
