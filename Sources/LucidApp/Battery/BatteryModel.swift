import Foundation
import Observation
import SwiftUI
import LucidCore
import LucidInsight

/// What the charging card draws. Every property is written only when its value changed, so SwiftUI re-evaluates
/// only the small views that read the property that moved (the percent, the watts row, ...), not the whole card.
@MainActor @Observable
final class ChargingCardModel {
    var has = false
    var pill = ""
    var title = ""
    var sub = ""
    var tone: BatteryTone = .grey
    var percent = 0
    var showBolt = false
    var meter: Double? = nil
    var idleMeter: Double? = nil
    var intake: String? = nil
    var flow: [BatteryFlowItem] = []
    var reasons: [BatteryReasonBox] = []
    var charger: BatteryCharger? = nil
    var health: String? = nil
    var cycles: String? = nil
    var temperature: String? = nil
    /// Full motion only: number transitions, the bolt pulse, the bar growth. Calm and Still change values without animating.
    var rich = false

    func apply(_ c: BatteryCardContent?) {
        guard let c else { set(\.has, false); return }
        set(\.has, true)
        set(\.pill, c.pill); set(\.title, c.title); set(\.sub, c.sub); set(\.tone, c.tone); set(\.percent, c.percent)
        set(\.showBolt, c.showBolt)
        // 0.5% steps: a smaller change would redraw the bar for nothing
        set(\.meter, c.meter.map { (($0 * 200).rounded() / 200) })
        set(\.idleMeter, c.idleMeter.map { (($0 * 200).rounded() / 200) }); set(\.intake, c.intake)
        set(\.flow, c.flow); set(\.reasons, c.reasons); set(\.charger, c.charger)
        set(\.health, c.health); set(\.cycles, c.cycles); set(\.temperature, c.temperature)
    }

    private func set<V: Equatable>(_ kp: ReferenceWritableKeyPath<ChargingCardModel, V>, _ v: V) {
        if self[keyPath: kp] != v { self[keyPath: kp] = v }
    }
}

/// One app's share of the energy used while on battery.
struct BatteryAppUse: Equatable, Identifiable {
    var id: String { name }
    let name: String
    let wattHours: Double
}

/// The battery feature's state: card content, 24 h history, chargers seen, energy per app while unplugged, events.
/// Fed by the shell with every sample (`ingest`), whichever page is shown.
@MainActor @Observable
final class BatteryModel {
    static let shared = BatteryModel()

    /// This Mac has a battery (known after the first sample). False on a desktop: no card, no sidebar row.
    private(set) var hasBattery = false
    let card = ChargingCardModel()
    private(set) var history = BatteryHistory()
    private(set) var chargers = ChargerLog()
    private(set) var topApps: [BatteryAppUse] = []
    private(set) var latest: BatterySnapshot?
    private(set) var content: BatteryCardContent?
    /// The smoothed telemetry the card and the hero draw from.
    private(set) var power: SmoothedPower?
    @ObservationIgnored let heroScene = BatteryScene()
    /// Sidebar value text and symbol.
    private(set) var sidebarValue = ""
    private(set) var sidebarSymbol = "battery.100percent"
    /// Energy ledger covers the current or last unplugged period (reset when the charger is pulled).
    private(set) var onBatterySince: Date?

    /// Called once per event ("Charger connected: ...", "Unplugged at 66%", "Charging slowed by heat"), on the main actor.
    /// The Overview wires this into its event log.
    @ObservationIgnored var onEvent: ((BatteryEvent) -> Void)?

    @ObservationIgnored private var detector = BatteryEventDetector()
    @ObservationIgnored private var ledger = BatteryEnergyLedger()
    @ObservationIgnored private var smoother = PowerSmoother()
    @ObservationIgnored private var tracker = ChargeCauseTracker()
    @ObservationIgnored private var userHistory: [[String: Double]] = []
    @ObservationIgnored private var lastGroupsAt: Date?
    @ObservationIgnored private var lastNs: UInt64 = 0
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var lastSave = Date()
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private let store: URL

    /// Cheap check used before the first sample (menu building): does this Mac have an AppleSmartBattery?
    static let machineHasBattery: Bool = BatterySource() != nil

