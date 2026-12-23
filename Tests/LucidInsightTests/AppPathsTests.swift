import Testing
import Foundation
import LucidCore

@Test func mainExecutableRule() {
    #expect(AppPaths.isMainExecutable("/Applications/Slack.app/Contents/MacOS/Slack"))
    #expect(!AppPaths.isMainExecutable("/Applications/Slack.app/Contents/Frameworks/Slack Helper.app/Contents/MacOS/Slack Helper"))
    #expect(!AppPaths.isMainExecutable("/usr/bin/python3"))
    // the real form seen on macOS 26.5 (proc_pidpath of Chrome's main process)
    let clone = "/private/var/folders/kk/x/X/com.google.Chrome.code_sign_clone/code_sign_clone.Ri9fc5/Google Chrome.app.bundle/Contents/MacOS/Google Chrome"
    #expect(AppPaths.appFolder(ofExecutable: clone) == "/private/var/folders/kk/x/X/com.google.Chrome.code_sign_clone/code_sign_clone.Ri9fc5/Google Chrome.app.bundle")
    #expect(AppPaths.appFolder(ofExecutable: "/Applications/Slack.app/Contents/Frameworks/Slack Helper.app/Contents/MacOS/Slack Helper") == "/Applications/Slack.app")
    #expect(AppPaths.appFolder(ofExecutable: "/usr/libexec/trustd") == nil)
    // ".app.bundle" counts only for temporary copies
    #expect(AppPaths.appFolder(ofExecutable: "/opt/x/Foo.app.bundle/Contents/MacOS/Foo") == nil)
    #expect(AppPaths.isMainExecutable(clone, ofAppLike: "/Applications/Google Chrome.app"))
    // another app's main executable in the same group is not this app's
    #expect(!AppPaths.isMainExecutable(clone, ofAppLike: "/Applications/Visual Studio Code.app"))
}

/// A temporary copy under /var/folders maps to the installed app only when the name AND the bundle id match.
@Test func temporaryCopyMapsToInstalledApp() throws {
    let fm = FileManager.default
    let root = (NSTemporaryDirectory() as NSString).appendingPathComponent("apppaths-\(UUID().uuidString)")
    defer { try? fm.removeItem(atPath: root) }
    func makeApp(_ path: String, id: String) throws {
        try fm.createDirectory(atPath: path + "/Contents/MacOS", withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleExecutable": "Fake", "CFBundlePackageType": "APPL"]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: URL(fileURLWithPath: path + "/Contents/Info.plist"))
    }
    let installedDir = root + "/Applications"
    let clone = root + "/com.example.Fake.code_sign_clone/code_sign_clone.1/Fake.app.bundle"
    try makeApp(installedDir + "/Fake.app", id: "com.example.fake")
    try makeApp(clone, id: "com.example.fake")
    #expect(clone.hasPrefix("/var/folders/") || clone.hasPrefix("/private/var/folders/"), "temp dir is under /var/folders on macOS")
    #expect(AppPaths.installedApp(forTemporaryCopy: clone, searchDirs: [installedDir]) == installedDir + "/Fake.app")

    // different bundle id: no mapping
    let other = root + "/other.code_sign_clone/c.2/Fake.app.bundle"
    try makeApp(other, id: "com.example.someoneelse")
    #expect(AppPaths.installedApp(forTemporaryCopy: other, searchDirs: [installedDir]) == nil)
}
