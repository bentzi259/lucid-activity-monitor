import AppKit
import SwiftUI

/// The shared dynamic palette for the glass pages (Overview, Battery, Inspector, cloud). Every colour is an
/// NSColor(name:dynamicProvider:), so it follows the appearance of the view it is drawn in. SwiftUI: `Color.ink(a)`,
/// `Palette.color(_:)`; Core Animation layers: `NSColor.resolved(in: view)` and re-resolve in viewDidChangeEffectiveAppearance.
///
/// "Ink" is the text/line colour: white on the dark page, deep indigo on the light page. An alpha written for dark
/// (0.55 = secondary text) is mapped to a stronger light alpha so that text keeps WCAG AA contrast on the light cards.
@MainActor
public enum Palette {
    nonisolated public static let lightInk: UInt32 = 0x14163A

    nonisolated public static func isDark(_ a: NSAppearance) -> Bool { a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

    /// Dark alpha -> light alpha (piecewise linear, monotonic). Fills stay subtle; text alphas (>= 0.3) become >= 0.6.
    nonisolated public static func lightAlpha(forDark a: Double) -> Double {
        let pts: [(Double, Double)] = [(0, 0), (0.2, 0.15), (0.3, 0.62), (0.55, 0.74), (0.92, 0.95), (1, 1)]
        let x = min(max(a, 0), 1)
        for i in 1..<pts.count where x <= pts[i].0 {
            let (x0, y0) = pts[i - 1], (x1, y1) = pts[i]
            return y0 + (y1 - y0) * (x - x0) / (x1 - x0)
        }
        return 1
    }

    private static var inkCache: [Int: NSColor] = [:]
    /// White at `a` on dark, indigo ink at the mapped alpha on light.
    public static func ink(_ a: Double = 1) -> NSColor {
        let k = Int((a * 1000).rounded())
        if let c = inkCache[k] { return c }
        let c = NSColor(name: nil) { ap in
            // Increase Contrast: text alphas (>= 0.3) are lifted to at least 0.78 (fills stay as they are).
            let b = a >= 0.3 && NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? max(a, 0.78) : a
            return isDark(ap) ? NSColor(white: 1, alpha: b) : Tokens.rgb(lightInk).withAlphaComponent(lightAlpha(forDark: b))
        }
        inkCache[k] = c
        return c
    }
    public static let text = ink(0.92)       // primary text
    public static let dim = ink(0.55)        // secondary text
    public static let faint = dim            // tertiary text, hints, times: the same tone as dim (0.55 is the lowest that keeps 4.5:1 on the dark card)

    public static func color(_ c: NSColor) -> Color { Color(nsColor: c) }

    // Card surfaces (the solid look is used for Reduce Transparency).
    public static let cardSolid = Tokens.dynamic(dark: 0x1D1C3E, light: 0xFBFAFF)
    public static let cardStroke = NSColor(name: nil) { ap in isDark(ap) ? NSColor(white: 1, alpha: 0.14) : Tokens.rgb(lightInk).withAlphaComponent(0.10) }
    public static let cardStrokeStrong = NSColor(name: nil) { ap in isDark(ap) ? NSColor(white: 1, alpha: 0.55) : Tokens.rgb(lightInk).withAlphaComponent(0.55) }
    public static let cardShadow = NSColor(name: nil) { ap in isDark(ap) ? NSColor.clear : Tokens.rgb(0x2B2A78).withAlphaComponent(0.12) }

    // Accents that read on both pages (HUD violet / cyan used by the inspector and the cloud).
    public static let violet = Tokens.dynamic(dark: 0x9E8CFF, light: 0x5A43D6)
    public static let cyan = Tokens.dynamic(dark: 0x5CDCF2, light: 0x0A7C99)
    public static let amber = Tokens.dynamic(dark: 0xFFB15E, light: 0x9A5B00)

    // MARK: contrast (WCAG 2.x), used by the tests and by anyone who wants to check a pair

    nonisolated public static func luminance(_ c: NSColor) -> Double {
        let s = c.usingColorSpace(.sRGB) ?? c
        func f(_ v: CGFloat) -> Double { let x = Double(v); return x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * f(s.redComponent) + 0.7152 * f(s.greenComponent) + 0.0722 * f(s.blueComponent)
    }
    /// `fg` (with its alpha) composited over opaque `bg`, resolved in `appearance`, vs `bg`.
    public static func contrast(_ fg: NSColor, over bg: NSColor, in appearance: NSAppearance) -> Double {
        var out = 1.0
        appearance.performAsCurrentDrawingAppearance {
            let b = (bg.usingColorSpace(.sRGB) ?? bg)
            let f = (fg.usingColorSpace(.sRGB) ?? fg)
            let a = f.alphaComponent
            let m = NSColor(srgbRed: f.redComponent * a + b.redComponent * (1 - a), green: f.greenComponent * a + b.greenComponent * (1 - a),
                            blue: f.blueComponent * a + b.blueComponent * (1 - a), alpha: 1)
            let l1 = luminance(m), l2 = luminance(b)
            out = (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
        }
        return out
    }

    // MARK: page backdrop (pre-rendered once per scheme: one bitmap, no per-frame work)

    private static var backdrops: [Bool: CGImage] = [:]
    public static func pageBackdrop(dark: Bool) -> CGImage? {
        if let c = backdrops[dark] { return c }
        let w = 1600, h = 1000
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        func col(_ v: UInt32, _ a: CGFloat = 1) -> CGColor {
            CGColor(colorSpace: cs, components: [CGFloat((v >> 16) & 255) / 255, CGFloat((v >> 8) & 255) / 255, CGFloat(v & 255) / 255, a])!
        }
        let stops: [UInt32] = dark ? [0x0A0B10, 0x12112A, 0x191640] : [0xFAF8FF, 0xEFECFC, 0xE2E0FA]
        let base = CGGradient(colorsSpace: cs, colors: stops.map { col($0) } as CFArray, locations: [0, 0.55, 1])!
        ctx.drawLinearGradient(base, start: CGPoint(x: 0, y: CGFloat(h)), end: CGPoint(x: CGFloat(w), y: 0), options: [])
        func glow(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ c: UInt32, _ a: CGFloat) {
            let g = CGGradient(colorsSpace: cs, colors: [col(c, a), col(c, a * 0.45), col(c, 0)] as CFArray, locations: [0, 0.45, 1])!
            ctx.drawRadialGradient(g, startCenter: CGPoint(x: x, y: y), startRadius: 0, endCenter: CGPoint(x: x, y: y), endRadius: r, options: [])
        }
        if dark {
            glow(0.22 * CGFloat(w), 0.74 * CGFloat(h), 620, 0x4B5CFF, 0.62)
            glow(0.82 * CGFloat(w), 0.22 * CGFloat(h), 560, 0xC2418F, 0.46)
            glow(0.55 * CGFloat(w), 0.50 * CGFloat(h), 380, 0x2A9DB8, 0.22)
        } else {
            glow(0.20 * CGFloat(w), 0.76 * CGFloat(h), 640, 0x7C86FF, 0.34)
            glow(0.84 * CGFloat(w), 0.20 * CGFloat(h), 580, 0xFF8FC8, 0.26)
            glow(0.55 * CGFloat(w), 0.48 * CGFloat(h), 420, 0x6FD3E8, 0.16)
        }
        let img = ctx.makeImage()
        backdrops[dark] = img
        return img
    }
}

extension NSColor {
    /// This colour as a CGColor for a layer, resolved for the view's current appearance (layers do not follow
    /// appearance changes by themselves: call again from viewDidChangeEffectiveAppearance).
    @MainActor public func resolvedCG(in view: NSView) -> CGColor {
        var out = cgColor
        view.effectiveAppearance.performAsCurrentDrawingAppearance { out = self.cgColor }
        return out
    }
    /// A static copy of this colour for the view's current appearance (for attributed strings drawn into layers).
    @MainActor public func resolved(in view: NSView) -> NSColor {
        NSColor(cgColor: resolvedCG(in: view)) ?? self
    }
}

extension ShapeStyle where Self == Color {
    /// Ink at a dark-page alpha (white on dark, deep indigo on light). See `Palette.ink`.
    @MainActor public static func ink(_ a: Double) -> Color { Color(nsColor: Palette.ink(a)) }
}
extension Color {
    @MainActor public static func ink(_ a: Double) -> Color { Color(nsColor: Palette.ink(a)) }
}
