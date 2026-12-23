import AppKit

/// Tokens of the table pages (Apps, Processes, the resource lists): the Overview's graphite-to-indigo field, glass header,
/// rows, micro-bars. Every colour is dynamic (dark and light), resolved when drawn.
@MainActor
public enum ListTokens {
    private static func dyn(dark: UInt32, darkA: CGFloat = 1, light: UInt32, lightA: CGFloat = 1) -> NSColor {
        PanelTokens.dyn(dark: dark, darkAlpha: darkA, light: light, lightAlpha: lightA)
    }

    // backdrop: three stops of the base gradient and three soft glows
    public static let baseStops: [NSColor] = [
        dyn(dark: 0x0A0B10, light: 0xF5F6FB), dyn(dark: 0x12112A, light: 0xECEEF8), dyn(dark: 0x191640, light: 0xE3E3F6),
    ]
    public static let glowBlue = dyn(dark: 0x4B5CFF, darkA: 0.50, light: 0x4B5CFF, lightA: 0.13)
    public static let glowMagenta = dyn(dark: 0xC2418F, darkA: 0.36, light: 0xC2418F, lightA: 0.10)
    public static let glowTeal = dyn(dark: 0x2A9DB8, darkA: 0.16, light: 0x2A9DB8, lightA: 0.08)

    // header strip (glass) and column header
    public static let glassFill = dyn(dark: 0xFFFFFF, darkA: 0.07, light: 0xFFFFFF, lightA: 0.62)
    public static let glassStroke = dyn(dark: 0xFFFFFF, darkA: 0.14, light: 0x000000, lightA: 0.08)
    public static let columnHeaderFill = dyn(dark: 0x0B0B18, darkA: 0.55, light: 0xF3F4FB, lightA: 0.72)
    public static let hairline = dyn(dark: 0xFFFFFF, darkA: 0.09, light: 0x000000, lightA: 0.09)

    // text
    public static let hudText = dyn(dark: 0xFFFFFF, darkA: 0.55, light: 0x000000, lightA: 0.55)
    public static let headerText = dyn(dark: 0xFFFFFF, darkA: 0.50, light: 0x000000, lightA: 0.52)
    public static let headerTextSorted = dyn(dark: 0xFFFFFF, darkA: 0.95, light: 0x000000, lightA: 0.90)

    // rows
    public static let rowHover = PanelTokens.rowHover
    public static let groupFill = dyn(dark: 0xFFFFFF, darkA: 0.04, light: 0x000000, lightA: 0.035)
    public static let sortedColumn = dyn(dark: 0xFFFFFF, darkA: 0.032, light: 0x000000, lightA: 0.03)
    public static let rowSeparator = dyn(dark: 0xFFFFFF, darkA: 0.045, light: 0x000000, lightA: 0.05)
    public static var selectionFill: NSColor { NSColor.controlAccentColor.withAlphaComponent(0.30) }
    public static var selectionFillInactive: NSColor { NSColor.controlAccentColor.withAlphaComponent(0.14) }
    public static var selectionStroke: NSColor { NSColor.controlAccentColor.withAlphaComponent(0.55) }

    public static let barTrack = dyn(dark: 0xFFFFFF, darkA: 0.07, light: 0x000000, lightA: 0.07)

    // micro-bars: the category colour, with an amber tint when the row is a real heavy consumer
    public static let heat = PanelTokens.caution
    public static let heatHot = PanelTokens.bad

    // type
    public static let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    public static let monoStrong = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
    public static let hudFont = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)
    public static let headerFont = NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold)
    public static let hudTracking: CGFloat = 1.3
    public static let columnHeaderHeight: CGFloat = 28
}
