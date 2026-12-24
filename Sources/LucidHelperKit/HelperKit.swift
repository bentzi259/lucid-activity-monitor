import Foundation
import ServiceManagement
import LucidShared
import LucidCore

/// Registration of the root helper through SMAppService. Works only from the installed app bundle.
public enum HelperInstaller {
    public static var service: SMAppService { SMAppService.daemon(plistName: LucidIDs.helperPlistName) }

    public static func statusText() -> String {
        switch service.status {
        case .notRegistered: return "notRegistered"
        case .enabled: return "enabled"
        case .requiresApproval: return "requiresApproval"
        case .notFound: return "notFound"
        @unknown default: return "unknown(\(service.status.rawValue))"
        }
    }

    /// True only when the running app is the installed one. The helper accepts a client only at that path,
    /// so a helper registered for a copy anywhere else could never answer and would only leave a dead Login Items entry.
    public static func runsFromApplications(bundlePath: String = Bundle.main.bundleURL.resolvingSymlinksInPath().path) -> Bool {
        bundlePath == LucidIDs.installedAppPath
    }

    /// True when Gatekeeper started a quarantined copy from a random read-only folder (App Translocation),
    /// which happens on the first open of a downloaded app. Quitting and reopening from Applications fixes it.
    public static func isTranslocated(bundlePath: String = Bundle.main.bundleURL.path) -> Bool {
        bundlePath.contains("/AppTranslocation/")
    }

    public enum RegisterError: Error, CustomStringConvertible {
        case notInApplications(String)
        public var description: String {
            switch self {
            case .notInApplications(let p): return "Lucid must be in /Applications to use the helper (running from \(p)). Move it there and try again."
            }
        }
    }

    public static func register() throws {
        let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        guard runsFromApplications(bundlePath: path) else { throw RegisterError.notInApplications(path) }
        try service.register()
    }
    public static func unregister() throws { try service.unregister() }
    public static func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}

public enum HelperClientError: Error, CustomStringConvertible {
    case timeout(String)
    case connection(String)
    case remote(String)
    public var description: String {
        switch self {
        case .timeout(let s): return "timeout: \(s)"
        case .connection(let s): return "connection: \(s)"
        case .remote(let s): return "helper error: \(s)"
        }
    }
}

/// Resumes a continuation once, whichever of reply / error / timeout comes first.
private final class Once<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<T, Error>?
    init(_ c: CheckedContinuation<T, Error>) { cont = c }
    func finish(_ r: Result<T, Error>) {
        lock.lock(); let c = cont; cont = nil; lock.unlock()
        c?.resume(with: r)
    }
}

/// XPC client of the root helper. Implements `PrivilegedSource` (what the sampler merges) and
/// `HelperHealthReporting` (what the UI shows when the helper is off or not answering).
///
/// - One persistent connection; interruption and invalidation drop it, the next call reconnects.
/// - `latest()` starts at most one `sampleAll` per call, waits at most `freshWait` for it, and returns the
///   last snapshot while it is younger than `maxAge` (the sampler is never blocked longer than `freshWait`).
/// - After a failure the next attempt waits 1, 2, 4 ... up to 15 seconds.
public final class HelperClient: PrivilegedSource, HelperHealthReporting, PrivilegedPrefetching, PrivilegedFresh, @unchecked Sendable {
    private let lock = NSLock()
    private var conn: NSXPCConnection?
    public let timeout: TimeInterval
    /// false only for the non-root dry run (LaunchAgent in the user domain; env LUCID_HELPER_USER_DOMAIN=1).
    private let privileged: Bool

    // State under `lock`.
    private var last: HelperSnapshot?
    private var lastAtNs: UInt64 = 0           // when the last snapshot arrived
    private var inFlight = false
    private(set) var failures = 0
    private(set) var nextAttemptNs: UInt64 = 0
    private(set) var lastSuccessNs: UInt64 = 0
    private var firstAttemptNs: UInt64 = 0
    private var version: String?
    private var statusCache: (SMAppService.Status, UInt64)?

    /// Longest a `latest()` call waits for a fresh snapshot.
    public let freshWait: TimeInterval
    /// A snapshot older than this is not returned any more.
    public let maxAge: TimeInterval
    /// Snapshots younger than this are returned by `latest()` without waiting.
    /// With prefetchAge 1.5 the helper is asked every 2 s; the sampler keeps the last rates in between.
    /// Measured: one fetch + decode of ~800 processes costs about 1.5-2 ms of app CPU.
    /// Settable after start (the app lowers it at a slow tick); guarded by the lock.
    public var reuseAge: TimeInterval {
        get { lock.lock(); defer { lock.unlock() }; return reuseAgeStore }
        set { lock.lock(); reuseAgeStore = newValue; lock.unlock() }
    }
    private var reuseAgeStore: TimeInterval
    /// `prefetch()` starts a new fetch when the snapshot is older than this.
    public let prefetchAge: TimeInterval

    private let machService: String
    /// Clock in ns; tests pass a fake one.
    private let clock: @Sendable () -> UInt64