    /// `store` is where history and chargers are kept (tests pass a temporary file).
    init(store override: URL? = nil) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        store = override ?? base.appendingPathComponent("Lucid/battery.json")
        load()
        NotificationCenter.default.addObserver(forName: MotionSetting.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyMotion() }
        }
        applyMotion()
    }

    private func applyMotion() { card.rich = MotionSetting.effective == .full }

    // MARK: ingest

    func ingest(_ snap: Snapshot) {
        ingest(battery: snap.system.battery, timestampNs: snap.timestampNs, groups: snap.groups)
    }

    /// Battery-only feed for a hidden window (no process data is sampled then): card, history, chargers and events
    /// keep running; the per-app energy ledger just does not grow for that time.
    func ingestBatteryOnly(_ b: BatterySnapshot?) {
        ingest(battery: b, timestampNs: nil, groups: [])
    }

    func ingest(battery: BatterySnapshot?, timestampNs: UInt64?, groups: [GroupRecord]) {
        guard let b = battery else {
            smoother.reset(); tracker = ChargeCauseTracker(); userHistory = []
            if hasBattery { hasBattery = false; card.apply(nil); latest = nil; power = nil; heroScene.apply(nil, power: nil, state: nil) }
            return
        }
        let now = Date()
        if !hasBattery { hasBattery = true }
        let wasPlugged = latest?.externalConnected
        latest = b

        for e in detector.ingest(b, at: now) {
            if e.kind == .unplugged { ledger.reset(); onBatterySince = now }
            onEvent?(e)
        }
        if wasPlugged == nil, !b.externalConnected, onBatterySince == nil { onBatterySince = now }

        // energy per app while unplugged
        // (no timestamp = a battery-only tick: no interval to charge to the apps, and the next full sample starts fresh)
        let ts = timestampNs ?? 0
        let dt = lastNs == 0 || ts <= lastNs ? 0 : Double(ts - lastNs) / 1e9
        lastNs = ts
        var biggest: (name: String, watts: Double)?
        if !b.externalConnected {
            for g in groups where g.kind == .app {
                guard let w = g.energyW else { continue }
                ledger.add(app: g.name, watts: w, seconds: min(dt, 10))
                if w > (biggest?.watts ?? 0) { biggest = (g.name, w) }
            }
        }

        // Smoothed power, the apps using the most now (plugged in; mean of the last 3 samples), and the debounced cause.
        if !b.externalConnected { smoother.reset(); userHistory = [] }
        let power = smoother.ingest(b, at: now)
        if power != self.power { self.power = power }
        if b.externalConnected, timestampNs != nil {
            var m: [String: Double] = [:]
            for g in groups where g.kind == .app { if let w = g.energyW, w > 0 { m[g.name] = w } }
            userHistory.append(m); if userHistory.count > 3 { userHistory.removeFirst() }
            lastGroupsAt = now
        }
        var users: [PowerUser] = []
        if b.externalConnected, let t = lastGroupsAt, now.timeIntervalSince(t) < 10 {
            let names = Set(userHistory.flatMap { $0.keys })
            users = names.map { n in PowerUser(name: n, watts: userHistory.reduce(0) { $0 + ($1[n] ?? 0) } / Double(userHistory.count)) }
                .sorted { $0.watts != $1.watts ? $0.watts > $1.watts : $0.name < $1.name }
            users = Array(users.prefix(3))
        }
        let heat = detector.heatSlowedNow(at: now)
        let st = BatteryRules.state(b)
        let rawCause = ChargeDiagnosis.cause(b, power: power, heatNow: heat, previous: tracker.shown)
        let cause = tracker.update(raw: rawCause, active: st.isCharging || st == .pluggedDraining || st == .onHold)
        let c = BatteryPresenter.content(b, heatSlowedNow: heat, biggestUser: biggest, power: power, topUsers: users, cause: cause)
        content = c
        card.apply(c)
        heroScene.apply(b, power: power, state: st)
        let v = BatteryText.sidebar(b), s = BatteryText.symbol(b)
        if v != sidebarValue { sidebarValue = v }
        if s != sidebarSymbol { sidebarSymbol = s }

        // history and chargers: the page redraws at most once a minute
        let t = now.timeIntervalSince1970
        // Both are @Observable properties: they notify on every mutating call, even one that changes nothing.
        // Work on a copy and assign it back only when it changed, so the page redraws at most once a minute.
        if let a = b.adapter, b.externalConnected {
            var c = chargers
            if c.seen(a, at: t) { chargers = c; dirty = true }
        }
        var h = history
        let before = h.points.count
        let added = h.add(t: t, percent: b.percent, plugged: b.externalConnected)
        if added || h.points.count != before { history = h }
        if added { dirty = true }
        ticks += 1
        if ticks % 5 == 1 || added {
            let top = ledger.top(6).map { BatteryAppUse(name: $0.name, wattHours: $0.wattHours) }
            if top != topApps { topApps = top }
        }
        if dirty, now.timeIntervalSince(lastSave) >= 300 { save() }
    }

    /// Writes history and chargers (called every 5 minutes and when the app quits).
    func save() {
        lastSave = Date(); dirty = false
        struct Saved: Codable { var history: BatteryHistory; var chargers: ChargerLog }
        guard let d = try? JSONEncoder().encode(Saved(history: history, chargers: chargers)) else { return }
        try? FileManager.default.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: store, options: .atomic)
    }

    private func load() {
        struct Saved: Codable { var history: BatteryHistory; var chargers: ChargerLog }
        guard let d = try? Data(contentsOf: store), let s = try? JSONDecoder().decode(Saved.self, from: d) else { return }
        // drop points older than 24 h or from the future (add() prunes on the next call; do it now so the chart is right at launch)
        history = s.history.trimmed(now: Date().timeIntervalSince1970); chargers = s.chargers
    }
}
