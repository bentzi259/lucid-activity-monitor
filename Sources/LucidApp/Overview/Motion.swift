import AppKit
import LucidDesign
import LucidPanels

/// View > Motion and Settings > Motion. Full (default) = ambient motion allowed; Calm = animate only on a new sample or a user action;
/// Still = no animation. Stored in UserDefaults "motion". The system switch Accessibility > Display > Reduce Motion
/// overrides the choice: while it is on, the effective motion is Still (`effective`), whatever is chosen here.
enum MotionSetting: String, CaseIterable {
    case full, calm, still
    static let key = "motion"
    static let didChange = Notification.Name("LucidMotionDidChange")

    var title: String { rawValue.capitalized }
    var level: MotionLevel { MotionLevel(rawValue: rawValue) ?? .calm }
    var cloud: CloudMotion { CloudMotion(rawValue: rawValue) ?? .calm }

    /// The user's choice (what the menu shows).
    static var current: MotionSetting {
        get { UserDefaults.standard.string(forKey: key).flatMap(MotionSetting.init(rawValue:)) ?? .full }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// What the app actually does: the choice, or Still when Reduce Motion is on. Every consumer reads this.
    static var effective: MotionSetting {
        let m = MotionSetting(rawValue: current.level.effective(reduceMotion: reduceMotion).rawValue) ?? .still
        return m == .full && PowerPolicy.isConstrained ? .calm : m   // battery, Low Power, thermal serious: Full becomes Calm
    }

    /// Re-posts `didChange` when the system accessibility options change (Reduce Motion), so pages re-evaluate.
    @MainActor private static var watching = false
    @MainActor static func watchSystemOptions() {
        guard !watching else { return }
        watching = true
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { _ in
            NotificationCenter.default.post(name: didChange, object: nil)
        }
        for n in PowerPolicy.changeNotifications {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in
                NotificationCenter.default.post(name: didChange, object: nil)
            }
        }
    }
}
