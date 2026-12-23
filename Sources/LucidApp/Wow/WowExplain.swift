import Foundation
import LucidCore
import LucidDesign
import LucidInsight

/// Which hero a 3D object belongs to. `slot` means what that hero's own hover slot means (cluster, window, memory layer, ...).
enum WowHero: String, CaseIterable {
    case cpu, gpu, memory, storage, network, energy, fans, battery, apps, processes
    var page: ViewKind {
        switch self {
        case .cpu: return .cpu
        case .gpu: return .gpu
        case .memory: return .memory
        case .storage: return .disk
        case .network: return .network
        case .energy: return .energy
        case .fans: return .fans
        case .battery: return .battery
        case .apps: return .apps
        case .processes: return .processes
        }
    }
}

/// What a click on an object found: the hero's slot and, when the object is one process or app, its table row.
struct WowHit: Equatable { var slot: Int; var rowID: String? = nil }

/// The glass popover's content: plain words, every number from the latest sample.
struct WowCard: Equatable {
    var hero: WowHero
    var slot: Int
    var title: String
    var value: String? = nil
    var body: String
    /// One calm sentence about what to do, from the app's own knowledge (StorageAdvice, the KB), nil when there is nothing to say.
    var hint: String? = nil
    /// The matching table row (app / process group id), nil when the object is not one row.
    var rowID: String? = nil
}

/// Plain-word explanations of every 3D object. Pure: the numbers come in as arguments, so each one is unit-tested.
enum WowExplain {
    struct Top: Equatable { var id: String; var name: String; var amount: String }

    // MARK: biggest users (from the snapshot)

    static func topCPU(_ s: Snapshot?) -> Top? {
        guard let g = s?.groups.filter({ ($0.cpuCores ?? 0) > 0.05 }).max(by: { ($0.cpuCores ?? 0) < ($1.cpuCores ?? 0) }) else { return nil }
        return Top(id: g.id, name: g.name, amount: Fmt.cores(g.cpuCores ?? 0))
    }
    static func topMemory(_ s: Snapshot?) -> Top? {
        guard let g = s?.groups.filter({ $0.kind == .app && ($0.footprint ?? 0) > 0 }).max(by: { ($0.footprint ?? 0) < ($1.footprint ?? 0) }) else { return nil }
        return Top(id: g.id, name: g.name, amount: Fmt.bytes(g.footprint ?? 0))
    }
    static func topEnergy(_ s: Snapshot?) -> Top? {
        guard let g = s?.groups.filter({ ($0.energyW ?? 0) > 0.2 }).max(by: { ($0.energyW ?? 0) < ($1.energyW ?? 0) }) else { return nil }
        return Top(id: g.id, name: g.name, amount: Fmt.watts(g.energyW ?? 0))
    }
    static func kbLine(_ g: GroupRecord?) -> String? {
        guard let g, let e = KB.entry(for: g) else { return nil }
        return e.oneLiner.isEmpty ? nil : e.oneLiner
    }
    static func group(_ id: String?, _ s: Snapshot?) -> GroupRecord? { id.flatMap { id in s?.groups.first { $0.id == id } } }
    static func pct(_ f: Double) -> String { "\(Int((min(1, max(0, f)) * 100).rounded())) %" }

    // MARK: CPU

    static func cpuCluster(index: Int, name: String, cores: Int, l2Bytes: Int, load: Double, snapshot: Snapshot?) -> WowCard {
        let n = name.lowercased()
        let role = n.contains("effic") ? "These cores are built for light background work at very little power."
            : (n.contains("super") ? "These are the fastest cores of this chip; heavy, single-threaded work lands here first."
            : (n.contains("perf") ? "These cores take the heavy, sustained work and share it between them." : "A group of cores that share one cache."))
        var body = "\(cores) \(name.lowercased()) cores" + (l2Bytes > 0 ? " share \(CPUTopology.size(l2Bytes)) of L2 cache. " : ". ") + role
        let top = topCPU(snapshot)
        var hint: String?
        if let t = top {
            body += " Right now the biggest CPU user is \(t.name) (\(t.amount))."
            hint = kbLine(group(t.id, snapshot))
        }
        return WowCard(hero: .cpu, slot: index, title: "\(name) cores", value: load < 0.01 ? "idle" : pct(load) + " busy", body: body, hint: hint, rowID: top?.id)
    }

    // MARK: GPU

    static func gpuWindow(index: Int, name: String, percent: Double, isRest: Bool, busy: Double, cores: Int?, appID: String?, why: String?) -> WowCard {
        if isRest {
            return WowCard(hero: .gpu, slot: index, title: "Everything else", value: String(format: "%.0f %%", percent),
                           body: "Apps and system parts that each use too little of the graphics chip to be named. Together they take \(String(format: "%.0f", percent)) % of its time.")
        }
        var body = "\(name) uses \(String(format: "%.0f", percent)) % of the graphics chip's time, out of \(String(format: "%.0f", busy)) % busy in total."
        if let c = cores, c > 0 { body += String(format: " That is about %.1f of its %d cores.", percent / 100 * Double(c), c) }
        return WowCard(hero: .gpu, slot: index, title: name, value: String(format: "%.0f %%", percent), body: body, hint: why, rowID: appID)
    }

