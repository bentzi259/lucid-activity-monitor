import AppKit

/// Extra tokens for the inspector, the overview and the diagnosis card (cards, pills, text roles).
/// Content surfaces are flat and quiet; Liquid Glass stays on the window frame (sidebar, toolbar).
@MainActor
public enum PanelTokens {
    nonisolated public static func dyn(dark: UInt32, darkAlpha: CGFloat = 1, light: UInt32, lightAlpha: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return Tokens.rgb(dark).withAlphaComponent(darkAlpha)
            }
            return Tokens.rgb(light).withAlphaComponent(lightAlpha)
        }
    }

    // surfaces
    public static let tile = dyn(dark: 0xFFFFFF, darkAlpha: 0.065, light: 0x000000, lightAlpha: 0.04)
    public static let tileStroke = dyn(dark: 0xFFFFFF, darkAlpha: 0.07, light: 0x000000, lightAlpha: 0.06)
    public static let hairline = dyn(dark: 0xFFFFFF, darkAlpha: 0.10, light: 0x000000, lightAlpha: 0.10)
    public static let track = dyn(dark: 0xFFFFFF, darkAlpha: 0.10, light: 0x000000, lightAlpha: 0.08)
    public static let rowHover = dyn(dark: 0xFFFFFF, darkAlpha: 0.07, light: 0x000000, lightAlpha: 0.05)

    // status colours: text-safe on both appearances
    public static let good = dyn(dark: 0x6FE3A4, light: 0x1B7A47)
    public static let caution = dyn(dark: 0xFFB15E, light: 0x9A5B00)
    public static let bad = dyn(dark: 0xFF8077, light: 0xC0332B)
    public static let info = dyn(dark: 0x5EAEFF, light: 0x1F5FBF)

    // pills
    public static let pillGoodFill = dyn(dark: 0x47D68A, darkAlpha: 0.16, light: 0x1B7A47, lightAlpha: 0.12)
    public static let pillBadFill = dyn(dark: 0xFF5F57, darkAlpha: 0.18, light: 0xC0332B, lightAlpha: 0.11)
    public static let pillCautionFill = dyn(dark: 0xE0AC4C, darkAlpha: 0.18, light: 0x9A5B00, lightAlpha: 0.12)
    public static let pillNeutralFill = dyn(dark: 0xFFFFFF, darkAlpha: 0.10, light: 0x000000, lightAlpha: 0.07)

    // diagnosis card tints (fill, stroke)
    public static let diagCriticalFill = dyn(dark: 0xFF5F57, darkAlpha: 0.10, light: 0xFF3B30, lightAlpha: 0.07)
    public static let diagCriticalStroke = dyn(dark: 0xFF5F57, darkAlpha: 0.30, light: 0xFF3B30, lightAlpha: 0.30)
    public static let diagWarningFill = dyn(dark: 0xFFB15E, darkAlpha: 0.09, light: 0xFF9500, lightAlpha: 0.07)
    public static let diagWarningStroke = dyn(dark: 0xFFB15E, darkAlpha: 0.30, light: 0xFF9500, lightAlpha: 0.32)
    public static let diagInfoFill = dyn(dark: 0x2E93FC, darkAlpha: 0.10, light: 0x2E93FC, lightAlpha: 0.07)
    public static let diagInfoStroke = dyn(dark: 0x2E93FC, darkAlpha: 0.30, light: 0x2E93FC, lightAlpha: 0.30)

    // type
    public static let titleFont = NSFont.systemFont(ofSize: 16, weight: .semibold)
    public static let cardTitleFont = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
    public static let sectionFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
    public static let bodyFont = NSFont.systemFont(ofSize: 12.5)
    public static let bodySemibold = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
    public static let captionFont = NSFont.systemFont(ofSize: 11)
    public static let tileValueFont = NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
    public static let bigValueFont = NSFont.monospacedDigitSystemFont(ofSize: 22, weight: .semibold)
    public static let monoSmall = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)

    // spacing
    public static let pad: CGFloat = 14
    public static let radius: CGFloat = 10
}
