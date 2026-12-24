// swift-tools-version:6.2
// Lucid: an Activity Monitor that explains each process.
import PackageDescription

let package = Package(
    name: "Lucid",
    platforms: [.macOS(.v26)],
    targets: [
        // Types and the XPC protocol that the app and the root helper share.
        .target(name: "LucidShared", path: "Sources/LucidShared"),
        // Data engine: process list, per-process samples, system memory, grouping.
        .target(name: "LucidCore", dependencies: ["LucidShared"], path: "Sources/LucidCore"),
        // App side of the root helper: SMAppService registration, the XPC client, PrivilegedSource.
        .target(name: "LucidHelperKit", dependencies: ["LucidShared", "LucidCore"], path: "Sources/LucidHelperKit"),
        // Colours, fonts and number formats shared by every view.
        .target(name: "LucidDesign", dependencies: ["LucidShared"], path: "Sources/LucidDesign"),
        // Facts about a process, rule-based diagnosis, the quit/force-quit policy. No views (it uses AppKit only to quit running apps).
        .target(name: "LucidInsight", dependencies: ["LucidCore"], path: "Sources/LucidInsight"),
        // Inspector, Overview and diagnosis card views (AppKit), hosted by the app shell.
        .target(name: "LucidPanels", dependencies: ["LucidCore", "LucidInsight", "LucidDesign"], path: "Sources/LucidPanels"),
        // Dev tool, not shipped: the process cloud alone in a window, with a live sampler (shots and CPU measurements).
        .executableTarget(name: "LucidCloudDemo", dependencies: ["LucidCore", "LucidPanels", "LucidDesign"], path: "Sources/LucidCloudDemo"),
        // The "Neural cosmos" Overview picture: Metal renderer (shaders compiled at run time, the CLT has no metal compiler), scene model, overlays.
        .target(name: "LucidCosmos", dependencies: ["LucidCore", "LucidInsight", "LucidDesign"], path: "Sources/LucidCosmos"),
        // The "Glass instruments" Overview picture: sapphire dials, woven fibres, a living neural web. Metal shaders compiled at run time. Reuses Spring and CosmosMotion from LucidCosmos.
        .target(name: "LucidInstruments", dependencies: ["LucidCosmos", "LucidCore", "LucidInsight", "LucidDesign"], path: "Sources/LucidInstruments"),
        .testTarget(name: "LucidInstrumentsTests", dependencies: ["LucidInstruments", "LucidCosmos", "LucidCore", "LucidDesign"], path: "Tests/LucidInstrumentsTests"),
        // The "Holographic vitals" Overview picture: same architecture as the cosmos (runtime MSL, CAMetalLayer host, SwiftUI glass).
        .target(name: "LucidVitals", dependencies: ["LucidCore", "LucidInsight", "LucidDesign", "LucidCosmos"], path: "Sources/LucidVitals"),
        // Dev tool, not shipped: the cost harness for the three Overview pictures. It runs the main run loop and the display cycle between frames, like the live app.
        .executableTarget(name: "LucidPictureBench", dependencies: ["LucidVitals", "LucidInstruments", "LucidCosmos", "LucidCore", "LucidDesign"], path: "Sources/LucidPictureBench"),
        // Dev tool, not shipped: offscreen shots of the three Overview pictures (README images, visual review): scenes, fans, GPU load, dial text.
        .executableTarget(name: "LucidShots", dependencies: ["LucidVitals", "LucidInstruments", "LucidCosmos", "LucidInsight", "LucidCore"], path: "Sources/LucidShots"),
        .testTarget(name: "LucidVitalsTests", dependencies: ["LucidVitals", "LucidCosmos", "LucidCore", "LucidDesign"], path: "Tests/LucidVitalsTests"),
        // The three Overview pictures through their shared host (release / reshow / watchdog / pacing), the GPU buffers and the text contrast.
        .testTarget(name: "LucidPictureTests", dependencies: ["LucidCosmos", "LucidInstruments", "LucidVitals", "LucidInsight", "LucidCore", "LucidDesign"], path: "Tests/LucidPictureTests"),
        .testTarget(name: "LucidCosmosTests", dependencies: ["LucidCosmos", "LucidCore", "LucidDesign"], path: "Tests/LucidCosmosTests"),
        .testTarget(name: "LucidInsightTests", dependencies: ["LucidInsight", "LucidCore", "LucidDesign", "LucidPanels"], path: "Tests/LucidInsightTests"),
        // Appearance: offscreen renders of the app's pages in both appearances (the app target is imported with @testable).
        .testTarget(name: "LucidAppTests", dependencies: ["Lucid", "LucidReports", "LucidCore", "LucidInsight", "LucidDesign", "LucidPanels", "LucidShared", "LucidHelperKit"], path: "Tests/LucidAppTests"),
        .testTarget(name: "LucidSharedTests", dependencies: ["LucidShared"], path: "Tests/LucidSharedTests"),
        .testTarget(name: "LucidHelperKitTests", dependencies: ["LucidHelperKit", "LucidShared", "LucidCore"], path: "Tests/LucidHelperKitTests"),
        // The root helper daemon (read-only, answers only this app).
        // Anonymous problem reports: the report model (the relay's schema), crash-file reader, disk queue, sender policy. No UI.
        .target(name: "LucidReports", dependencies: ["LucidCore", "LucidShared"], path: "Sources/LucidReports"),
        .testTarget(name: "LucidReportsTests", dependencies: ["LucidReports", "LucidCore", "LucidShared"], path: "Tests/LucidReportsTests"),
        .executableTarget(name: "LucidHelper", dependencies: ["LucidShared"], path: "Sources/LucidHelper"),
        // The app.
        .executableTarget(name: "Lucid", dependencies: ["LucidCore", "LucidHelperKit", "LucidShared", "LucidDesign", "LucidInsight", "LucidPanels", "LucidCosmos", "LucidInstruments", "LucidVitals", "LucidReports"], path: "Sources/LucidApp"),
        // CLI that calls the helper and prints what it returns (the negative test of the client check: the helper must refuse it).
        .executableTarget(name: "LucidProbe", dependencies: ["LucidHelperKit", "LucidShared", "LucidInsight", "LucidCore"], path: "Sources/LucidProbe"),
        // Dev tool, not shipped: a CLI that measures sampler cost and compares numbers with top.
        .executableTarget(name: "LucidBench", dependencies: ["LucidCore", "LucidShared", "LucidInsight"], path: "Sources/LucidBench"),
    ]
)
