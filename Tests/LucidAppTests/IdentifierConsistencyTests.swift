import Testing
import Foundation
import LucidShared
@testable import Lucid

/// The identifiers live in four places that must agree: Resources/Info.plist, the helper plist, Shared.swift and
/// the scripts. The build script reads the plists, so these tests are what keeps a rename from going half way.
private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private func plist(_ rel: String) throws -> [String: Any] {
    let d = try Data(contentsOf: root.appendingPathComponent(rel))
    return try #require(try PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any])
}
private func text(_ rel: String) throws -> String { try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8) }

@Suite struct IdentifierConsistencyTests {
    @Test func infoPlistMatchesCode() throws {
        let info = try plist("Resources/Info.plist")
        #expect(info["CFBundleIdentifier"] as? String == LucidIDs.appBundleID)
        #expect(info["CFBundleExecutable"] as? String == LucidIDs.appName)
        #expect(info["CFBundleName"] as? String == LucidIDs.appName)
        #expect(info["CFBundleDisplayName"] as? String == LucidIDs.appName)
    }

    @Test func helperPlistMatchesCode() throws {
        let rel = "Resources/" + LucidIDs.helperPlistName
        let h = try plist(rel)    // the file name itself is checked by loading it
        #expect(h["Label"] as? String == LucidIDs.helperLabel)
        #expect(h["BundleProgram"] as? String == "Contents/MacOS/LucidHelper")
        #expect(Array((h["MachServices"] as? [String: Any] ?? [:]).keys) == [LucidIDs.helperMachService])
        #expect(h["AssociatedBundleIdentifiers"] as? [String] == [LucidIDs.appBundleID])
        // The launchd keys that would restart the on-demand helper in a loop must not be there.
        #expect(h["KeepAlive"] == nil && h["RunAtLoad"] == nil)
        let others = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Resources").path).filter { $0.hasSuffix(".roothelper.plist") }
        #expect(others == [LucidIDs.helperPlistName])
    }

    @Test func derivedConstants() {
        #expect(LucidIDs.clientRequirement == "identifier \"\(LucidIDs.appBundleID)\"")
        #expect(LucidIDs.clientExecutablePath == "/Applications/\(LucidIDs.appName).app/Contents/MacOS/\(LucidIDs.appName)")
        #expect(LucidIDs.helperSudoPath == "/Library/PrivilegedHelperTools/" + LucidIDs.helperMachService)
        #expect(LucidIDs.helperCodeID == LucidIDs.helperMachService)
        #expect(LucidIDs.probeCodeID == LucidIDs.appBundleID + ".probe")
        #expect(LucidIDs.appBundleID.hasPrefix("io.github.") && LucidIDs.helperLabel.hasPrefix(LucidIDs.appBundleID + "."))
    }

    @Test func packageProductIsTheBundleExecutable() throws {
        let pkg = try text("Package.swift")
        #expect(pkg.contains(".executableTarget(name: \"\(LucidIDs.appName)\""))
    }

    @Test func scriptsAgree() throws {
        let build = try text("scripts/build-app.sh")
        // Identifiers come from the plists, never typed in the script.
        #expect(build.contains("CFBundleIdentifier") && build.contains("MachServices") && build.contains("BundleProgram"))
        #expect(!build.contains("io.github.") && !build.contains("helper-pinned"))
        let sudo = try text("scripts/install-helper-sudo.sh")
        #expect(sudo.contains("LABEL=\(LucidIDs.helperMachService)\n"))
        #expect(!sudo.contains("<key>KeepAlive</key>") && !sudo.contains("<key>RunAtLoad</key>"))
        #expect(sudo.contains("/Applications/\(LucidIDs.appName).app/Contents/MacOS/LucidHelper"))
        #expect(try text("scripts/uninstall-helper-sudo.sh").contains("LABEL=\(LucidIDs.helperMachService)\n"))
        // Uninstall unregisters the helper before it deletes the app.
        let un = try text("scripts/uninstall.sh")
        let a = try #require(un.range(of: "--unregister-helper")), b = try #require(un.range(of: "rm -rf \"$APP\""))
        #expect(a.lowerBound < b.lowerBound)
    }
}
