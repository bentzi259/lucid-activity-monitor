import Foundation
import ServiceManagement
import LucidShared

/// "Open Lucid at login": SMAppService.mainApp behind a small seam, so tests and diagnostics runs never touch the real login item.
protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

struct SystemLoginItem: LoginItemService {
    var status: SMAppService.Status { SMAppService.mainApp.status }
    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
}

/// Used in diagnostics and test runs: always off, never registers anything.
struct InertLoginItem: LoginItemService {
    var status: SMAppService.Status { .notRegistered }
    func register() throws {}
    func unregister() throws {}
}

enum LoginItem {
    static func makeDefault() -> LoginItemService { Diagnostics.enabled ? InertLoginItem() : SystemLoginItem() }

    /// What the checkbox shows for a status: on when registered (even while macOS still wants approval).
    static func isOn(_ s: SMAppService.Status) -> Bool { s == .enabled || s == .requiresApproval }

    static func note(_ s: SMAppService.Status, failed: Bool = false) -> String? {
        if failed { return "Could not change this. Try again in System Settings." }
        switch s {
        case .requiresApproval: return "Waiting for your approval in Login Items."
        case .notFound: return "Not available from this copy. Move Lucid to Applications."
        default: return nil
        }
    }
}
