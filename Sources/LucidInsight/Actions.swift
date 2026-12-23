import Foundation
import AppKit
import LucidCore

/// What the user may do with one process or app, and why not.
public struct AllowedActions: Sendable, Equatable {
    public var canQuit: Bool
    public var canForceQuit: Bool
    /// Plain reason shown when an action is not allowed, e.g.
    /// "WindowServer draws your screen. Quitting it logs you out."
    public var reason: String?
    /// Plain consequence shown in the confirmation, e.g. "Unsaved work in this app is lost."
    public var consequence: String?
    public init(canQuit: Bool, canForceQuit: Bool, reason: String? = nil, consequence: String? = nil) {
        self.canQuit = canQuit; self.canForceQuit = canForceQuit; self.reason = reason; self.consequence = consequence
    }
}

public enum ActionResult: Sendable, Equatable {
    case done
    case refused(String)
    case failed(String)
}

/// The guard in front of Quit / Force Quit. The app never kills other users' processes
/// (the root helper is read-only by design) and never kills critical macOS processes.
public enum ActionPolicy {
    public static let otherUserReason = "This process belongs to macOS or another user; the app never stops those."

    /// Names that are never allowed, with the plain reason.
    static let critical: [String: String] = [
        "WindowServer": "WindowServer draws your screen. Quitting it logs you out.",
        "loginwindow": "loginwindow runs your login session. Quitting it logs you out.",
        "launchd": "launchd starts and watches every other process. Quitting it would crash the Mac.",
        "kernel_task": "kernel_task is macOS itself (the kernel). It cannot be quit.",
    ]

    /// Folders whose programs macOS starts and restarts by itself.
    static let systemPrefixes = ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/"]

    /// Folders that hold user-facing apps even though they are under /System.
    static let systemAppPrefixes = ["/System/Applications/", "/System/Cryptexes/App/System/Applications/"]

    public static func allowed(for process: ProcessRecord, ownUID: UInt32 = getuid(), ownPID: Int32 = getpid()) -> AllowedActions {
        func refuse(_ why: String) -> AllowedActions { AllowedActions(canQuit: false, canForceQuit: false, reason: why) }

        if process.pid == ownPID {
            return refuse("This is Lucid itself. Quit it with \u{2318}Q.")
        }
        if process.pid <= 1 || process.uid != ownUID {
            if let special = critical[process.name] { return refuse(special + " " + otherUserReason) }
            return refuse(otherUserReason)
        }
        if let special = critical[process.name] { return refuse(special) }

        let path = process.path
        if (process.name == "Finder" || process.name == "Dock"), path.hasPrefix("/System/") {
            return AllowedActions(canQuit: true, canForceQuit: true,
                                  consequence: "macOS restarts \(process.name) at once. Its windows and your desktop flicker, and nothing is freed.")
        }
        let inSystem = systemPrefixes.contains { path.hasPrefix($0) }
        let isApp = isMainAppExecutable(path)
        if inSystem && !(isApp && (systemAppPrefixes.contains { path.hasPrefix($0) } || isRegularGUIApp(pid: process.pid))) {
            return refuse("\(process.name) is part of macOS. macOS restarts it at once, so quitting it frees nothing.")
        }
        if isApp {
            return AllowedActions(canQuit: true, canForceQuit: true,
                                  consequence: "Quit asks the app to close and to save its work. Force Quit ends it at once and unsaved work is lost.")
        }
        if let app = enclosingAppName(path) {
            return AllowedActions(canQuit: true, canForceQuit: true,
                                  consequence: "This is a helper of \(app). Quitting it can crash a tab or window of \(app) and loses unsaved work in that part. Quit \(app) instead to close it cleanly.")
        }
        return AllowedActions(canQuit: true, canForceQuit: true,
                              consequence: "Quit sends the program a polite stop request. Force Quit ends it at once and anything it has not saved is lost.")
    }

    public static func allowed(for group: GroupRecord, ownUID: UInt32 = getuid(), ownPID: Int32 = getpid()) -> AllowedActions {
        switch group.kind {
        case .system:
            return AllowedActions(canQuit: false, canForceQuit: false,
                                  reason: "These are macOS processes. The app never stops them as a group; select one process to see whether it can be stopped.")
        case .other:
            return AllowedActions(canQuit: false, canForceQuit: false,
                                  reason: "This row mixes unrelated programs. Open it and choose one process.")
        case .app:
            guard let main = mainProcess(of: group) else {
                return AllowedActions(canQuit: false, canForceQuit: false, reason: "\(group.name) has no running main process to quit.")
            }
            var a = allowed(for: main, ownUID: ownUID, ownPID: ownPID)
            if a.canQuit {
                let helpers = group.processes.count - 1
                let extra = helpers > 0 ? " and its \(helpers) helper process\(helpers == 1 ? "" : "es")" : ""
                a.consequence = "Quits \(group.name)\(extra). Quit asks the app to save its work. Force Quit ends it at once and unsaved work is lost."
            }
            return a
        }
    }

