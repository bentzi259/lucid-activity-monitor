import AppKit
import LucidCore
import LucidInsight
import LucidPanels

/// The middle pane: shows the Overview panel or the table of the chosen page. Tables are created on first use
/// and only the visible one is updated each tick (every 2 s); it catches up with the latest snapshot when it is shown.
@MainActor
final class ContentViewController: NSViewController {
    let overview = OverviewHostController()
    private(set) var current: ViewKind = .apps
    private var tables: [ViewKind: ProcessTableController] = [:]
    private let battery = BatteryPageController()
    private var fans: FansPageController?
    private var storage: StoragePageController?
    private var gpuPageController: GPUPageController?
    private var cpuPageController: CPUPageController?
    private let expandAll: Bool
    private var filter = ""

    var onSelect: ((String?) -> Void)?

    init(expandAll: Bool) {
        self.expandAll = expandAll
        super.init(nibName: nil, bundle: nil)
        addChild(overview)
        addChild(battery)
    }

    var overviewDelegate: PanelsDelegate? {
        didSet {
            overview.delegate = overviewDelegate
            for t in tables.values { t.card?.delegate = overviewDelegate }
        }
    }
    /// Every sample, whichever page is shown (event log, sparkline history).
    func setOverviewSelection(_ id: String?) { overview.setSelectedID(id) }
    func ingestOverview(_ s: Snapshot) { overview.ingest(s) }
    func updateOverview(snapshot: Snapshot, findings: [Finding]) {
        overview.update(snapshot: snapshot, findings: findings)
        // The GPU page shows the Overview model's GPU rankings ("Who is using the GPU"); they are only published while a
        // page that shows them is on screen, so publish here when the GPU page is the one showing.
        if current == .gpu || current == .cpu { overview.publishForPage(snapshot: snapshot, findings: findings) }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        v.autoresizesSubviews = true
        view = v
    }

    var currentTable: ProcessTableController? { current.isTable ? table(for: current) : nil }

    func table(for kind: ViewKind) -> ProcessTableController {
        if let t = tables[kind] { return t }
        let t = ProcessTableController(kind: kind, expandAll: expandAll)
        t.onSelect = { [weak self] id in self?.onSelect?(id) }
        t.card?.delegate = overviewDelegate   // the "Show <app>" links of the Apps card select through the shell
        t.setFilter(filter)
        tables[kind] = t
        return t
    }

    func show(_ kind: ViewKind, latest: Snapshot?) {
        current = kind
        StorageModel.shared.setPageVisible(kind == .disk)
        overview.setActive(kind == .overview)
        // overlays (the tour card) are not pages: they stay when the page changes
        let outgoing = view.subviews.filter { $0.identifier != ContentOverlay.id }
        let page: NSView = kind == .battery ? battery.view : kind == .fans ? fansPage().view : kind == .disk ? storagePage().view : kind == .gpu ? gpuPage().view : kind == .cpu ? cpuPage().view : kind.isTable ? table(for: kind).root : overview.view
        page.frame = view.bounds
        page.autoresizingMask = [.width, .height]
        // The new page is filled before it fades in (tables apply the latest snapshot), and the old one stays under it until
        // the fade ends: no flash of empty background. Off with Reduce Motion.
        let fade = !outgoing.isEmpty && !outgoing.contains(page) && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if kind.isTable, let latest { table(for: kind).apply(latest) }
        for s in outgoing where s === page { s.removeFromSuperview() }
        page.alphaValue = fade ? 0 : 1
        view.addSubview(page)
        if fade {
            fadeToken &+= 1
            let token = fadeToken
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                page.animator().alphaValue = 1
            }, completionHandler: { [weak self] in
                guard let self, token == self.fadeToken else { return }
                for s in outgoing where s !== page { s.removeFromSuperview() }
                page.alphaValue = 1
            })
            // pages replaced mid-fade: drop the ones before them at once
            for s in outgoing where s !== page { s.alphaValue = 1 }
        } else {
            for s in outgoing where s !== page { s.removeFromSuperview() }
        }
    }
    private var fadeToken = 0

    private func storagePage() -> StoragePageController {
        if let s = storage { return s }
        let s = StoragePageController(model: .shared, table: table(for: .disk))
        addChild(s)
        storage = s
        return s
    }

    private func cpuPage() -> CPUPageController {
        if let c = cpuPageController { return c }
        let c = CPUPageController(model: overview.model, table: table(for: .cpu))
        addChild(c)
        cpuPageController = c
        return c
    }
    private func gpuPage() -> GPUPageController {
        if let g = gpuPageController { return g }
        let g = GPUPageController(model: overview.model)
        addChild(g)
        gpuPageController = g
        return g
    }

    private func fansPage() -> FansPageController {
        if let f = fans { return f }
        let f = FansPageController(model: overview.model)
        addChild(f)
        fans = f
        return f
    }

    func setFilter(_ text: String) {
        filter = text
        for t in tables.values { t.setFilter(text) }
    }
}

/// Views added over the pages (the "Why is my Mac slow?" card) carry this identifier so a page change keeps them.
enum ContentOverlay { static let id = NSUserInterfaceItemIdentifier("lucid.contentOverlay") }
