import Foundation
import LucidShared

public enum TransportResult: Equatable, Sendable { case status(Int), failure }

public protocol ReportTransport: Sendable {
    func post(_ body: Data, to url: URL) async -> TransportResult
}

/// HTTPS POST with no cookies, no cache, no redirects, no credentials.
public struct URLSessionTransport: ReportTransport {
    public var userAgent: String
    public init(userAgent: String = "Lucid") { self.userAgent = userAgent }
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
    public func post(_ body: Data, to url: URL) async -> TransportResult {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20; cfg.timeoutIntervalForResource = 30
        cfg.httpCookieStorage = nil; cfg.urlCache = nil; cfg.httpShouldSetCookies = false
        let session = URLSession(configuration: cfg, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = body
        guard let (_, resp) = try? await session.data(for: req), let http = resp as? HTTPURLResponse else { return .failure }
        return .status(http.statusCode)
    }
}

/// Persistent sending state (`state.json` next to the queue).
public struct SenderState: Codable, Equatable, Sendable {
    public var stopped = false          // the relay answered 410: never send again
    public var day = ""                 // UTC yyyy-MM-dd of `sentToday`
    public var sentToday = 0
    public var failures = 0
    public var nextAttempt: Double = 0  // unix seconds
    public init() {}
}

/// Decides when a queued report may be sent and sends it. Pure policy; the network is the injected transport.
public struct ReportSender: Sendable {
    public static let maxPerDay = 3
    public static let backoffBase: Double = 60
    public static let backoffMax: Double = 6 * 3600
    /// The relay rejects a timestamp more than 2 days off; older reports are dropped instead of sent.
    public static let maxSendAge: Double = 1.5 * 86_400

    public enum Outcome: Equatable, Sendable {
        case notAllowed(String), nothingToSend, waiting, dailyLimit, sent, dropped, retryLater, stopped
    }

    let settings: ReportsSettings
    let queue: ReportQueue
    let transport: ReportTransport
    let sendingBuild: Bool

    public init(settings: ReportsSettings, queue: ReportQueue, transport: ReportTransport, sendingBuild: Bool) {
        self.settings = settings; self.queue = queue; self.transport = transport; self.sendingBuild = sendingBuild
    }

    private var stateURL: URL { queue.dir.appendingPathComponent("state.json") }
    public func loadState() -> SenderState { (try? Data(contentsOf: stateURL)).flatMap { try? JSONDecoder().decode(SenderState.self, from: $0) } ?? SenderState() }
    func save(_ s: SenderState) { try? FileManager.default.createDirectory(at: queue.dir, withIntermediateDirectories: true); try? JSONEncoder().encode(s).write(to: stateURL, options: .atomic) }

    static func utcDay(_ d: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(identifier: "UTC")!, from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    /// Why nothing may be sent right now, nil when sending is allowed. Consent first: before an answer, or after "Don't send", nothing leaves.
    public func blocker() -> String? {
        guard settings.consent == .on else { return settings.consent == .off ? "reports are turned off" : "no choice made yet" }
        guard sendingBuild else { return "development build" }
        guard !settings.isPlaceholderRelay, settings.endpoint != nil else { return "relay not set up" }
        if loadState().stopped { return "relay switched off" }
        return nil
    }

    /// Tries to send the oldest queued report once.
    public func sendNext(now: Date = Date()) async -> Outcome {
        if let b = blocker() { return loadState().stopped && settings.consent == .on && sendingBuild ? .stopped : .notAllowed(b) }
        var st = loadState()
        let today = Self.utcDay(now)
        if st.day != today { st.day = today; st.sentToday = 0 }
        if st.sentToday >= Self.maxPerDay { save(st); return .dailyLimit }
        if now.timeIntervalSince1970 < st.nextAttempt { return .waiting }
        queue.prune(now: now)
        guard let item = queue.items().first, let url = settings.endpoint else { return .nothingToSend }
        let nowSec = Int(now.timeIntervalSince1970)
        if Double(nowSec - item.report.timestamp) > Self.maxSendAge || ReportValidator.problem(item.report, now: nowSec) != nil {
            queue.remove(item); return .dropped   // too old for the relay, or not valid: it could never be accepted
        }
        switch await transport.post(item.report.body(), to: url) {
        case .status(let code) where (200..<300).contains(code):
            queue.remove(item); st.sentToday += 1; st.failures = 0; st.nextAttempt = 0; save(st); return .sent
        case .status(410):
            st.stopped = true; save(st); queue.clearAll(); return .stopped
        case .status(let code) where [400, 413, 422].contains(code):
            queue.remove(item); return .dropped
        default:    // 429, 5xx, other codes, no network
            st.failures += 1
            LucidLog.warning(.reportSendFailed, in: .reports, "attempt \(st.failures)")
            st.nextAttempt = now.timeIntervalSince1970 + min(Self.backoffMax, Self.backoffBase * pow(2, Double(st.failures - 1)))
            save(st); return .retryLater
        }
    }
}
