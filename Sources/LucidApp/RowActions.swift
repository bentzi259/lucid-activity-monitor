import LucidShared
import AppKit
import LucidCore
import LucidInsight

/// What a table row stands for, looked up in the latest snapshot by id.
enum RowTarget {
    case group(GroupRecord)
    case process(ProcessRecord)

    @MainActor
    static func find(_ id: String, in snap: Snapshot?) -> RowTarget? {
        guard let snap else { return nil }
        for g in snap.groups {
            if g.id == id { return .group(g) }
            if let p = g.processes.first(where: { $0.id == id }) { return .process(p) }
        }
        return nil
    }

    var name: String {
        switch self { case .group(let g): return g.name; case .process(let p): return p.name }
    }
    var allowed: AllowedActions {
        switch self {
        case .group(let g): return ActionPolicy.allowed(for: g)
        case .process(let p): return ActionPolicy.allowed(for: p)
        }
    }
    /// A file the user can reveal: the app bundle for a group, the executable for a process.
    var filePath: String? {
        switch self {
        case .group(let g): return g.bundlePath ?? g.processes.first(where: { !$0.path.isEmpty })?.path
        case .process(let p): return p.path.isEmpty ? nil : p.path
        }
    }
    var pidText: String? {
        if case .process(let p) = self { return String(p.pid) }
        return nil
    }
}

/// Confirmation + execution of Quit / Force Quit. The policy lives in LucidInsight; this only asks and reports.
@MainActor
enum RowActions {
    static func run(_ target: RowTarget, force: Bool, window: NSWindow?, done: @escaping @MainActor (ActionResult) -> Void) {
        let allowed = target.allowed
        let ok = force ? allowed.canForceQuit : allowed.canQuit
        guard ok else {
            show(NSAlert.make("Cannot \(force ? "force quit" : "quit") \(target.name)", allowed.reason ?? "This is not allowed."), window: window)
            return
        }
        let alert = NSAlert.make(
            force ? "Force quit \(target.name)?" : "Quit \(target.name)?",
            allowed.consequence ?? (force ? "The app stops at once. Unsaved work is lost." : "The app is asked to close."))
        alert.addButton(withTitle: force ? "Force Quit" : "Quit")
        alert.addButton(withTitle: "Cancel")
        if force {
            // Return must not kill an app: Cancel is the default button of a force quit.
            alert.buttons[0].hasDestructiveAction = true
            alert.buttons[0].keyEquivalent = ""
            alert.buttons[1].keyEquivalent = "\r"
        }
        show(alert, window: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            let result = execute(target, force: force)
            TelemetryController.shared.feature(force ? .processForceQuit : .processQuit)
            if case .failed = result { LucidLog.warning(.processActionFailed, in: .app, "\(force ? "force quit" : "quit")") }
            if case .done = result {} else {
                let msg: String
                switch result {
                case .refused(let m), .failed(let m): msg = m
                case .done: msg = ""
                }
                show(NSAlert.make("\(force ? "Force quit" : "Quit") did not work", msg), window: window)
            }
            done(result)
        }
    }

    private static func execute(_ target: RowTarget, force: Bool) -> ActionResult {
        switch target {
        case .process(let p):
            return force ? ProcessActions.forceQuit(p) : ProcessActions.quit(p)
        case .group(let g):
            if !force { return ProcessActions.quit(g) }
            // Force quit of an app = force quit of each of its processes the policy allows.
            // A helper that ended by itself (its main process was killed first) is not a failure.
            var last: ActionResult = .refused("No process of \(g.name) may be force quit.")
            for p in g.processes where ActionPolicy.allowed(for: p).canForceQuit {
                guard isAlive(p.pid) else { last = .done; continue }
                let r = ProcessActions.forceQuit(p)
                if case .failed = r, isAlive(p.pid) { return r }
                last = isAlive(p.pid) ? r : .done
            }
            return last
        }
    }

    /// kill(pid, 0) only checks that the process exists.
    private static func isAlive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 || errno != ESRCH }

    private static func show(_ alert: NSAlert, window: NSWindow?, _ handler: (@MainActor (NSApplication.ModalResponse) -> Void)? = nil) {
        if let window {
            alert.beginSheetModal(for: window) { r in MainActor.assumeIsolated { handler?(r) } }
        } else {
            let r = alert.runModal()
            handler?(r)
        }
    }

    static func reveal(_ target: RowTarget) {
        guard let p = target.filePath else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

extension NSAlert {
    @MainActor
    static func make(_ title: String, _ info: String) -> NSAlert {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        a.alertStyle = .warning
        return a
    }
}
