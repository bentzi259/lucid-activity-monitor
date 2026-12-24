import Foundation
import Network
import LucidCore
import LucidShared

/// Runs `/usr/bin/networkQuality -c -M 10` off the main thread and kills it after 20 seconds.
enum SpeedTestRunner {
    static let timeout: TimeInterval = 20

    private final class Box: @unchecked Sendable {
        let lock = NSLock(); var timedOut = false
        func mark() { lock.lock(); timedOut = true; lock.unlock() }
        var didTimeOut: Bool { lock.lock(); defer { lock.unlock() }; return timedOut }
    }

    static func run(executable: String = "/usr/bin/networkQuality", arguments: [String] = ["-c", "-M", "10"], timeout: TimeInterval = SpeedTestRunner.timeout,
                    automatic: Bool) async -> Result<SpeedResult, SpeedError> {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                cont.resume(returning: runBlocking(executable: executable, arguments: arguments, timeout: timeout, automatic: automatic))
            }
        }
    }

    private static func runBlocking(executable: String, arguments: [String], timeout: TimeInterval, automatic: Bool) -> Result<SpeedResult, SpeedError> {
        guard FileManager.default.isExecutableFile(atPath: executable) else { return .failure(.notRun) }
        let p = Process(), out = Pipe(), box = Box()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        p.qualityOfService = .utility
        do { try p.run() } catch { return .failure(.notRun) }
        let pid = p.processIdentifier
        let kill = DispatchWorkItem {
            box.mark()
            if p.isRunning { p.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { if p.isRunning { Darwin.kill(pid, SIGKILL) } }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: kill)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        kill.cancel()
        if box.didTimeOut { return .failure(.timedOut) }
        do { return .success(try NetworkQualityOutput.result(from: data, date: Date(), automatic: automatic)) }
        catch let e as SpeedError { return .failure(e) } catch { return .failure(.unreadable) }
    }
}

/// Bytes moved on all network interfaces since the last call (the 32-bit counters of getifaddrs, wrap-safe).
final class SpeedByteCounters {
    private var last: [String: UInt32] = [:]
    func delta() -> UInt64 {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return 0 }
        defer { freeifaddrs(head) }
        var total: UInt64 = 0
        var cur: [String: UInt32] = [:]
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let a = p {
            defer { p = a.pointee.ifa_next }
            guard let sa = a.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_LINK), a.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                  let raw = a.pointee.ifa_data else { continue }
            let d = raw.assumingMemoryBound(to: if_data.self).pointee
            let name = String(cString: a.pointee.ifa_name)
            let now = d.ifi_ibytes &+ d.ifi_obytes
            cur[name] = now
            if let was = last[name] { total += UInt64(now &- was) }
        }
        last = cur
        return total
    }
}

/// The speed test as the app uses it: the results, the state of a run, and the timer that may start one by itself.
@MainActor @Observable
final class SpeedTestController {
    static let shared = SpeedTestController()

    enum State: Equatable { case idle, running, failed(SpeedError) }
    private(set) var state: State = .idle
    private(set) var results: [SpeedResult] = []
    private(set) var online = true
    /// Hotspot (expensive) or Low Data Mode (constrained): tests do not run by themselves there.
    private(set) var metered = false

    @ObservationIgnored private let store: SpeedResultStore
    @ObservationIgnored let settings: SpeedSettings
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var path = SpeedPathState(satisfied: true, expensive: false, constrained: false, interface: .other)
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var tracker = SpeedQuietTracker()
    @ObservationIgnored private let counters = SpeedByteCounters()
    @ObservationIgnored private var lastCount: Date?
    @ObservationIgnored private var lastPageAttempt: Date?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let battery = BatterySource()

    /// Checks while a test is due; every 15 minutes otherwise.
    static let idleCheck: TimeInterval = 15 * 60, dueCheck: TimeInterval = 30

    init(store: SpeedResultStore = SpeedResultStore(), settings: SpeedSettings = SpeedSettings()) {
        self.store = store; self.settings = settings
        results = store.load()
    }

    var latest: SpeedResult? { results.first }
    var previous: SpeedResult? { results.dropFirst().first }

    /// Diagnostics hook (LUCID_SPEED_FAKE=testing|hotspot|offline|failed): the page's other states, no test.
    func useSampleState(_ name: String) {
        switch name {
        case "testing": state = .running
        case "hotspot": results = []; metered = true
        case "offline": results = []; online = false
        case "failed": state = .failed(.timedOut)
        default: break
        }
    }

