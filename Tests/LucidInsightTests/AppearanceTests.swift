import AppKit
import Testing
import LucidDesign

@MainActor
struct AppearanceTests {
    @Test func resolutionDefaultsToSystemAndEnvWins() {
        #expect(AppearanceSetting.resolve(stored: nil) == .system)
        #expect(AppearanceSetting.resolve(stored: "bogus") == .system)
        #expect(AppearanceSetting.resolve(stored: "dark") == .dark)
        #expect(AppearanceSetting.resolve(stored: "dark", env: "light") == .light)
        #expect(AppearanceSetting.resolve(stored: "light", env: "nonsense") == .light)
        #expect(AppearanceSetting.system.appearanceName == nil)
        #expect(AppearanceSetting.dark.appearanceName == .darkAqua)
        #expect(AppearanceSetting.light.appearanceName == .aqua)
    }

    @Test func reduceMotionForcesStill() {
        for m in MotionLevel.allCases {
            #expect(m.effective(reduceMotion: true) == .still)
            #expect(m.effective(reduceMotion: false) == m)
        }
    }

    @Test func inkAlphaMapIsMonotonicAndKeepsDarkExact() {
        var prev = -1.0
        for i in 0...100 {
            let v = Palette.lightAlpha(forDark: Double(i) / 100)
            #expect(v >= prev); prev = v
        }
        let dark = NSAppearance(named: .darkAqua)!
        var c = NSColor.clear
        dark.performAsCurrentDrawingAppearance { c = Palette.ink(0.55).usingColorSpace(.sRGB)! }
        #expect(c.redComponent == 1 && abs(c.alphaComponent - 0.55) < 0.001)
    }

    /// WCAG AA (4.5:1) for text on the light cards (worst case: backdrop-tinted card) and on the dark cards.
    @Test func textTiersMeetAAOnBothPages() {
        let light = NSAppearance(named: .aqua)!, dark = NSAppearance(named: .darkAqua)!
        let lightBGs = [0xFBFAFF, 0xEFECFC, 0xE2E0FA].map { Tokens.rgb(UInt32($0)) }   // card, mid backdrop, deepest backdrop
        let darkBGs = [0x1D1C3E, 0x12112A, 0x2B2A55].map { Tokens.rgb(UInt32($0)) }
        for t in [Palette.text, Palette.dim, Palette.faint, Palette.ink(1)] {
            for bg in lightBGs { #expect(Palette.contrast(t, over: bg, in: light) >= 4.5) }
            // The dark page keeps its original tiers; the faint tier is now 0.55 as well, so every tier is AA.
            do { for bg in darkBGs { #expect(Palette.contrast(t, over: bg, in: dark) >= 4.5) } }
        }
    }
}
