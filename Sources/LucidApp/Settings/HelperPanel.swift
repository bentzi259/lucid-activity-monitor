import AppKit
import LucidCore
import LucidHelperKit

/// What the Helper tab says for one helper state. Pure, so tests can check every case.
struct HelperPanelState: Equatable {
    enum Action: Equatable { case enable, openLoginItems }
    var status: String
    var detail: String?
    var action: Action?
    var dot: NSColor

    static func make(_ h: HelperHealth, runsFromApplications: Bool, translocated: Bool) -> HelperPanelState {
        switch h {
        case .running(let v): return .init(status: "Running (\(v))", detail: nil, action: nil, dot: .systemGreen)
        case .needsApproval:
            return .init(status: "Needs approval", detail: "Switch Lucid on in Login Items. Until then, system processes show no numbers.", action: .openLoginItems, dot: .systemOrange)
        case .enabledNotAnswering:
            return .init(status: "Not answering", detail: "Turn it off and on again in Login Items.", action: .openLoginItems, dot: .systemOrange)
        case .notRegistered:
            if runsFromApplications { return .init(status: "Off", detail: nil, action: .enable, dot: .tertiaryLabelColor) }
            return .init(status: "Off", detail: translocated
                         ? "macOS opened a temporary copy of Lucid. Quit Lucid and open it again from Applications."
                         : "To use the helper, move Lucid to /Applications.", action: nil, dot: .tertiaryLabelColor)
        case .unknown: return .init(status: "Checking\u{2026}", detail: nil, action: nil, dot: .tertiaryLabelColor)
        }
    }
}
