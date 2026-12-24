import AppKit
import LucidCore
import LucidDesign
import LucidHelperKit
import LucidReports
import LucidShared

/// The app's side of anonymous problem reports (docs/PRIVACY.md). Owns the engine, feeds it own events (sensor failures,
/// helper not answering, hero watchdog), scans Lucid's own crash files on launch and sends what the rules allow.
@MainActor
final class ReportsController {
    static let shared = ReportsController()

    let settings: ReportsSettings
    let engine: ReportsEngine
    private var sensorWatch: SensorWatch?
    private var helperWatch = HelperWatch()
    private var timer: Timer?
    private weak var window: NSWindow?

    private init() {
        let env = ProcessInfo.processInfo.environment
        // Test runs (diagnostics on) may keep their choice and queue away from the real settings of an installed Lucid.
        let diag = Diagnostics.enabled
        let defaults = diag ? (env["LUCID_REPORTS_SUITE"].flatMap { UserDefaults(suiteName: $0) } ?? .standard) : .standard
        let dir = diag ? (env["LUCID_REPORTS_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? ReportQueue.defaultDir) : ReportQueue.defaultDir
        settings = ReportsSettings(defaults: defaults)
        let crashDir = diag ? (env["LUCID_CRASH_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? CrashScanner.defaultDir) : CrashScanner.defaultDir
        engine = ReportsEngine(settings: settings, queue: ReportQueue(dir: dir), transport: URLSessionTransport(userAgent: "Lucid"), crashDir: crashDir)
    }

    /// After the window is on screen: expected sensors, the hero watchdog hook, the crash-file scan, a periodic send, and the consent sheet.
    func start(window: NSWindow?, forceSheet: Bool) {
        self.window = window
        HeroWatchdog.onRecovery = { [weak self] in Task { @MainActor in self?.record(.watchdog) } }
        let force = Diagnostics.enabled && ProcessInfo.processInfo.environment["LUCID_SHOW_CRASH_PROMPT"] == "1"
        Task.detached(priority: .utility) { [engine] in
            let expected = SensorWatch.expected(from: Capabilities.current())
            await MainActor.run { ReportsController.shared.sensorWatch = SensorWatch(expected: expected) }
            await engine.scanCrashes()
            let found = await engine.takeCrashFindings()
            await engine.flush()
            await MainActor.run { let c = ReportsController.shared; Task { await c.crashPrompt(found, on: c.window, force: force) } }
        }
        let t = Timer(timeInterval: 3600, repeats: true) { [engine] _ in Task { await engine.flush() } }
        RunLoop.main.add(t, forMode: .common); timer = t
        TelemetryController.shared.markWindowShown()
        TelemetryController.shared.start()
        if let window, TelemetrySettings.current.needsAnswer, forceSheet || ReportsSettings.isSendingBuild() {
            ConsentSheet.present(on: window, controller: self)
        }

    }

    /// One sampler snapshot (main thread): looks for sensors that stopped answering and for a helper that does not answer.
    func observe(_ s: SystemStats) {
        if var w = sensorWatch {
            let failed = w.observe(present: SensorWatch.present(s))
            sensorWatch = w
            if !failed.isEmpty { LucidLog.warning(.sensorReadFailed, in: .core, "\(failed.count) sensor(s)"); record(.sensorFailure, sensors: failed) }
        }
        TelemetryController.shared.observe(helper: s.helper)
        if helperWatch.observe(s.helper, now: Date()) { LucidLog.warning(.helperNotAnswering, in: .helper); record(.helperDown) }
    }

    func record(_ kind: ProblemReport.Kind, sensors: [ProblemReport.Sensor] = []) {
        Task { [engine] in
            await engine.record(kind, sensors: sensors)
            await engine.flush()
        }
    }

    /// The problem-reports switch alone (used by Settings > Privacy today).
    func choose(_ consent: ReportConsent) {
        settings.consent = consent
        NotificationCenter.default.post(name: TelemetrySettings.didChange, object: nil)
        if consent == .on { Task { [engine] in await engine.flush() } }
    }

    /// The first-launch answer: one button answers both usage statistics and problem reports (an earlier answer to either is kept).
    func choose(share: Bool) {
        TelemetrySettings.current.answerFirstLaunch(share: share)
        if share { Task { [engine] in await engine.flush() }; Task.detached { [telemetry = TelemetryController.shared.engine] in await telemetry.flush() } }
    }

    // MARK: crash prompt

    /// "Lucid quit unexpectedly last time": asked after the scan, once per crash signature, once any sheet on the window is gone.
    func crashPrompt(_ found: [CrashFinding], on window: NSWindow?, force: Bool) async {
        var findings = found
        if force { findings = [CrashFinding(signature: String(repeating: "ab", count: 16), frames: [.init(imageUUID: "6F2C0A1B-7D3E-4C55-9B1A-2E8F4D6A3C70", offset: 184_320)], appVersion: nil, build: nil, timestamp: Int(Date().timeIntervalSince1970), exception: "EXC_BAD_ACCESS/SIGSEGV")] }
        guard let f = force ? findings.first : CrashPrompt.pick(findings, defaults: settings.defaults), let window else { return }
        // One sheet at a time: wait (at most a minute) while the first-launch question is open.
        for _ in 0..<60 where window.attachedSheet != nil { try? await Task.sleep(for: .seconds(1)) }
        guard window.attachedSheet == nil else { return }
        if !force { CrashPrompt.markShown(f, defaults: settings.defaults) }
        let alert = NSAlert()
        alert.messageText = "Lucid quit unexpectedly last time. Help fix it?"
        alert.informativeText = "\u{201C}Report on GitHub\u{201D} opens a pre-filled issue with your Lucid and macOS versions, your Mac model and the crash\u{2019}s technical signature. You see everything on GitHub first, and nothing is sent unless you press Submit there."
        alert.addButton(withTitle: "Report on GitHub\u{2026}")
        alert.addButton(withTitle: "Not now")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            let b = Bundle.main
            NSWorkspace.shared.open(IssueLink.crashURL(for: f, capabilities: Capabilities.current(), version: b.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                                                       build: b.object(forInfoDictionaryKey: "CFBundleVersion") as? String))
        }
    }

    // MARK: Help menu

    func reportAProblem() {
        TelemetryController.shared.feature(.reportProblem)
        let b = Bundle.main
        NSWorkspace.shared.open(IssueLink.url(for: Capabilities.current(), version: b.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                                              build: b.object(forInfoDictionaryKey: "CFBundleVersion") as? String))
    }

    func copyDiagnostics() {
        TelemetryController.shared.feature(.copyDiagnostics)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Capabilities.current().json(), forType: .string)
    }
}
