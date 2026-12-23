import SwiftUI

/// Text colours of the Overview pictures' glass overlays (always on a dark card, in both appearances). Defined once so the three pictures
/// agree. `faint` is the dimmest tone allowed for text: at least 4.5:1 (WCAG AA for small text) on the flat card of each picture;
/// anything dimmer is for marks that carry no information.
public enum PictureInk {
    public static let ink = Color(white: 0.96)
    public static let dim = Color(white: 1, opacity: 0.62)
    public static let faint = Color(white: 1, opacity: 0.55)
    /// Holographic vitals tints its text blue; same contrast rule on its (bluer, lighter) card.
    public static let vitalsInk = Color(red: 0.92, green: 0.95, blue: 1.0)
    public static let vitalsDim = Color(red: 0.62, green: 0.70, blue: 0.83)
    public static let vitalsFaint = Color(red: 0.55, green: 0.63, blue: 0.76)
}
