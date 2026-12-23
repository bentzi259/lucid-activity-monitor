// swift-tools-version:5.9
import PackageDescription

// Standalone package: NOT part of the main Lucid package build.
let package = Package(
    name: "vmrunner",
    platforms: [.macOS(.v14)],
    targets: [.executableTarget(name: "vmrunner", path: "Sources/vmrunner")]
)