    /// `machService` is only changed by tests that simulate a helper that does not answer.
    public init(timeout: TimeInterval = 2, machService: String = LucidIDs.helperMachService,
                freshWait: TimeInterval = 0.15, maxAge: TimeInterval = 5, reuseAge: TimeInterval = 2.5, prefetchAge: TimeInterval = 1.5,
                clock: @escaping @Sendable () -> UInt64 = { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }) {
        self.timeout = timeout
        self.machService = machService
        self.freshWait = freshWait
        self.maxAge = maxAge
        self.reuseAgeStore = reuseAge
        self.prefetchAge = prefetchAge
        self.clock = clock
        self.privileged = ProcessInfo.processInfo.environment["LUCID_HELPER_USER_DOMAIN"] != "1"   // a test hook: gone unless diagnostics are on
    }

    private func nowNs() -> UInt64 { clock() }

    private func connection() -> NSXPCConnection {
        lock.lock(); defer { lock.unlock() }
        if let c = conn { return c }
        let c = NSXPCConnection(machServiceName: machService, options: privileged ? .privileged : [])
        c.remoteObjectInterface = NSXPCInterface(with: LucidHelperProtocol.self)
        c.interruptionHandler = { [weak self, weak c] in if let c { self?.drop(c) } }
        c.invalidationHandler = { [weak self, weak c] in if let c { self?.drop(c) } }
        c.resume()
        conn = c
        return c
    }

    /// Forgets `c` only while it is still the current connection: a late handler of an old connection
    /// must not drop a newer, healthy one.
    private func drop(_ c: NSXPCConnection) { lock.lock(); if conn === c { conn = nil }; lock.unlock() }

    public func invalidate() { lock.lock(); let c = conn; conn = nil; lock.unlock(); c?.invalidate() }

