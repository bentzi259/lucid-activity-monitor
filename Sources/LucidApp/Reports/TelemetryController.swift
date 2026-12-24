import AppKit
import Darwin
import LucidCore
import LucidDesign
import LucidReports
import LucidShared

/// The app's side of anonymous usage statistics (docs/PRIVACY.md): owns the engine, records the daily ping, page views and feature use,
/// counts `LucidLog` warnings and errors, measures a few performance buckets, and sends in batches every hour and at quit.
/// Nothing is recorded in diagnostics / test runs, and nothing is sent before the first-launch answer, with a switch off, or to the placeholder relay.
@MainActor
final class TelemetryController {
    static let shared = TelemetryController()

    let engine: TelemetryEngine
    private var timer: Timer?
    private var helper: Telemetry.Helper?
    private var dailyFallback: DispatchWorkItem?
    private var started = false

    private init() {
        // Same defaults as the reports (test runs may use their own suite).
        TelemetrySettings.current = TelemetrySettings(defaults: ReportsController.shared.settings.defaults)
        let env = ProcessInfo.processInfo.environment
        let dir = Diagnostics.enabled ? (env["LUCID_TELEMETRY_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? TelemetryStore.defaultDir) : TelemetryStore.defaultDir
        engine = TelemetryEngine(store: TelemetryStore(dir: dir), settings: .current)
    }

    func start() {
        guard !started else { return }
        started = true
        engine.attachLog()
        // The daily ping needs the helper state; if no sample has told it after 30 s, it goes out as "unknown".
        let w = DispatchWorkItem { [weak self] in self?.recordDaily(helper: .unknown) }
        dailyFallback = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: w)
        // Hourly batch; a performance sample once the app has settled.
        let t = Timer(timeInterval: 3600, repeats: true) { [engine] _ in Task.detached { await engine.flush() } }
        RunLoop.main.add(t, forMode: .common); timer = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in self?.recordPerf() }
        Task.detached(priority: .utility) { [engine] in await engine.flush() }
    }

    /// The first sample that knows the helper state completes the daily ping.
    func observe(helper h: HelperHealth) {
        guard helper == nil, h != .unknown else { return }
        let m: Telemetry.Helper
        switch h {
        case .running: m = .running
        case .notRegistered: m = .notRegistered
        case .needsApproval: m = .needsApproval
        case .enabledNotAnswering: m = .notAnswering
        case .unknown: m = .unknown
        }
        recordDaily(helper: m)
    }

    private func recordDaily(helper h: Telemetry.Helper) {
        guard helper == nil else { return }
        helper = h
        dailyFallback?.cancel()
        let motion = Telemetry.Motion(rawValue: MotionSetting.current.rawValue) ?? .full
        let picture = Telemetry.Picture(rawValue: OverviewPicture.current.rawValue) ?? .neuralCosmos
        let appearance = Telemetry.Appearance(rawValue: AppearanceSetting.resolve(stored: UserDefaults.standard.string(forKey: AppearanceSetting.key)).rawValue) ?? .system
        engine.recordDaily(helper: h, motion: motion, picture: picture, appearance: appearance)
    }

    func page(_ kind: ViewKind) { if let p = Telemetry.Page(rawValue: kind.rawValue) { engine.page(p) } }
    func settingsOpened() { engine.page(.settings); engine.feature(.settingsOpened) }
    func feature(_ f: Telemetry.Feature) { engine.feature(f) }

    /// Launch time (process start to now) and the peak memory so far, as buckets. Frame-drop rate is not measured yet.
    private func recordPerf() {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) { p in p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } } == 0
        let peakMB = ok ? Double(info.ri_lifetime_max_phys_footprint) / 1_048_576 : nil
        engine.recordPerf(launchMs: launchMilliseconds, frameDropPercent: nil, memoryMB: peakMB)
    }

    /// Time from process start to the first window, measured once at launch by `markWindowShown`.
    private var launchMilliseconds: Double?
    func markWindowShown() {
        var kp = kinfo_proc(); var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0 else { return }
        let start = Double(kp.kp_proc.p_un.__p_starttime.tv_sec) + Double(kp.kp_proc.p_un.__p_starttime.tv_usec) / 1e6
        launchMilliseconds = max(0, (Date().timeIntervalSince1970 - start) * 1000)
    }

    /// At quit: a short last send (the process ends soon after, so this waits at most 2 s).
    func flushAtQuit() {
        guard !Diagnostics.enabled || ReportsSettings.localRelayOverride() != nil else { return }
        let sem = DispatchSemaphore(value: 0)
        Task.detached { [engine] in await engine.flush(); sem.signal() }
        _ = sem.wait(timeout: .now() + 2)
    }
}