    // MARK: memory

    static func memoryLayer(_ cat: MemCat, bytes: UInt64, total: UInt64, swapMiB: Double, pressure: Int, snapshot: Snapshot?) -> WowCard {
        let share = total > 0 ? " (\(pct(Double(bytes) / Double(total))) of \(Fmt.bytes(total)))" : ""
        var body = cat.tip, hint: String?, row: String?
        switch cat {
        case .app:
            if let t = topMemory(snapshot) { body += " The largest is \(t.name) with \(t.amount)."; hint = "Quit \(t.name) if you are done with it; that gives the memory back at once."; row = t.id }
        case .compressed:
            body += " Compressing is cheaper than swapping: it costs a little CPU instead of writing to the SSD."
            if swapMiB >= 1 { hint = "\(Fmt.bytes(UInt64(swapMiB * 1_048_576))) is already swapped to disk; closing apps you do not use is the fix." }
        case .wired:
            body += " Only a restart or quitting the app that asked for it releases wired memory."
        case .cached:
            hint = "Nothing to do: it is released the moment an app needs room."
        case .free:
            if pressure >= 2 { hint = "Almost nothing is free and macOS reports memory pressure; quit apps you do not use." }
        }
        return WowCard(hero: .memory, slot: cat.rawValue, title: cat.title, value: Fmt.bytes(bytes), body: body + share, hint: hint, rowID: row)
    }

    // MARK: storage

    static func storageSegment(kind: SegmentKind, bytes: UInt64, total: UInt64) -> WowCard {
        let share = total > 0 ? " That is \(pct(Double(bytes) / Double(total))) of the disk." : ""
        var body: String, hint: String?
        switch kind {
        case .docker:
            hint = StorageAdvice.line(id: "docker", bytes: bytes)
            body = "Docker keeps every image, container and volume inside one disk file; \(StorageText.size(bytes)) of it is really used.\(share)"
        case .system: body = "macOS itself, its updates, virtual memory (swap) and logs.\(share)"
        case .apps: body = "Applications installed on this Mac.\(share)"
        case .caches: body = "Caches and developer files (Xcode builds, package caches). Apps and Xcode rebuild them when needed.\(share)"; hint = "Safe to clear when you need the room; this app never deletes anything."
        case .clutter: body = "Downloads, the Trash and old backups.\(share)"; hint = "Emptying the Trash and sorting Downloads is the quickest win."
        case .files: body = "Your own files and everything this app could not sort.\(share)"
        case .purgeable: body = "Space macOS can take back by itself (iCloud copies, caches) when it needs room.\(share)"; hint = "Counted as available by macOS; no action needed."
        case .free: body = "Free space.\(share)"
        }
        return WowCard(hero: .storage, slot: StorageDiscMap.kinds.firstIndex(of: kind) ?? 0, title: kind.title, value: StorageText.size(bytes), body: body, hint: hint)
    }

    // MARK: network

    static func networkApp(slot: Int, name: String, down: Double, up: Double, appID: String?, snapshot: Snapshot?) -> WowCard {
        let body = appID == nil ? "Small flows that are not worth naming one by one: \(Fmt.rate(down)) down, \(Fmt.rate(up)) up together."
            : "\(name) is receiving \(Fmt.rate(down)) and sending \(Fmt.rate(up)) right now."
        return WowCard(hero: .network, slot: slot, title: name, value: Fmt.rate(down + up), body: body, hint: kbLine(group(appID, snapshot)), rowID: appID)
    }

    // MARK: energy, fans, battery

