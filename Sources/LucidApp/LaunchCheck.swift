import AppKit
import LucidCore

/// First-launch notice for a Mac where the sensors cannot work. The app is Apple silicon only (arm64, LSArchitecturePriority in Info.plist):
/// an Intel Mac never gets as far as running this, macOS itself refuses to open it. A virtual machine or a Mac that reports no
/// SMC, no temperature sensors and no energy channels does run it, and shows a page of empty values; this says why, once.
enum LaunchCheck {
    static let shownKey = "LucidNoSensorsNoticeShown"

    /// The message to show, nil when the sensors are there (or when this is not Apple silicon, where nothing can be said at all).
    static func message(for c: Capabilities, appleSilicon: Bool = Self.isAppleSilicon) -> String? {
        guard appleSilicon else { return "Lucid needs a Mac with Apple silicon." }
        let none = !c.smcAvailable && c.dieTemperatureSensors.isEmpty && c.powerChannelsUsed.isEmpty
        guard none else { return nil }
        return "This Mac does not report temperatures, fan speeds or chip power (a virtual machine looks like this). Process, memory, disk and network numbers work; power, temperature and fan values will show as unavailable."
    }

    static var isAppleSilicon: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    /// Shows the notice once, as a sheet on `window` (never blocks start-up).
    @MainActor static func showIfNeeded(on window: NSWindow, defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: shownKey), let text = message(for: Capabilities.current()) else { return }
        defaults.set(true, forKey: shownKey)
        let a = NSAlert()
        a.messageText = "Some readings are not available on this Mac"
        a.informativeText = text
        a.addButton(withTitle: "OK")
        a.beginSheetModal(for: window)
    }
}
