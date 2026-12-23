import SwiftUI

/// The six sizes of the app. Monospace is for numbers and HUD labels only.
public enum TypeScale {
    public static let heroSize: CGFloat = 64
    public static let titleSize: CGFloat = 20
    public static let bodySize: CGFloat = 13
    public static let calloutSize: CGFloat = 12
    public static let captionSize: CGFloat = 11
    public static let labelSize: CGFloat = 10.5

    public static let hero = Font.system(size: heroSize, weight: .light).monospacedDigit()
    public static let title = Font.system(size: titleSize, weight: .medium)
    public static let body = Font.system(size: bodySize)
    public static let callout = Font.system(size: calloutSize)
    public static let caption = Font.system(size: captionSize)
    /// HUD labels and captions of numbers: mono, tracked at the call site.
    public static let label = Font.system(size: labelSize, weight: .medium, design: .monospaced)
    public static let number = Font.system(size: calloutSize, weight: .medium, design: .monospaced)
}
