import AppKit

/// Pre-rendered sprites, built once and shared by every layer of every cloud (no per-frame drawing).
@MainActor
enum CloudSprites {
    /// Node colours per cluster. Dark: luminous on the space backdrop. Light: deeper, saturated (3:1 or better on the daylight backdrop).
    static let paletteDark: [NSColor] = [0x4FD6FF, 0x8B7CFF, 0x5B8CFF, 0x7A6BFF, 0x4FE0C8, 0xC07CFF, 0x7CC4FF, 0xA99CFF].map { color($0) }
    static let paletteLight: [NSColor] = [0x0E86C8, 0x5B45E0, 0x2F5FE0, 0x5440E8, 0x0E9C84, 0x9B3FE0, 0x2A8AD6, 0x7A62E0].map { color($0) }
    static func palette(_ light: Bool) -> [NSColor] { light ? paletteLight : paletteDark }
    static func amber(_ light: Bool) -> NSColor { color(light ? 0xC46F00 : 0xFFB020) }
    static func green(_ light: Bool) -> NSColor { color(light ? 0x0F8F5F : 0x45E0A0) }
    static func red(_ light: Bool) -> NSColor { color(light ? 0xD02B47 : 0xFF5A6E) }
    static func cyan(_ light: Bool) -> NSColor { color(light ? 0x0A7FB0 : 0x4FD6FF) }
    static func color(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    private static var cache: [String: CGImage] = [:]

    /// Soft glow with a hot centre, tinted.
    static func glow(_ idx: Int, light: Bool) -> CGImage { sprite("g\(idx)", tint: palette(light)[idx], kind: .glow, light: light) }
    static func glowAmber(light: Bool) -> CGImage { sprite("ga", tint: amber(light), kind: .glow, light: light) }
    static func nebula(_ idx: Int, light: Bool) -> CGImage { sprite("n\(idx)", tint: palette(light)[idx], kind: .nebula, light: light) }
    /// The node centre: white-hot on dark, a deep indigo dot on light.
    static func core(light: Bool) -> CGImage { sprite("c", tint: light ? color(0x1F1C6B) : .white, kind: .core, light: light) }
    static func dotCyan(light: Bool) -> CGImage { sprite("dc", tint: cyan(light), kind: .glow, light: light) }
    static func dotAmber(light: Bool) -> CGImage { glowAmber(light: light) }

    enum Kind { case glow, nebula, core }

    private static func sprite(_ key: String, tint: NSColor, kind: Kind, light: Bool) -> CGImage {
        let key = light ? key + "L" : key
        if let c = cache[key] { return c }
        let px = kind == .nebula ? 256 : 192
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let t = tint.usingColorSpace(.sRGB) ?? tint
        // Dark: the centre mixes toward white. Light: it stays saturated and the halo is fainter.
        func mix(_ w: CGFloat, _ a: CGFloat) -> [CGFloat] {
            if light { return [t.redComponent * (1 - 0.25 * w), t.greenComponent * (1 - 0.25 * w), t.blueComponent * (1 - 0.25 * w), a] }
            return [t.redComponent + (1 - t.redComponent) * w, t.greenComponent + (1 - t.greenComponent) * w, t.blueComponent + (1 - t.blueComponent) * w, a]
        }
        let stops: [(CGFloat, [CGFloat])]
        switch kind {
        case .glow where light: stops = [(0, mix(0.8, 1)), (0.14, mix(0.4, 0.95)), (0.3, mix(0, 0.50)), (0.6, mix(0, 0.14)), (1, mix(0, 0))]
        case .nebula where light: stops = [(0, mix(0, 0.38)), (0.35, mix(0, 0.17)), (0.7, mix(0, 0.04)), (1, mix(0, 0))]
        case .glow: stops = [(0, mix(0.7, 1)), (0.1, mix(0.4, 0.9)), (0.3, mix(0, 0.36)), (0.6, mix(0, 0.09)), (1, mix(0, 0))]
        case .nebula: stops = [(0, mix(0.1, 0.55)), (0.35, mix(0, 0.22)), (0.7, mix(0, 0.06)), (1, mix(0, 0))]
        case .core: stops = [(0, mix(0, 1)), (0.4, mix(0, 0.9)), (0.7, mix(0, 0.25)), (1, mix(0, 0))]
        }
        var comps: [CGFloat] = []
        for s in stops { comps += s.1 }
        let g = CGGradient(colorSpace: cs, colorComponents: comps, locations: stops.map(\.0), count: stops.count)!
        let c = CGPoint(x: CGFloat(px) / 2, y: CGFloat(px) / 2)
        ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: CGFloat(px) / 2, options: [])
        let img = ctx.makeImage()!
        cache[key] = img
        return img
    }
}