    /// The app's main process: the executable in Contents/MacOS of the group's bundle; else the oldest process.
    public static func mainProcess(of group: GroupRecord) -> ProcessRecord? {
        if let b = group.bundlePath {
            let prefix = b + "/Contents/MacOS/"
            let mains = group.processes.filter { $0.path.hasPrefix(prefix) }
            if let m = mains.min(by: { ($0.startSec, $0.pid) < ($1.startSec, $1.pid) }) { return m }
        }
        let pids = Set(group.processes.map(\.pid))
        let roots = group.processes.filter { !pids.contains($0.ppid) }
        return (roots.isEmpty ? group.processes : roots).min(by: { ($0.startSec, $0.pid) < ($1.startSec, $1.pid) })
    }

    // MARK: helpers

    /// ".../X.app/Contents/MacOS/X" with exactly one .app in the path: the main executable of an app.
    static func isMainAppExecutable(_ path: String) -> Bool {
        path.components(separatedBy: ".app/").count == 2 && path.contains(".app/Contents/MacOS/")
    }

    static func enclosingAppName(_ path: String) -> String? {
        guard let r = path.range(of: ".app/") else { return nil }
        let head = path[..<r.lowerBound]
        return head.split(separator: "/").last.map(String.init)
    }

    static func isRegularGUIApp(pid: Int32) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
    }
}

/// Performs an allowed action. Re-checks the policy and the pid's start time first (pid reuse).
/// Never touches a process the policy does not allow.
public enum ProcessActions {
    /// Quit = polite (NSRunningApplication.terminate for apps, SIGTERM otherwise).
    @MainActor public static func quit(_ process: ProcessRecord) -> ActionResult { perform(process, force: false) }
    /// Force quit = forceTerminate for apps, SIGKILL otherwise.
    @MainActor public static func forceQuit(_ process: ProcessRecord) -> ActionResult { perform(process, force: true) }

    /// Group quit = quit the app's main process (the app then closes its own helpers).
    @MainActor public static func quit(_ group: GroupRecord) -> ActionResult {
        let a = ActionPolicy.allowed(for: group)
        guard a.canQuit, let main = ActionPolicy.mainProcess(of: group) else {
            return .refused(a.reason ?? "Not allowed.")
        }
        return perform(main, force: false)
    }

    @MainActor public static func forceQuit(_ group: GroupRecord) -> ActionResult {
        let a = ActionPolicy.allowed(for: group)
        guard a.canForceQuit, let main = ActionPolicy.mainProcess(of: group) else {
            return .refused(a.reason ?? "Not allowed.")
        }
        return perform(main, force: true)
    }

    /// Unix start time of a pid in seconds, nil when the pid does not exist.
    static func startSeconds(pid: Int32) -> Int? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var ki = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &ki, &size, nil, 0) == 0, size > 0 else { return nil }
        return Int(ki.kp_proc.p_starttime.tv_sec)
    }

    @MainActor private static func perform(_ p: ProcessRecord, force: Bool) -> ActionResult {
        // 1. policy, again, at the moment of acting.
        let a = ActionPolicy.allowed(for: p)
        guard force ? a.canForceQuit : a.canQuit else { return .refused(a.reason ?? "Not allowed.") }
        // 2. the pid must still be the same process (pid reuse).
        guard let start = startSeconds(pid: p.pid) else { return .failed("\(p.name) has already ended.") }
        guard start == p.startSec else {
            return .refused("The process list is out of date: pid \(p.pid) now belongs to a different process. Nothing was stopped.")
        }
        // 3. act.
        if ActionPolicy.isMainAppExecutable(p.path), p.name != "Finder", p.name != "Dock",
           let app = NSRunningApplication(processIdentifier: p.pid), app.activationPolicy != .prohibited {
            let ok = force ? app.forceTerminate() : app.terminate()
            return ok ? .done : .failed("\(p.name) did not accept the request.")
        }
        if kill(p.pid, force ? SIGKILL : SIGTERM) == 0 { return .done }
        switch errno {
        case ESRCH: return .failed("\(p.name) has already ended.")
        case EPERM: return .failed("macOS did not allow stopping \(p.name).")
        default: return .failed("Could not stop \(p.name) (error \(errno)).")
        }
    }
}