    /// Diagnostics hook (LUCID_SPEED_FAKE=1): two made-up results in memory, nothing written to disk, no test.
    func useSampleResults(now: Date = Date()) {
        results = [SpeedResult(date: now.addingTimeInterval(-2 * 3600), downMbps: 393.4, upMbps: 26.9, rpm: 351, baseRttMs: 34, interfaceKind: "wifi", interfaceName: "en0", bytes: 315_240_691, automatic: true),
                   SpeedResult(date: now.addingTimeInterval(-26 * 3600), downMbps: 412.8, upMbps: 31.2, rpm: 540, baseRttMs: 31, interfaceKind: "wifi", interfaceName: "en0", bytes: 331_000_000, automatic: true)]
    }

    // MARK: running

    func runNow(automatic: Bool = false) {
        guard state != .running else { return }
        state = .running
        TelemetryController.shared.feature(automatic ? .speedTestAuto : .speedTestRun)
        if automatic { settings.lastAutoAttempt = Date() }
        task = Task { [weak self] in
            let r = await SpeedTestRunner.run(automatic: automatic)
            guard let self else { return }
            switch r {
            case .success(let res): self.results = self.store.add(res); self.state = .idle
            case .failure(let e): self.state = .failed(e)
            }
            self.rescheduleCheck()
        }
    }

    /// The Network page became visible: start a test when the last one is over an hour old and the line allows it.
    func pageDidOpen(now: Date = Date()) {
        let last = [results.first?.date, lastPageAttempt].compactMap { $0 }.max()
        guard SpeedTestPolicy.shouldRunOnPageOpen(now: now, lastRun: last, path: path, running: state == .running,
                                                  enabled: settings.autoEnabled, diagnostics: Diagnostics.enabled) else { return }
        lastPageAttempt = now   // a failed run is not retried by page opens for an hour; "Try again" is there
        runNow(automatic: false)
    }

    // MARK: the timer

    /// Starts watching the network and the clock. Does nothing in diagnostics runs, so tests and the harness never trigger a test.
    func start() {
        guard !Diagnostics.enabled, timer == nil else { return }
        monitor.pathUpdateHandler = { [weak self] p in
            let kind: SpeedInterface = p.usesInterfaceType(.wifi) ? .wifi : (p.usesInterfaceType(.wiredEthernet) ? .wired : .other)
            let s = SpeedPathState(satisfied: p.status == .satisfied, expensive: p.isExpensive, constrained: p.isConstrained, interface: kind)
            Task { @MainActor in self?.path = s; self?.online = s.satisfied; self?.metered = s.expensive || s.constrained }
        }
        monitor.start(queue: DispatchQueue(label: "lucid.speedtest.path", qos: .utility))
        _ = counters.delta()
        lastCount = Date()
        rescheduleCheck()
    }

    private var lastRunDate: Date? { [results.first?.date, settings.lastAutoAttempt].compactMap { $0 }.max() }
    private var isDue: Bool {
        guard settings.autoEnabled else { return false }
        guard let l = lastRunDate else { return true }
        return l > Date() || Date().timeIntervalSince(l) >= SpeedTestPolicy.minGap
    }

    private func rescheduleCheck() {
        guard !Diagnostics.enabled else { return }
        timer?.invalidate()
        let t = Timer(timeInterval: isDue ? Self.dueCheck : Self.idleCheck, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func check(now: Date = Date()) {
        // read the byte counters only while a test is due: it is the only time "quiet" matters
        if isDue {
            let bytes = counters.delta(), dt = lastCount.map { now.timeIntervalSince($0) } ?? 0
            lastCount = now
            if dt > 0 { tracker.feed(bytesPerSecond: Double(bytes) / dt, at: now) }
        } else { lastCount = nil; tracker = SpeedQuietTracker(); _ = counters.delta() }
        let wasDue = timer.map { $0.timeInterval == Self.dueCheck } ?? false
        if wasDue != isDue { rescheduleCheck() }
        let b = battery?.read()
        let power = SpeedPowerState(onAC: b?.externalConnected ?? true, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        if SpeedTestPolicy.shouldRunAutomatically(now: now, lastRun: lastRunDate, path: path, power: power, quietFor: tracker.quietFor(now: now),
                                                  enabled: settings.autoEnabled, diagnostics: Diagnostics.enabled, running: state == .running) {
            runNow(automatic: true)
        }
    }
}
