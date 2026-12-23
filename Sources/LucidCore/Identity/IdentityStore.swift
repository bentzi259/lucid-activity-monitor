import Foundation

/// One heavy item for the cards: a Claude session (all its pids) or one process.
public struct InsightItem: Sendable, Equatable {
    public var key: String
    public var title: String
    public var bytes: UInt64
    public var text: String
}

/// What the Memory page cards show.
public struct MemoryInsights: Sendable, Equatable {
    public var idle: [InsightItem] = []
    public var growing: [InsightItem] = []
    public var idleBytes: UInt64 { idle.reduce(0) { $0 + $1.bytes } }
}

/// A read-only copy of everything the UI needs: one lock, then plain dictionaries.
public struct IdentityView: Sendable {
    public var generation = 0
    var identities: [Int32: ProcessIdentity] = [:]
    var perPid: [Int32: PidNote] = [:]
    public var insights = MemoryInsights()
    public var docker: DockerReport?
    public init() {}
    /// A view with fixed identities (tests, previews).
    public init(identities: [Int32: ProcessIdentity]) { self.identities = identities }

    struct PidNote: Sendable, Equatable { var idle: IdleInfo?; var growth: Growth? }

    /// The identity of a process, only when it is the process the identity was made for.
    public func identity(pid: Int32, startSec: Int) -> ProcessIdentity? {
        guard let i = identities[pid], i.startSec == startSec else { return nil }
        return i
    }
    public func idle(pid: Int32) -> IdleInfo? { perPid[pid]?.idle }
    public func growth(pid: Int32) -> Growth? { perPid[pid]?.growth }
    public var hasAnything: Bool { !identities.isEmpty }

    /// "idle 120 h \u{00B7} quit frees about 450 MB" and, for a Claude session, how to get it back.
    public func insightText(pid: Int32, identity: ProcessIdentity?, now: Date = Date()) -> String? {
        var parts: [String] = []
        if let i = idle(pid: pid) {
            parts.append(i.headline(now: now))
            parts.append("quit frees about \(IdentityFormat.bytes(i.bytes))")
            if identity?.kind == .claude, ClaudeSessions.resumeFlagVerified { parts.append("the session is saved; resume with claude --resume") }
        }
        if let g = growth(pid: pid) { parts.append(g.text) }
        if let t = identity?.tip { parts.append(t) }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }
}

/// Runs the providers off the main thread, each on its own cadence, and merges what they return.
/// The UI calls `ingest` with every sample (it only keeps the reference) and reads `view()`.
public final class IdentityStore: @unchecked Sendable {
    public static let shared = IdentityStore()

    private let lock = NSLock()
    private var snapshot: Snapshot?
    private var snapshotAt: Date = .distantPast
    private var heavyPageVisible = false
    private var layers: [String: [Int32: ProcessIdentity]] = [:]
    private var order: [String] = []
    private var dockerReport: DockerReport?
    private var current = IdentityView()
    private var generation = 0
    private var started = false
    private var tasks: [Task<Void, Never>] = []
    private var observer: NSObjectProtocol?
    private let tracker = InsightTracker()
    private var lastQuiet: [Int32: InsightTracker.PidInsight] = [:]
    private let providers: [any IdentityProvider]
    /// A snapshot older than this is a hidden window: nothing is read.
    private let freshSeconds: TimeInterval = 8

    public init(providers: [any IdentityProvider]? = nil) {
        // Order = priority: the first provider that knows a pid wins.
        self.providers = providers ?? [ClaudeProvider(), VSCodeProvider(), DockerProvider(), ToolProvider()]
        order = self.providers.map(\.id)
    }

    // MARK: UI side

    /// Every tick from the main thread: keeps the sample (arrays are shared, nothing is copied).
    public func ingest(_ snap: Snapshot) {
        lock.lock(); snapshot = snap; snapshotAt = Date(); lock.unlock()
    }

    /// True while Memory, Apps or Processes is the page.
    public func setHeavyPageVisible(_ v: Bool) {
        lock.lock(); let changed = heavyPageVisible != v; heavyPageVisible = v; lock.unlock()
        if changed && v { wake() }
    }

