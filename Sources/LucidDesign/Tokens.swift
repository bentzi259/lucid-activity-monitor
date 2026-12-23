import AppKit

/// Design tokens: dynamic colours for light and dark.
@MainActor
public enum Tokens {
    nonisolated public static func dynamic(dark: UInt32, light: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? rgb(dark) : rgb(light)
        }
    }
    nonisolated public static func rgb(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    public static let cpu = dynamic(dark: 0x2E93FC, light: 0x2E52B7)
    public static let memory = dynamic(dark: 0xEE339F, light: 0xB02A9C)
    public static let energy = dynamic(dark: 0xE0AC4C, light: 0x8A5A00)
    public static let gpu = dynamic(dark: 0x47F499, light: 0x1F7A4D)
    public static let disk = dynamic(dark: 0xDB7F54, light: 0xC4411F)
    public static let network = dynamic(dark: 0x03C2E4, light: 0x007F8F)

    // Memory strip segments: one colour family. Green is the GPU token, so nothing here is green.
    // app = memory token, wired darker, compressed lighter, cached neutral grey.
    public static let wired = dynamic(dark: 0xA3236F, light: 0x7A1E6E)
    public static let compressed = dynamic(dark: 0xF6A3D2, light: 0xD98BCB)
    public static let cached = dynamic(dark: 0x8A8F98, light: 0xA2A7B1)

    public static let font = NSFont.systemFont(ofSize: 13)
    public static let fontMedium = NSFont.systemFont(ofSize: 13, weight: .medium)
    public static let fontNumber = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    public static let fontNumberMedium = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
    public static let fontSmall = NSFont.systemFont(ofSize: 11)
    public static let rowHeight: CGFloat = 38
}
