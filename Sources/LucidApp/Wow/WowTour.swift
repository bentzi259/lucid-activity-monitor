import AppKit
import SwiftUI
import LucidCore
import LucidDesign
import LucidInsight

/// "Why is my Mac slow?" as a guided tour: the finding(s) of the existing diagnosis are mapped to objects of the matching hero; the tour lights
/// them one after another (everything else dims) and ends with an answer card whose buttons are the existing actions.

enum WowAction: Equatable {
    case quit(id: String, name: String)
    case show(id: String, name: String)
    case loginItems
    case details
    var title: String {
        switch self {
        case .quit(_, let n): return "Quit \(n)"
        case .show(_, let n): return "Show \(n)"
        case .loginItems: return "Open Login Items"
        case .details: return "All details"
        }
    }
}

struct WowTourStep: Equatable { var findingID: String; var hero: WowHero; var slots: [Int] }

struct WowTourPlan: Equatable {
    var page: ViewKind?
    var hero: WowHero?
    var steps: [WowTourStep]
    var title: String
    var detail: String
    var advice: [String]
    var more: Int
    var severity: Severity
    var actions: [WowAction]
    /// The objects in lighting order (a slot once).
    var slots: [Int] { var seen = Set<Int>(), out: [Int] = []; for s in steps { for k in s.slots where seen.insert(k).inserted { out.append(k) } }; return out }
}

struct WowTourInput {
    var findings: [Finding]
    var snapshot: Snapshot
    /// Average load (0...1) of each CPU cluster, in the hero's order.
    var clusterLoads: [Double] = []
    /// The names of the GPU hero's windows, in its order (app windows first, then "everything else").
    var gpuWindows: [String] = []
}

enum WowTour {
    /// The objects a finding is about, and the hero they live in. nil when the finding has no picture (helper, disk I/O).
    static func culprits(_ f: Finding, _ i: WowTourInput) -> (hero: WowHero, slots: [Int])? {
        let id = f.id
        if id == "memory-pressure" {
            var s = [MemCat.app.rawValue]
            if i.snapshot.memory.swapUsedMiB >= 1024 || i.snapshot.memory.compressed > i.snapshot.memory.app / 3 { s.append(MemCat.compressed.rawValue) }
            return (.memory, s)
        }
        if id == "cpu-saturated" || id.hasPrefix("cpu-runaway") {
            let order = i.clusterLoads.enumerated().sorted { $0.element != $1.element ? $0.element > $1.element : $0.offset < $1.offset }
            let busy = order.filter { $0.element >= 0.5 }.map(\.offset)
            let s = busy.isEmpty ? order.prefix(1).map(\.offset) : Array(busy.prefix(2))
            return s.isEmpty ? nil : (.cpu, s)
        }
        if id == "thermal" {
            var s = [2]
            s += i.snapshot.system.fans.filter { $0.effort > 0.3 }.map(\.index).filter { $0 < 2 }
            return (.fans, s)
        }
        if id == "power-high" {
            var s = [0]
            if let g = i.snapshot.system.gpuPowerW, g > (i.snapshot.system.cpuPowerW ?? 0) * 0.5, g > 2 { s.append(1) }
            return (.energy, s)
        }
        if id.hasPrefix("gpu-heavy:") {
            let gid = String(id.dropFirst("gpu-heavy:".count))
            guard let name = i.snapshot.groups.first(where: { $0.id == gid })?.name, let k = i.gpuWindows.firstIndex(of: name) else { return nil }
            return (.gpu, [k])
        }
        return nil
    }

