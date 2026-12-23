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

    private init() {
        let env = ProcessInfo.processInfo.environment
        // Test runs (diagnostics on) may keep their choice and queue away from the real settings of an installed Lucid.
        let diag = Diagnostics.enabled
        let defaults = diag ? (env["LUCID_REPORTS_SUITE"].flatMap { UserDefaults(suiteName: $0) } ?? .standard) : .standard
        let dir = diag ? (env["LUCID_REPORTS_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? ReportQueue.defaultDir) : ReportQueue.defaultDir
        settings = ReportsSettings(defaults: defaults)
        engine = ReportsEngine(settings: settings, queue: ReportQueue(dir: dir), transport: URLSessionTransport(userAgent: "Lucid"))
    }

    /// After the window is on screen: expected sensors, the hero watchdog hook, the crash-file scan, a periodic send, and the consent sheet.
    func start(window: NSWindow?, forceSheet: Bool) {
        HeroWatchdog.onRecovery = { [weak self] in Task { @MainActor in self?.record(.watchdog) } }
        Task.detached(priority: .utility) { [engine] in
            let expected = SensorWatch.expected(from: Capabilities.current())
            await MainActor.run { ReportsController.shared.sensorWatch = SensorWatch(expected: expected) }
            await engine.scanCrashes()
            await engine.flush()
        }
        let t = Timer(timeInterval: 3600, repeats: true) { [engine] _ in Task { await engine.flush() } }
        RunLoop.main.add(t, forMode: .common); timer = t
        if let window, settings.consent == .undecided, forceSheet || ReportsSettings.isSendingBuild() {
            ConsentSheet.present(on: window, controller: self)
        }
    }

    /// One sampler snapshot (main thread): looks for sensors that stopped answering and for a helper that does not answer.
    func observe(_ s: SystemStats) {
        if var w = sensorWatch {
            let failed = w.observe(present: SensorWatch.present(s))
            sensorWatch = w
            if !failed.isEmpty { record(.sensorFailure, sensors: failed) }
        }
        if helperWatch.observe(s.helper, now: Date()) { record(.helperDown) }
    }

    func record(_ kind: ProblemReport.Kind, sensors: [ProblemReport.Sensor] = []) {
        Task { [engine] in
            await engine.record(kind, sensors: sensors)
            await engine.flush()
        }
    }

    func choose(_ consent: ReportConsent) {
        settings.consent = consent
        if consent == .on { Task { [engine] in await engine.flush() } }
    }

    // MARK: Help menu

    func reportAProblem() {
        let b = Bundle.main
        NSWorkspace.shared.open(IssueLink.url(for: Capabilities.current(), version: b.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                                              build: b.object(forInfoDictionaryKey: "CFBundleVersion") as? String))
    }

    func copyDiagnostics() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Capabilities.current().json(), forType: .string)
    }
}