    private func call<T: Sendable>(_ what: String, timeout: TimeInterval, _ body: @escaping @Sendable (LucidHelperProtocol, Once<T>) -> Void) async throws -> T {
        let c = connection()
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, Error>) in
            let once = Once<T>(cont)
            let proxy = c.remoteObjectProxyWithErrorHandler { err in
                once.finish(.failure(HelperClientError.connection("\(err)")))
            } as! LucidHelperProtocol
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                once.finish(.failure(HelperClientError.timeout("\(what) after \(timeout)s")))
            }
            body(proxy, once)
        }
    }

    public func ping() async throws -> String {
        try await call("ping", timeout: timeout) { p, once in p.ping { once.finish(.success($0)) } }
    }

    public func sampleAll() async throws -> HelperSnapshot {
        try await sampleAll(timeout: timeout)
    }

    private func sampleAll(timeout: TimeInterval) async throws -> HelperSnapshot {
        let data: Data = try await call("sampleAll", timeout: timeout) { p, once in
            p.sampleAll { d, e in
                if let d { once.finish(.success(d)) }
                else { once.finish(.failure(HelperClientError.remote(e ?? "no data"))) }
            }
        }
        return try Self.decode(data)
    }

    /// Parses the helper's binary plist without Codable (measured on 800 samples: 1.5 ms vs 2.8 ms for
    /// PropertyListDecoder). The format is the synthesized Codable encoding of HelperSnapshot: keys are the
    /// property names; nil optionals are absent.
    static func decode(_ data: Data) throws -> HelperSnapshot {
        guard let root = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? NSDictionary,
              let arr = root["samples"] as? NSArray else { throw HelperClientError.remote("bad reply") }
        @inline(__always) func u(_ d: NSDictionary, _ k: String) -> UInt64? { (d[k] as? NSNumber)?.uint64Value }
        var samples: [ProcSample] = []
        samples.reserveCapacity(arr.count)
        for case let d as NSDictionary in arr {
            guard let pid = (d["pid"] as? NSNumber)?.int32Value else { continue }
            var s = ProcSample(pid: pid)
            s.physFootprint = u(d, "physFootprint")
            s.cpuTimeNs = u(d, "cpuTimeNs")
            s.energyNJ = u(d, "energyNJ")
            s.diskBytesRead = u(d, "diskBytesRead")
            s.diskBytesWritten = u(d, "diskBytesWritten")
            s.idleWakeups = u(d, "idleWakeups")
            s.interruptWakeups = u(d, "interruptWakeups")
            samples.append(s)
        }
        return HelperSnapshot(takenAtNs: (root["takenAtNs"] as? NSNumber)?.uint64Value ?? 0,
                              helperUID: (root["helperUID"] as? NSNumber)?.uint32Value ?? UInt32.max,
                              samples: samples)
    }

    // MARK: PrivilegedSource

    private func serviceStatus() -> SMAppService.Status {
        let now = nowNs()
        lock.lock()
        // A helper that answered in the last 10 s is enabled: skip the SMAppService query (~5 ms of CPU each).
        if lastSuccessNs != 0, now &- lastSuccessNs < 10_000_000_000 { lock.unlock(); return .enabled }
        if let (st, at) = statusCache, now &- at < 10_000_000_000 { lock.unlock(); return st }
        lock.unlock()
        var st = HelperInstaller.service.status
        // The fallback install (scripts/install-helper-sudo.sh) is a classic LaunchDaemon that SMAppService does not know:
        // treat it as enabled, so the app asks it (the ping then tells running from not answering).
        if st != .enabled, FileManager.default.fileExists(atPath: "/Library/LaunchDaemons/\(LucidIDs.helperMachService).plist") { st = .enabled }
        lock.lock(); statusCache = (st, now); lock.unlock()
        return st
    }

    private func locked<R>(_ body: () -> R) -> R { lock.lock(); defer { lock.unlock() }; return body() }

    func recordSuccess(_ snap: HelperSnapshot) -> Bool {
        locked {
            last = snap; lastAtNs = nowNs(); lastSuccessNs = lastAtNs
            failures = 0; nextAttemptNs = 0; inFlight = false
            return version == nil
        }
    }

    func recordFailure() {
        locked {
            failures += 1
            let backoff = min(15.0, Double(1 << min(failures - 1, 4)))
            nextAttemptNs = nowNs() + UInt64(backoff * 1e9)
            inFlight = false
        }
    }

    /// Claims the fetch slot. nil: a fetch already runs. false: backoff, none started. true: claimed.
    func claimFetch(now: UInt64) -> Bool? {
        locked {
            if inFlight { return nil }
            if now < nextAttemptNs { return false }
            inFlight = true
            if firstAttemptNs == 0 { firstAttemptNs = now }
            return true
        }
    }

    /// Starts one background fetch when none runs and the backoff allows it. Returns true when a fetch is running.
    @discardableResult
    private func startFetchIfDue(now: UInt64) -> Bool {
        guard let claimed = claimFetch(now: now) else { return true }
        guard claimed else { return false }
        let t = timeout
        Task.detached { [self] in
            do {
                let snap = try await sampleAll(timeout: t)
                if recordSuccess(snap), let ping = try? await self.ping() {
                    locked { version = ping.components(separatedBy: "version=").last ?? ping }
                }
            } catch {
                LucidLog.warning(.helperXPCError, in: .helper, "\(error)")
                invalidate()   // also releases the resumed connection: a hung helper must not leak one per attempt
                recordFailure()
            }
        }
        return true
    }

    func cacheState(now: UInt64) -> (snap: HelperSnapshot?, age: Double) {
        locked { (last, lastAtNs == 0 ? Double.infinity : Double(now &- lastAtNs) / 1e9) }
    }

    private func fetching() -> Bool { locked { inFlight } }

    public func prefetch() {
        guard serviceStatus() == .enabled else { return }
        let now = nowNs()
        let c = cacheState(now: now)
        if c.snap == nil || c.age >= prefetchAge { startFetchIfDue(now: now) }
    }

    /// Waits up to `budget` seconds for a snapshot that arrives after this call started.
    private func waitForNewer(than start: UInt64, budget: TimeInterval) async {
        let deadline = start + UInt64(budget * 1e9)
        while nowNs() < deadline {
            if locked({ lastAtNs > start }) { return }
            if !fetching() && !startFetchIfDue(now: nowNs()) { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    public func latest() async -> HelperSnapshot? {
        guard serviceStatus() == .enabled else { return nil }
        let now = nowNs()
        let c = cacheState(now: now)
        if let snap = c.snap, c.age < reuseAge { return snap }
        // No snapshot yet (or too old): wait a bounded time for a new one.
        await waitForNewer(than: now, budget: c.snap == nil ? 0.5 : freshWait)
        let f = cacheState(now: nowNs())
        return f.age < maxAge ? f.snap : nil
    }

    public func fresh() async -> HelperSnapshot? {
        guard serviceStatus() == .enabled else { return nil }
        let now = nowNs()
        await waitForNewer(than: now, budget: freshWait)
        let f = cacheState(now: nowNs())
        return locked({ lastAtNs > now }) ? f.snap : nil
    }

    // MARK: HelperHealthReporting

    func healthNow(status: SMAppService.Status) -> HelperHealth {
        switch status {
        case .notRegistered, .notFound: return .notRegistered
        case .requiresApproval: return .needsApproval
        case .enabled:
            let now = nowNs()
            return locked {
                if lastSuccessNs != 0, Double(now &- lastSuccessNs) / 1e9 < 5 { return .running(version: version ?? LucidIDs.helperVersion) }
                // Enabled but no answer: after a helper file change macOS kills it while the status still says enabled.
                return failures >= 2 ? .enabledNotAnswering : .unknown
            }
        @unknown default: return .unknown
        }
    }

    public func helperHealth() async -> HelperHealth { healthNow(status: serviceStatus()) }
}

/// The one place where the app shell gets the helper source.
public enum PrivilegedSourceFactory {
    /// A helper client when running as the installed app bundle (the helper accepts only that app),
    /// otherwise nil (tools, tests, `swift run`).
    public static func make() -> (any PrivilegedSource)? {
        guard Bundle.main.bundleIdentifier == LucidIDs.appBundleID else { return nil }
        return HelperClient()
    }
}