    static func plan(_ i: WowTourInput) -> WowTourPlan {
        let fs = i.findings
        guard let first = fs.first else {
            let s = i.snapshot
            let used = s.system.cpuCoresUsed.map { String(format: "%.1f of %d CPU cores busy", $0, s.system.cpuCoresTotal) } ?? "CPU load not readable"
            let mem = s.memory.pressureLevel >= 2 ? "memory under pressure" : "memory pressure normal"
            return WowTourPlan(page: nil, hero: nil, steps: [], title: "Nothing is slowing your Mac down",
                               detail: "\(used); \(mem). No rule of the diagnosis is firing right now.", advice: [], more: 0, severity: .info, actions: [])
        }
        // the first finding that has a picture decides the page; the other findings of that hero join in
        var hero: WowHero?
        var steps: [WowTourStep] = []
        for f in fs {
            guard let c = culprits(f, i), hero == nil || hero == c.hero else { continue }
            hero = c.hero
            if steps.count < 3 { steps.append(WowTourStep(findingID: f.id, hero: c.hero, slots: c.slots)) }
        }
        var actions: [WowAction] = []
        let apps = first.relatedIDs.compactMap { id in i.snapshot.groups.first { $0.id == id && $0.kind == .app } }
        if let a = apps.first {
            actions.append(.quit(id: a.id, name: a.name)); actions.append(.show(id: a.id, name: a.name))
        }
        if fs.contains(where: { $0.id.hasPrefix("helper") }) { actions.append(.loginItems) }
        actions.append(.details)
        return WowTourPlan(page: hero?.page, hero: hero, steps: steps, title: first.title, detail: first.detail,
                           advice: Array(first.advice.prefix(2)), more: fs.count - 1, severity: first.severity, actions: Array(actions.prefix(4)))
    }
}

// MARK: - the card

@MainActor @Observable
final class WowTourModel {
    var running = true
    var shown = false
}

struct WowTourCardView: View {
    let plan: WowTourPlan
    let model: WowTourModel
    var run: (WowAction) -> Void = { _ in }
    var skip: () -> Void = {}
    var close: () -> Void = {}
    private var tone: Color { plan.severity == .critical ? Color(red: 1, green: 0.42, blue: 0.42) : plan.severity == .warning ? Color(red: 0.88, green: 0.68, blue: 0.3) : Color(red: 0.28, green: 0.9, blue: 0.6) }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Circle().fill(tone).frame(width: 9, height: 9)
                Text(model.running ? "Looking\u{2026}" : plan.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.ink(0.96)).lineLimit(2)
                Spacer(minLength: 8)
                if model.running {
                    Button("Skip", action: skip).buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.ink(0.6))
                } else {
                    Button { close() } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }.buttonStyle(.plain).foregroundStyle(.ink(0.55)).help("Close (Esc)")
                }
            }
            if !model.running {
                Text(plan.detail).font(.system(size: 12.5)).foregroundStyle(.ink(0.78)).fixedSize(horizontal: false, vertical: true)
                ForEach(Array(plan.advice.enumerated()), id: \.offset) { _, a in
                    HStack(alignment: .top, spacing: 6) {
                        Text("\u{2192}").font(.system(size: 12)).foregroundStyle(.ink(0.45))
                        Text(a).font(.system(size: 12)).foregroundStyle(.ink(0.64)).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if plan.more > 0 { Text("and \(plan.more) more").font(.system(size: 11, design: .monospaced)).foregroundStyle(.ink(0.42)) }
                HStack(spacing: 8) {
                    ForEach(Array(plan.actions.enumerated()), id: \.offset) { i, a in
                        Button { run(a) } label: { Text(a.title).font(.system(size: 12, weight: .medium)).lineLimit(1).padding(.horizontal, 6).padding(.vertical, 1) }
                            .buttonStyle(.bordered).controlSize(.small).tint(i == 0 && a != .details ? tone : nil)
                    }
                }.padding(.top, 2)
            } else {
                Text("Checking CPU, memory, disk, heat and power against the rules\u{2026}").font(.system(size: 12)).foregroundStyle(.ink(0.55))
            }
        }
        .padding(16)
        .frame(width: 440, alignment: .leading)
        .lucidGlassCard(20, flat: OVDiag.flatShots)
        .opacity(model.shown || WowMotion.reduce ? 1 : 0)
        .offset(y: model.shown || WowMotion.reduce ? 0 : 14)
        .onAppear { withAnimation(WowMotion.reduce ? nil : WowMotion.curve) { model.shown = true } }
    }
}

// MARK: - the runner

