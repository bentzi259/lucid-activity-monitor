import Foundation
import Metal
import LucidDesign
import LucidInstruments
import LucidVitals
import LucidCosmos

/// Compiles every hero's shader library and render pipelines once, on a background queue shortly after launch, so the first visit to a
/// page (and the first visit after the GPU context was given back) finds them in the shared cache instead of compiling ~100-200 ms on the
/// main thread. The pipeline cache lives for the life of the process (`GPUContext`), so a later release / re-acquire never rebuilds them.
@MainActor
enum HeroPrewarm {
    private struct Job { var source: String; var functions: [(String, String)] }

    static func start() {
        guard let g = GPUContext.shared, ProcessInfo.processInfo.environment["LUCID_NO_PREWARM"] != "1" else { return }
        // Source strings are built here (some live on main-actor types); the compiling happens off the main thread.
        let dp = [("d_vs", "d_fs"), ("p_vs", "p_fs")]
        let jobs: [Job] = [
            Job(source: CPUHeroShader.source, functions: [("h_vs", "h_fs")]),
            Job(source: GPUHeroShader.source, functions: [("h_vs", "h_fs")]),
            Job(source: MNHeroShaders.compose(scene: MemoryHeroView.scene), functions: dp),
            Job(source: MNHeroShaders.compose(scene: NetworkHeroView.scene), functions: dp),
            Job(source: MNHeroShaders.compose(scene: APShaders.common, elev: APSceneView.elev), functions: dp + [("l_vs", "l_fs")]),
            Job(source: HeroShaderKit.assemble(scene: EnergyScene.msl), functions: [("h_vs", "h_fs"), ("hp_vs", "hp_fs")]),
            Job(source: HeroShaderKit.assemble(scene: FansScene.msl), functions: [("h_vs", "h_fs"), ("hp_vs", "hp_fs")]),
            Job(source: HeroShaderKit.assemble(scene: BatteryScene.msl), functions: [("h_vs", "h_fs"), ("hp_vs", "hp_fs")]),
            Job(source: StorageDiscShaders.source, functions: dp),
        ]
        let libs = [InstrumentsPrewarm.librarySource, VitalsPrewarm.librarySource, CosmosPrewarm.librarySource]
        let t0 = CACurrentMediaTimeNow()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.6) {
            for j in jobs { for (v, f) in j.functions { _ = try? g.overPipeline(source: j.source, vertex: v, fragment: f) } }
            for l in libs { _ = try? g.library(source: l) }
            if PerfLog.enabled { PerfLog.note("prewarm done in \(Int((CACurrentMediaTimeNow() - t0) * 1000)) ms, libs=\(g.libraryBuilds) pipelines=\(g.pipelineBuilds)") }
        }
    }
}

private func CACurrentMediaTimeNow() -> Double { ProcessInfo.processInfo.systemUptime }