    public func view() -> IdentityView {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    // MARK: running

    public func start() {
        lock.lock()
        guard !started else { lock.unlock(); return }
        started = true
        lock.unlock()
        Task.detached(priority: .background) { ClaudeSessions.verifyResumeFlag() }
        var newTasks: [Task<Void, Never>] = []
        for p in providers {
            newTasks.append(Task.detached(priority: .utility) { [self] in
                try? await Task.sleep(for: .seconds(1.5))
                while !Task.isCancelled {
                    await runOnce(p)
                    try? await Task.sleep(for: .seconds(p.cadence), tolerance: .seconds(p.cadence * 0.1))   // 10 % slack lets the system batch wake-ups
                }
            })
        }
        newTasks.append(Task.detached(priority: .utility) { [self] in
            try? await Task.sleep(for: .seconds(3))
            while !Task.isCancelled {
                trackOnce()
                try? await Task.sleep(for: .seconds(30), tolerance: .seconds(3))
            }
        })
        let token = NotificationCenter.default.addObserver(forName: IdentitySettings.didChange, object: nil, queue: nil) { [weak self] _ in self?.wake() }
        lock.lock(); tasks = newTasks; observer = token; lock.unlock()
    }

    public func stop() {
        lock.lock()
        let old = tasks, token = observer
        tasks = []; observer = nil; started = false
        lock.unlock()
        for t in old { t.cancel() }
        if let token { NotificationCenter.default.removeObserver(token) }
    }

    /// A setting or the page changed: run the providers again soon instead of at their next cadence.
    private func wake() {
        lock.lock(); let on = started; lock.unlock()
        guard on else { return }
        Task.detached(priority: .utility) { [self] in for p in providers { await runOnce(p) } }
    }

    func context() -> IdentityContext? {
        lock.lock(); defer { lock.unlock() }
        guard let s = snapshot, Date().timeIntervalSince(snapshotAt) < freshSeconds else { return nil }
        return IdentityContext(snapshot: s)
    }

    /// One provider pass (also called by tests).
    func runOnce(_ p: any IdentityProvider) async {
        guard IdentitySettings.isOn(p.setting) else { store(p.id, [:], docker: nil, clearDocker: p.id == "docker"); return }
        let visible = lock.withLock { heavyPageVisible }
        if p.onlyWhileHeavyPageVisible && !visible { return }
        guard let ctx = context() else { return }
        let r = await p.refresh(ctx)
        store(p.id, r.identities, docker: r.docker, clearDocker: p.id == "docker" && r.docker == nil)
    }

    func store(_ id: String, _ identities: [Int32: ProcessIdentity], docker: DockerReport?, clearDocker: Bool) {
        lock.lock()
        let changed = layers[id] != identities || (id == "docker" && dockerReport != docker)
        layers[id] = identities
        if docker != nil { dockerReport = docker } else if clearDocker { dockerReport = nil }
        lock.unlock()
        if changed { rebuild() }
    }

    private func trackOnce() {
        guard let ctx = context() else { return }
        let q = tracker.update(ctx.snapshot.processes, now: ctx.now)
        lock.lock(); lastQuiet = q; lock.unlock()
        rebuild()
    }

    func testSetQuiet(_ q: [Int32: InsightTracker.PidInsight]) { lock.lock(); lastQuiet = q; lock.unlock() }

    /// Merges the layers and recomputes the idle / growth notes. Cheap: runs only when something changed.
    func rebuild() {
        lock.lock()
        let snap = snapshot
        let layers = self.layers
        let quiet = lastQuiet
        let docker = dockerReport
        lock.unlock()

        var merged: [Int32: ProcessIdentity] = [:]
        for id in (order + layers.keys.filter { !order.contains($0) }.sorted()).reversed() {            // lowest priority first, so higher ones overwrite
            for (pid, ident) in layers[id] ?? [:] { merged[pid] = ident }
        }
        // A Claude title keeps the project and branch of the tool layer when its own folder has no repo.
        for (pid, c) in merged where c.kind == .claude && c.branch == nil {
            if let t = layers["tool"]?[pid] { merged[pid]?.branch = t.branch }
        }

        var perPid: [Int32: IdentityView.PidNote] = [:]
        var idleItems: [String: InsightItem] = [:]
        var growItems: [String: InsightItem] = [:]
        let now = Date()
        let own = getuid()
        for p in snap?.processes ?? [] {
            guard let fp = p.footprint, let q = quiet[p.pid] else { continue }
            let ident = merged[p.pid].flatMap { $0.startSec == p.startSec ? $0 : nil }
            var note = IdentityView.PidNote()
            if IdleRule.eligible(path: p.path, uid: p.uid, ownUID: own, named: ident != nil && ident?.kind != .tool && ident?.kind != .docker) {
                let claude = ident?.kind == .claude
                note.idle = IdleRule.evaluate(footprint: fp, claudeStatus: claude ? ident?.status : nil, claudeSince: claude ? ident?.idleSince : nil,
                                              quietSince: q.quietSince, now: now)
            }
            note.growth = q.growth
            guard note.idle != nil || note.growth != nil else { continue }
            perPid[p.pid] = note
            let key = ident?.groupKey ?? "pid:\(p.pid)"
            let title = ident?.title ?? p.name
            if let i = note.idle {
                var it = idleItems[key] ?? InsightItem(key: key, title: title, bytes: 0, text: i.headline(now: now))
                it.bytes += fp; idleItems[key] = it
            }
            if let g = note.growth {
                var it = growItems[key] ?? InsightItem(key: key, title: title, bytes: 0, text: g.text)
                it.bytes += fp; growItems[key] = it
            }
        }
        let ins = MemoryInsights(idle: idleItems.values.sorted { $0.bytes > $1.bytes }, growing: growItems.values.sorted { $0.bytes > $1.bytes })

        lock.lock()
        generation += 1
        var v = IdentityView()
        v.generation = generation
        v.identities = merged
        v.perPid = perPid
        v.insights = ins
        v.docker = docker
        current = v
        lock.unlock()
    }
}
