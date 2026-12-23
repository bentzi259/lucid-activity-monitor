import AppKit
import LucidCosmos
import LucidPanels

/// View > Overview Picture: the big picture on the Overview page. Stored in UserDefaults "overviewPicture".
/// More pictures ("Glass instruments", "Holographic vitals") are added later as new cases: each case needs only a title,
/// the raw value that is stored, and a view in OverviewViews (an unknown stored value falls back to the default).
enum OverviewPicture: String, CaseIterable {
    case neuralCosmos = "neuralCosmos"
    case processCloud = "processCloud"
    case glassInstruments = "glassInstruments"
    case holographicVitals = "holographicVitals"

    static let key = "overviewPicture"
    static let didChange = Notification.Name("LucidOverviewPictureDidChange")
    static let `default`: OverviewPicture = .neuralCosmos

    var title: String {
        switch self {
        case .neuralCosmos: return "Neural cosmos"
        case .processCloud: return "Process cloud"
        case .glassInstruments: return "Glass instruments"
        case .holographicVitals: return "Holographic vitals"
        }
    }

    /// Stored raw value to picture; anything unknown (or missing) is the default.
    static func resolve(_ raw: String?) -> OverviewPicture { raw.flatMap(OverviewPicture.init(rawValue:)) ?? .default }

    static var current: OverviewPicture {
        get { resolve(UserDefaults.standard.string(forKey: key)) }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }
}

extension MotionSetting {
    var cosmos: CosmosMotion { CosmosMotion(rawValue: rawValue) ?? .calm }
}