    static let energyNames = ["CPU", "GPU", "Neural Engine", "System"]
    static func energyBeam(slot: Int, watts: Double, total: Double, snapshot: Snapshot?) -> WowCard {
        let words = ["The processor cores: the biggest share while you work.", "The graphics chip, which also draws your screen.", "Apple's machine-learning engine; near zero unless an app uses it.", "Everything else: display, memory, SSD, radios, fans."]
        let top = slot == 0 ? topEnergy(snapshot) : nil
        var body = "\(energyNames[min(slot, 3)]) draws \(Fmt.watts(watts)) of the Mac's \(Fmt.watts(total)) (\(pct(total > 0 ? watts / total : 0))). \(words[min(slot, 3)])"
        if let t = top { body += " The app using the most energy is \(t.name) (\(t.amount))." }
        return WowCard(hero: .energy, slot: slot, title: energyNames[min(slot, 3)], value: Fmt.watts(watts), body: body, hint: top.flatMap { kbLine(group($0.id, snapshot)) }, rowID: top?.id)
    }
    static func fan(slot: Int, side: String, rpm: Double, max: Double, effort: Double, dieC: Double?, snapshot: Snapshot?) -> WowCard {
        if slot == 2 {
            let t = dieC.map { String(format: "%.0f °C", $0) } ?? "not readable"
            return WowCard(hero: .fans, slot: 2, title: "CPU die", value: t, body: "The temperature of the processor chip. Fans speed up as it warms; above about 95 °C macOS slows the chip down to protect it.",
                           hint: topCPU(snapshot).map { "The biggest CPU user right now is \($0.name) (\($0.amount))." }, rowID: topCPU(snapshot)?.id)
        }
        let body = rpm < 1 ? "\(side) is switched off: the Mac is cool enough without it." : String(format: "%@ runs at %.0f rpm, %.0f %% of the way from its idle to its top speed of %.0f rpm.", side, rpm, effort * 100, max)
        return WowCard(hero: .fans, slot: slot, title: side, value: rpm < 1 ? "off" : String(format: "%.0f rpm", rpm), body: body,
                       hint: effort > 0.6 ? "Something is working hard. Check the CPU page for the app." : nil)
    }
    static func battery(slot: Int, snapshot b: BatterySnapshot?) -> WowCard {
        guard let b else { return WowCard(hero: .battery, slot: slot, title: "Battery", body: "No battery reading on this Mac.") }
        switch slot {
        case 0:
            let w = b.adapter.map { "\($0.watts) W" }
            return WowCard(hero: .battery, slot: 0, title: "Charger", value: w ?? "unplugged", body: b.externalConnected ? "A \(w ?? "") charger is connected; it powers the Mac first and charges the battery with what is left." : "No charger is connected; the battery is carrying the Mac.")
        case 1:
            let w = b.systemLoadMW.map { Fmt.watts(Double($0) / 1000) }
            return WowCard(hero: .battery, slot: 1, title: "System draw", value: w, body: "What the whole Mac is using right now" + (w.map { ": \($0)." } ?? "."))
        case 2:
            let mw = abs(b.batteryPowerMW ?? (b.voltageMV * b.amperageMA) / 1000)
            let into = b.amperageMA >= 0
            return WowCard(hero: .battery, slot: 2, title: into ? "Into the battery" : "Out of the battery", value: Fmt.watts(Double(mw) / 1000),
                           body: "\(b.percent) % charged. " + (into ? "Power flows into the cells at \(Fmt.watts(Double(mw) / 1000))." : "The cells give \(Fmt.watts(Double(mw) / 1000)) to the Mac."))
        default:
            var h: String? = b.healthPercent.map { "\($0) %" }
            if h == nil, let n = b.nominalCapacityMAh, let d = b.designCapacityMAh, d > 0 { h = "\(Int((Double(n) / Double(d) * 100).rounded())) %" }
            let c = b.cycleCount.map { " after \($0) charge cycles" } ?? ""
            return WowCard(hero: .battery, slot: 3, title: "Health", value: h, body: "How much of its original capacity the battery can still hold\(c).", hint: "Wear is normal; replacement is only worth considering when macOS says Service Recommended.")
        }
    }

    // MARK: apps and processes

    static func appTower(rank: Int, app: APApp, snapshot: Snapshot?) -> WowCard {
        let g = group(app.id, snapshot)
        let body = "\(app.name) holds \(Fmt.bytes(app.mem)) of memory (the tower's footprint) and uses \(Fmt.cores(app.cores)) right now (its height), spread over \(app.procs) process\(app.procs == 1 ? "" : "es"); the small cubes are its helpers."
        return WowCard(hero: .apps, slot: rank, title: app.name, value: Fmt.bytes(app.mem), body: body, hint: kbLine(g) ?? "Quit \(app.name) if you are done with it to free its memory.", rowID: app.id)
    }
    static func processNeedle(slot: Int, proc p: APProc, domain: APDomain?, snapshot: Snapshot?) -> WowCard {
        let kb = KB.index.entry(path: p.path, name: p.name)
        let d = (domain ?? .user).title.lowercased()
        let body = "\(p.name) is one of the \(d) (pid \(p.pid)). It holds \(Fmt.bytes(p.mem)) and uses \(Fmt.cores(p.cpu)); the needle's height is its CPU, the glow its memory."
        return WowCard(hero: .processes, slot: slot, title: p.name, value: Fmt.bytes(p.mem), body: body, hint: kb.flatMap { $0.oneLiner.isEmpty ? nil : $0.oneLiner }, rowID: p.id)
    }
    static func domain(_ d: APDomain, count: Int) -> WowCard {
        let words = ["Background services of macOS, started by launchd for the whole system.", "Helpers that run for your login session: menu-bar items, sync agents, input methods.", "The processes of the apps you opened, including their helpers."]
        return WowCard(hero: .processes, slot: d.rawValue, title: d.title, value: "\(count) processes", body: words[d.rawValue])
    }
}

/// Table row <-> object mapping (pure).
enum WowMap {
    /// The slot whose row id matches (a GPU window, a network flow, an app tower), nil when the row has no object in the picture.
    static func slot(forRow id: String, in ids: [String?]) -> Int? { ids.firstIndex { $0 == id } }
}
