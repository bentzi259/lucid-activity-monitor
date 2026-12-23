import SwiftUI

/// The glass card of the Overview and Battery pages, in both appearances.
/// - Liquid Glass with a specular rim (dark: white; light: white highlight plus a faint indigo edge).
/// - Reduce Transparency: a solid card. Increase Contrast: a strong outline.
/// - `flat`: offscreen shots only (ImageRenderer cannot draw Liquid Glass): a translucent flat fill.
public struct LucidGlassCard: ViewModifier {
    public var radius: CGFloat
    public var tint: Color? = nil
    public var flat = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    public init(radius: CGFloat, tint: Color? = nil, flat: Bool = false) { self.radius = radius; self.tint = tint; self.flat = flat }

    /// Cards are flat by default: Liquid Glass around animated content makes WindowServer re-composite every frame (about 5x the CPU on
    /// the CPU page). LUCID_GLASS=1 brings the glass back for comparisons. Read once, not on every view update.
    public static let noGlass = ProcessInfo.processInfo.environment["LUCID_GLASS"] != "1"
    /// LUCID_GLASS_BG=1 (experiment): the glass is drawn as a background shape behind the content, not around it.
    static let glassBG = ProcessInfo.processInfo.environment["LUCID_GLASS_BG"] == "1"
    @MainActor public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let flat = flat || Self.noGlass
        let dark = scheme == .dark
        let strong = contrast == .increased
        let edge = Color(nsColor: strong ? Palette.cardStrokeStrong : Palette.cardStroke)
        if reduceTransparency {
            content
                .background(shape.fill(Color(nsColor: Palette.cardSolid)))
                .overlay(shape.strokeBorder(edge, lineWidth: strong ? 1.5 : 1))
                .shadow(color: Color(nsColor: Palette.cardShadow), radius: 12, y: 4)
        } else if flat {
            content
                .background(shape.fill(dark ? Color(red: 0.17, green: 0.15, blue: 0.34).opacity(0.85) : Color.white.opacity(0.62)))
                .overlay(shape.strokeBorder(edge, lineWidth: strong ? 1.5 : 1))
                .shadow(color: Color(nsColor: Palette.cardShadow), radius: 12, y: 4)
        } else {
            let t = tint ?? (dark ? Color.white.opacity(0.035) : Color.white.opacity(0.30))
            Group {
                if Self.glassBG { content.background { Color.clear.glassEffect(.regular.tint(t), in: .rect(cornerRadius: radius)).allowsHitTesting(false) } }
                else { content.glassEffect(.regular.tint(t), in: .rect(cornerRadius: radius)) }
            }
                .overlay {
                    shape.strokeBorder(
                        strong ? AnyShapeStyle(edge) : AnyShapeStyle(LinearGradient(
                            colors: dark ? [.white.opacity(0.22), .white.opacity(0.04), .white.opacity(0.10)]
                                         : [.white.opacity(0.95), Color(nsColor: Palette.cardStroke), Color(nsColor: Palette.cardStroke).opacity(0.6)],
                            startPoint: .topLeading, endPoint: .bottomTrailing)),
                        lineWidth: strong ? 1.5 : 1).allowsHitTesting(false)
                }
        }
    }
}

public extension View {
    func lucidGlassCard(_ radius: CGFloat, tint: Color? = nil, flat: Bool = false) -> some View {
        modifier(LucidGlassCard(radius: radius, tint: tint, flat: flat))
    }
}

/// The page background of the Overview and Battery pages: one pre-rendered bitmap per appearance.
public struct PageBackdrop: View {
    @Environment(\.colorScheme) private var scheme
    public init() {}
    @MainActor public var body: some View {
        if let img = Palette.pageBackdrop(dark: scheme == .dark) {
            Image(decorative: img, scale: 1).resizable().scaledToFill().ignoresSafeArea()
        } else { Color(nsColor: Tokens.dynamic(dark: 0x0D0D17, light: 0xF3F1FD)) }
    }
}
