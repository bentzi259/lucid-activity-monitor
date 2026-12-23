import Foundation
import Metal
import Testing
import LucidDesign
import ImageIO
@testable import LucidCosmos
import LucidInsight
import LucidCore

struct PerfPolicyTests {
    @Test func interactingIsCappedAt60() {
        #expect(HeroPacing.fps(.interacting, secondsSinceChange: 0, constrained: false, displayMax: 120) == 60)
        #expect(HeroPacing.fps(.interacting, secondsSinceChange: 0, constrained: true, displayMax: 120) == 30)
    }
    @Test func easingIs30AndAmbientIdlesAfterThreeSeconds() {
        #expect(HeroPacing.fps(.easing, secondsSinceChange: 0, constrained: false, displayMax: 120) == 30)
        #expect(HeroPacing.fps(.ambient, secondsSinceChange: 1, constrained: false, displayMax: 60) == 30)
        #expect(HeroPacing.fps(.ambient, secondsSinceChange: 3.5, constrained: false, displayMax: 60) == 30)
    }
    @Test func pacerKeepsAmbientAtThirtyNeverTen() {
        var p = HeroPacer()
        #expect(p.fps(.easing, now: 100, constrained: false) == 30)
        #expect(p.fps(.ambient, now: 101, constrained: false) == 30)
        #expect(p.fps(.ambient, now: 103.5, constrained: false) == HeroPacing.idleFPS)
        #expect(p.fps(.interacting, now: 104, constrained: false) == 60)
        #expect(p.fps(.ambient, now: 104.5, constrained: false) == 30)
    }
    @Test func constrainedWhenBatteryLowPowerOrThermal() {
        #expect(!PowerPolicy.constrained(lowPower: false, thermal: .nominal, onBattery: false))
        #expect(PowerPolicy.constrained(lowPower: true, thermal: .nominal, onBattery: false))
        #expect(PowerPolicy.constrained(lowPower: false, thermal: .nominal, onBattery: true))
        #expect(PowerPolicy.constrained(lowPower: false, thermal: .serious, onBattery: false))
        #expect(!PowerPolicy.constrained(lowPower: false, thermal: .fair, onBattery: false))
    }
    @Test(.enabled(if: hasMetalDevice)) func gpuContextCachesLibrariesAndPipelines() throws {
        let g = try #require(GPUContext.shared)
        let src = "#include <metal_stdlib>\nusing namespace metal;\nvertex float4 t_vs(uint i [[vertex_id]]) { return float4(0); }\nfragment float4 t_fs() { return float4(1); }\n"
        let a = try g.overPipeline(source: src, vertex: "t_vs", fragment: "t_fs")
        let b = try g.overPipeline(source: src, vertex: "t_vs", fragment: "t_fs")
        #expect(a === b)
        let l1 = try g.library(source: src).library, l2 = try g.library(source: src).library
        #expect(l1 === l2)
        #expect(GPUContext.shared === g)
    }

    @Test func overviewRunsAt60OnPowerAndKeepsTheConstrainedRate() {
        #expect(HeroPacing.overview(30, displayMax: 120, constrained: false) == 60)
        #expect(HeroPacing.overview(30, displayMax: 50, constrained: false) == 50)   // never above the display
        #expect(HeroPacing.overview(20, displayMax: 120, constrained: true) == 20)   // battery / Low Power / heat: unchanged
    }
}