@MainActor
protocol WowTourHost: AnyObject {
    var wowPage: ViewKind { get }
    func wowShow(_ kind: ViewKind)
    var wowOverlay: NSView { get }
    func wowRun(_ a: WowAction)
}

@MainActor
final class WowTourRunner {
    let plan: WowTourPlan
    weak var host: WowTourHost?
    let model = WowTourModel()
    private var task: Task<Void, Never>?
    private var hosting: NSHostingView<WowTourCardView>?
    private var litView: (any WowSceneView)?

    init(plan: WowTourPlan, host: WowTourHost) { self.plan = plan; self.host = host }

    func start() {
        let c = WowCenter.shared
        c.escape(); c.tour?.finish(); c.tour = self
        showCard()
        task = Task { @MainActor [weak self] in await self?.run() }
    }

    private func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    private func run() async {
        guard let host else { return }
        let c = WowCenter.shared
        if let page = plan.page, host.wowPage != page {
            host.wowShow(page); await sleep(0.35)
            // the new page view was added above the card: lift the card back on top (otherwise the card stays hidden behind it)
            if let h = hosting, let p = h.superview { p.addSubview(h, positioned: .above, relativeTo: nil) }
        }
        guard let hero = plan.hero else { await sleep(0.6); finishRunning(); return }
        // wait (briefly) for the hero's view and its data
        var tries = 0
        while c.visibleViews(for: hero).isEmpty, tries < 10, !Task.isCancelled { await sleep(0.05); tries += 1 }
        guard !Task.isCancelled else { return }
        guard let v = c.visibleViews(for: hero).first else { finishRunning(); return }
        litView = v
        let slots = Array(plan.slots.prefix(3))
        if WowMotion.reduce {
            if let last = slots.first { light(v, hero, last) }
            finishRunning(); return
        }
        let per = slots.count <= 1 ? 0.9 : 0.5
        for s in slots {
            guard !Task.isCancelled else { return }
            light(v, hero, s)
            if let f = v.wowFocus(s) { v.wow.cam.go(zoom: 1.18, fx: f.x, fy: f.y, animated: true) }
            v.wowWake(per + 0.2)
            await sleep(per)
        }
        guard !Task.isCancelled else { return }
        finishRunning()
    }

    private func light(_ v: any WowSceneView, _ hero: WowHero, _ slot: Int) {
        WowCenter.shared.bindings[hero]?.hover(slot); v.wowLight(slot); v.wowWake(0.8)
    }

    /// The card turns from "Looking" into the answer.
    private func finishRunning() { model.running = false }

    /// Skip: no more waiting; the main culprit stays lit and the answer shows at once.
    func skip() {
        task?.cancel()
        if let v = litView ?? plan.hero.flatMap({ WowCenter.shared.visibleViews(for: $0).first }), let hero = plan.hero, let s = plan.slots.first { light(v, hero, s) }
        finishRunning()
    }

    func finish() {
        task?.cancel()
        hosting?.removeFromSuperview(); hosting = nil
        if let v = litView, let hero = plan.hero {
            v.wow.cam.reset(animated: !WowMotion.reduce); v.wowLight(nil); WowCenter.shared.bindings[hero]?.hover(nil); v.wowWake(WowMotion.cameraDuration + 0.2)
        }
        litView = nil
        if WowCenter.shared.tour === self { WowCenter.shared.tour = nil }
    }

    private func showCard() {
        guard let parent = host?.wowOverlay else { return }
        let view = WowTourCardView(plan: plan, model: model,
                                   run: { [weak self] a in self?.host?.wowRun(a); self?.endAfterAction() },
                                   skip: { [weak self] in self?.skip() },
                                   close: { WowCenter.shared.endTour() })
        let h = NSHostingView(rootView: view)
        h.sizingOptions = [.intrinsicContentSize]
        h.translatesAutoresizingMaskIntoConstraints = false
        h.identifier = ContentOverlay.id
        parent.addSubview(h)
        NSLayoutConstraint.activate([h.centerXAnchor.constraint(equalTo: parent.centerXAnchor), h.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -22)])
        hosting = h
    }
    private func endAfterAction() { WowCenter.shared.endTour() }
}
