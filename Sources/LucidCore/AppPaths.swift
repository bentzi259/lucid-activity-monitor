import Foundation

/// Path rules for app bundles.
///
/// Chrome (and other Chromium browsers) run their main process from a temporary copy of the app, so that an update
/// can replace the installed app while it runs. Seen on macOS 26, from proc_pidpath:
/// "/private/var/folders/…/X/com.google.Chrome.code_sign_clone/code_sign_clone.Ri9fc5/Google Chrome.app.bundle/
/// Contents/MacOS/Google Chrome". There is no ".app/" in that path, so Chrome's main process was not
/// counted in the Google Chrome app at all.
public enum AppPaths {
    private static func isTemporary(_ path: String) -> Bool {
        path.hasPrefix("/private/var/folders/") || path.hasPrefix("/var/folders/")
    }

    /// The app folder an executable belongs to, as it is on disk: the outermost "X.app", or for a temporary copy
    /// "X.app.bundle". nil when the path is in no app.
    public static func appFolder(ofExecutable path: String) -> String? {
        let plain = path.range(of: ".app/")
        let copy = isTemporary(path) ? path.range(of: ".app.bundle/") : nil
        switch (plain, copy) {
        case let (p?, c?): return c.lowerBound < p.lowerBound ? String(path[..<c.upperBound].dropLast()) : String(path[..<p.upperBound].dropLast())
        case let (p?, nil): return String(path[..<p.upperBound].dropLast())
        case let (nil, c?): return String(path[..<c.upperBound].dropLast())
        case (nil, nil): return path.hasSuffix(".app") ? path : nil
        }
    }

    /// "Google Chrome.app" for ".../Google Chrome.app" and for ".../Google Chrome.app.bundle".
    public static func appName(_ appFolder: String) -> String {
        let last = (appFolder as NSString).lastPathComponent
        return last.hasSuffix(".app.bundle") ? String(last.dropLast(".bundle".count)) : last
    }

    /// True when `path` is the app's own executable: right after its app folder comes "Contents/MacOS/" (helpers
    /// live deeper, e.g. ".app/Contents/Frameworks/…/Helper.app/Contents/MacOS/…"). With `appBundle`, the app
    /// folder must also have that bundle's name (a group can hold other apps' processes, e.g. a Chrome started from
    /// a terminal in VS Code).
    public static func isMainExecutable(_ path: String, ofAppLike appBundle: String? = nil) -> Bool {
        guard let app = appFolder(ofExecutable: path), path.hasPrefix(app + "/Contents/MacOS/") else { return false }
        guard let appBundle else { return true }
        return appName(app) == appName(appBundle)
    }

    /// For a temporary copy of an app (under /var/folders): the installed app with the same name and the same
    /// bundle id, or nil.
    public static func installedApp(forTemporaryCopy app: String,
                                    searchDirs: [String] = ["/Applications", NSHomeDirectory() + "/Applications"]) -> String? {
        guard isTemporary(app) else { return nil }
        guard let id = Bundle(path: app)?.bundleIdentifier else { return nil }
        let name = appName(app)
        for dir in searchDirs {
            let candidate = (dir as NSString).appendingPathComponent(name)
            if candidate != app, Bundle(path: candidate)?.bundleIdentifier == id { return candidate }
        }
        return nil
    }
}
