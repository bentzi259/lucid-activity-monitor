import AppKit
import LucidCore
import LucidDesign
import LucidInsight
import LucidHelperKit
import LucidPanels

private extension NSToolbarItem.Identifier {
    static let diagnose = NSToolbarItem.Identifier("lucid.diagnose")
    static let search = NSToolbarItem.Identifier("lucid.search")
    static let navigate = NSToolbarItem.Identifier("lucid.navigate")
}


/// The window: sidebar | content | inspector, unified toolbar, selection, diagnosis and the data feed.
@MainActor
final class ShellController: NSObject, NSToolbarDelegate, NSMenuItemValidation, NSSearchFieldDelegate, NSWindowDelegate, PanelsDelegate, SidebarDelegate {
    let window: NSWindow
    private let split = NSSplitViewController()
    private let sidebar = SidebarViewController()
    private let content: ContentViewController
    /// The model the Overview, CPU and GPU pages read (tests look at what reached it).
    var overviewModel: OverviewModel { content.overview.model }
    private let inspector: InspectorViewController
    private var searchItem: NSSearchToolbarItem?
    private var navItem: NSToolbarItemGroup?
    private(set) var history = NavHistory()
    private var restoring = false

    /// Measurement hook: LUCID_SKIP=sidebar,table,insp leaves that part out of the 1 Hz update (A/B cost tests).
    private static let skip = ProcessInfo.processInfo.environment["LUCID_SKIP"] ?? ""
    private(set) var currentKind: ViewKind = .overview
    private var latest: Snapshot?
    /// The helper's state in the newest sample (the Settings > Helper tab shows it).
    var helperHealth: HelperHealth { latest?.system.helper ?? .unknown }
    private var selectedID: String?
    private var findings: [Finding] = []
    private var requestedUntil: Date?
    private var lastSubtitle = ""
    private var subtitleSig = ""
    private var subtitleAtNs: UInt64 = 0

    init(expandAll: Bool, series: (any SeriesSource)?) {
        content = ContentViewController(expandAll: expandAll)
        let facts = FactsProvider()
        Task.detached(priority: .utility) { await facts.prewarm() }   // launchd index (~83 ms) off the first selection
        inspector = InspectorViewController(facts: facts, series: series)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 820),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()

        sidebar.delegate = self
        content.onSelect = { [weak self] id in self?.selectionChanged(id) }
        content.overviewDelegate = self
        inspector.delegate = self
        ContextOutlineView.hoverSink = { WowCenter.shared.rowHover($0) }
        WowCenter.shared.onSelectRow = { [weak self] id in self?.applySelection(id, in: self?.currentKind ?? .overview) }

        let side = NSSplitViewItem(sidebarWithViewController: sidebar)
        side.minimumThickness = 210
        side.maximumThickness = 280
        side.canCollapse = true
        let main = NSSplitViewItem(viewController: content)
        main.minimumThickness = 520
        let insp = NSSplitViewItem(inspectorWithViewController: inspector)
        insp.minimumThickness = 300
        insp.maximumThickness = 460
        insp.preferredThicknessFraction = 0.26
        insp.canCollapse = true
        split.addSplitViewItem(side)
        split.addSplitViewItem(main)
        split.addSplitViewItem(insp)
        split.splitView.autosaveName = "LucidSplit"

        window.contentViewController = split
        window.setContentSize(NSSize(width: 1320, height: 820))
        window.minSize = NSSize(width: 960, height: 520)
        window.title = ViewKind.overview.title
        window.subtitle = ""
        window.titleVisibility = .visible
        window.toolbarStyle = .unified
        window.setFrameAutosaveName("LucidMain")
        window.delegate = self
        window.isReleasedWhenClosed = false

        let tb = NSToolbar(identifier: "LucidToolbar")
        tb.delegate = self
        tb.displayMode = .iconOnly
        window.toolbar = tb

        show(.overview)   // always the Overview at launch (LUCID_VIEW, applied by the app delegate, still wins)
    }

    // MARK: toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .navigate, .sidebarTrackingSeparator, .flexibleSpace, .diagnose, .search, .inspectorTrackingSeparator, .toggleInspector]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case .diagnose:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Why is my Mac slow?"
            item.paletteLabel = "Why is my Mac slow?"
            item.toolTip = "Check what is slowing this Mac down"
            let b = NSButton(title: "Why is my Mac slow?", target: self, action: #selector(diagnoseClicked))
            b.image = NSImage(systemSymbolName: "stethoscope", accessibilityDescription: nil)
            b.imagePosition = .imageLeading
            b.bezelStyle = .glass
            b.bezelColor = .controlAccentColor
            b.contentTintColor = .white
            item.view = b
            item.style = .prominent
            return item
        case .navigate:
            let g = NSToolbarItemGroup(itemIdentifier: id, images: [
                NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")!,
                NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Forward")!,
            ], selectionMode: .momentary, labels: ["Back", "Forward"], target: self, action: #selector(navigateClicked(_:)))
            g.label = "Back / Forward"
            g.paletteLabel = "Back / Forward"
            g.subitems[0].toolTip = "Back (\u{2318}[)"
            g.subitems[1].toolTip = "Forward (\u{2318}])"
            g.isNavigational = true
            navItem = g
            updateNavigation()
            return g
        case .search:
            let item = NSSearchToolbarItem(itemIdentifier: id)
            item.searchField.placeholderString = "Search"
            item.searchField.target = self
            item.searchField.action = #selector(searchChanged(_:))
            item.searchField.sendsSearchStringImmediately = true
            item.searchField.delegate = self
            item.preferredWidthForSearchField = 240
            item.toolTip = "Search by name, path or app (\u{2318}F)"
            searchItem = item
            return item
        default:
            return nil
        }
    }

    @objc func focusSearch(_ sender: Any?) { searchItem?.beginSearchInteraction() }

    @objc private func searchChanged(_ sender: NSSearchField) {
        content.setFilter(sender.stringValue)
    }

    /// Test hook (LUCID_COLLAPSE=sidebar,inspector): wide-layout shots.
    func collapse(_ parts: String) {
        if parts.contains("sidebar") { split.splitViewItems.first?.isCollapsed = true }
        if parts.contains("inspector") { split.splitViewItems.last?.isCollapsed = true }
    }

    @objc func toggleInspector(_ sender: Any?) { split.toggleInspector(sender) }
    @objc func toggleSidebar(_ sender: Any?) { split.toggleSidebar(sender) }

    // MARK: pages

    /// Called when the page changes (the app delegate tells the sampler which sources the page needs).
    var onViewChange: ((ViewKind) -> Void)?

    /// Back / Forward. The 2 s refresh never records anything: only a page change or a jump does.
    @objc func goBack(_ sender: Any?) { if let s = history.back() { restore(s) } }
    @objc func goForward(_ sender: Any?) { if let s = history.forward() { restore(s) } }
    var canGoBack: Bool { history.canGoBack }
    var canGoForward: Bool { history.canGoForward }

    @objc private func navigateClicked(_ sender: NSToolbarItemGroup) {
        if sender.selectedIndex == 0 { goBack(nil) } else { goForward(nil) }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(goBack(_:)) { return canGoBack }
        if item.action == #selector(goForward(_:)) { return canGoForward }
        if item.action == #selector(quitSelected(_:)) { return selectedTarget?.allowed.canQuit ?? false }
        if item.action == #selector(forceQuitSelected(_:)) { return selectedTarget?.allowed.canForceQuit ?? false }
        return true
    }

    private func updateNavigation() {
        guard let g = navItem, g.subitems.count == 2 else { return }
        g.subitems[0].isEnabled = canGoBack
        g.subitems[1].isEnabled = canGoForward
    }

    private func record() {
        guard !restoring else { return }
        history.push(NavState(kind: currentKind, selectedID: selectedID))
        updateNavigation()
    }

    private func restore(_ s: NavState) {
        restoring = true
        defer { restoring = false; updateNavigation() }
        if s.kind != currentKind { display(s.kind) }
        applySelection(s.selectedID, in: s.kind)
    }

    /// Show a page and remember it in the history.
    func show(_ kind: ViewKind) {
        display(kind)
        record()
    }

    private func display(_ kind: ViewKind) {
        PerfLog.page(kind.rawValue)
        TelemetryController.shared.page(kind)
        currentKind = kind
        WowCenter.shared.pageChanged()
        onViewChange?(kind)
        sidebar.select(kind)
        content.show(kind, latest: latest)
        window.title = kind.title
        if kind.isTable, let id = selectedID { content.currentTable?.select(id: id) }
        if let snap = latest { pushOverview(snap) }
        updateSubtitle()
    }

    func sidebar(didSelect kind: ViewKind) {
        guard kind != currentKind else { return }
        show(kind)
    }

    private func updateSubtitle() {
        guard let s = latest else { return }
        let sig = "\(s.system.cpuCoresTotal)|\(s.memory.total)"
        guard sig != subtitleSig else { return }
        // The process count changes almost every second; a new subtitle re-lays out the title bar. 10 s is enough.
        let nowNs = Libprocish.nowNs()
        if !subtitleSig.isEmpty, nowNs &- subtitleAtNs < 10_000_000_000 { return }
        subtitleAtNs = nowNs
        subtitleSig = sig
        let cores = s.system.cpuCoresTotal > 0 ? s.system.cpuCoresTotal : ProcessInfo.processInfo.activeProcessorCount
        let text = "\(cores) cores \u{00B7} \(Fmt.bytes(s.memory.total)) memory"
        if text != lastSubtitle { lastSubtitle = text; window.subtitle = text }
    }

    // MARK: data

    /// Every tick (Cadence.tickSeconds, 2 s by default).
    func apply(_ snap: Snapshot) {
        latest = snap
        WowCenter.shared.snapshot = snap
        IdentityStore.shared.ingest(snap)
        BatteryModel.shared.ingest(snap)
        StorageModel.shared.ingest(snap)
        content.ingestOverview(snap)
        let skip = ShellController.skip
        if !skip.contains("sidebar") { Prof.time("sidebar") { sidebar.update(snap) } }
        if !skip.contains("table") { Prof.time("table") { content.currentTable?.apply(snap) } }
        // The Overview repaints about every 2 s, like the tables (every repaint re-lays out its cards).
        if currentKind.readsOverviewModel { ovTick &+= 1; if ovTick % Cadence.ticks(every: 2) == 0 { Prof.time("overview") { pushOverview(snap) } } }
        if currentKind == .apps, !skip.contains("card") { Prof.time("card") { refreshDiagnosisUI() } }
        if !skip.contains("insp") { Prof.time("inspector") { inspector.update(selectedID: selectedID, snapshot: snap) } }
        if !skip.contains("subtitle") { Prof.time("subtitle") { updateSubtitle() } }
    }

    private func pushOverview(_ snap: Snapshot) {
        // Same rule as the Apps card: new numbers in the same findings show at most every 15 s.
        let f = displayedFindings(snap)
        let kinds = f.map { "\($0.id)|\($0.severity)" }
        let nowNs = Libprocish.nowNs()
        if kinds != ovKinds || nowNs &- ovFindingsAtNs >= 15_000_000_000 {
            ovKinds = kinds; ovFindings = f; ovFindingsAtNs = nowNs
        }
        content.updateOverview(snapshot: snap, findings: ovFindings)
    }
    private var ovFindings: [Finding] = []
    private var ovKinds: [String] = []
    private var ovFindingsAtNs: UInt64 = 0
    private var ovTick = 0

    func setFindings(_ f: [Finding]) {
        findings = f
        refreshDiagnosisUI()
    }

    private var requestActive: Bool { requestedUntil.map { $0 > Date() } ?? false }

    private func allClear(_ s: Snapshot) -> Finding {
        let used = s.memory.used, total = s.memory.total
        let cores = s.system.cpuCoresTotal > 0 ? s.system.cpuCoresTotal : ProcessInfo.processInfo.activeProcessorCount
        let cpu = s.system.cpuCoresUsed ?? s.groups.reduce(0.0) { $0 + ($1.cpuCores ?? 0) }
        let pressure = s.memory.pressureLevel >= 4 ? "critical" : (s.memory.pressureLevel >= 2 ? "warning" : "normal")
        let detail = String(format: "CPU is using %.1f of %d cores. Memory: %@ of %@ in use, pressure %@, swap %@.",
                            cpu, cores, Fmt.bytes(used), Fmt.bytes(total), pressure, Fmt.mib(s.memory.swapUsedMiB))
        return Finding(id: "all-clear", severity: .info, title: "Nothing is slowing your Mac right now", detail: detail)
    }

    /// What the card and the Overview show.
    private func displayedFindings(_ s: Snapshot) -> [Finding] {
        if findings.isEmpty, requestActive { return [allClear(s)] }
        return findings
    }

    private func refreshDiagnosisUI() {
        guard let s = latest else { return }
        let hasWarning = findings.contains { $0.severity >= .warning }
        let show = hasWarning || requestActive
        content.table(for: .apps).setDiagnosis(findings: displayedFindings(s), visible: show)
        if currentKind == .overview { pushOverview(s) }
    }

    @objc func diagnoseClicked(_ sender: Any?) {
        TelemetryController.shared.feature(.diagnose)
        guard let s = latest else { return }
        findings = Diagnosis.run(s)
        requestedUntil = Date().addingTimeInterval(60)
        refreshDiagnosisUI()
        wowTour(s)
    }

    func setSearch(_ text: String) {
        searchItem?.searchField.stringValue = text
        content.setFilter(text)
    }

    // MARK: selection

    private func selectionChanged(_ id: String?) {
        // A row picked in the table is a place of its own (Back returns to the row before); clearing one is not.
        let changed = id != selectedID
        selectedID = id
        if changed, id != nil { record() }
        content.setOverviewSelection(id)
        onFocusChange?(focusPids(id))
        if let s = latest { inspector.update(selectedID: id, snapshot: s) }
    }

    /// Called with the pids the inspector shows when the selection changes (the sampler reads their ports and
    /// working folder more often).
    var onFocusChange: ((Set<Int32>) -> Void)?

    private func focusPids(_ id: String?) -> Set<Int32> {
        guard let id, let s = latest else { return [] }
        for g in s.groups {
            if g.id == id { return Set(g.processes.map(\.pid)) }
            if let p = g.processes.first(where: { $0.id == id }) { return [p.pid] }
        }
        return []
    }

    func panels(select id: String) {
        let isGroup = latest?.groups.contains { $0.id == id } ?? false
        if currentKind == .overview || (currentKind.isFlat && isGroup) { display(.apps) }
        applySelection(id, in: currentKind)
        record()
    }

    /// Selects a row (table, Overview highlight, inspector) without touching the history.
    private func applySelection(_ id: String?, in kind: ViewKind) {
        if let id, kind.isTable, content.currentTable?.select(id: id) != true {
            setSearch("")
            content.currentTable?.select(id: id)
        }
        selectedID = id
        content.setOverviewSelection(id)
        onFocusChange?(focusPids(id))
        if let s = latest { inspector.update(selectedID: id, snapshot: s) }
    }

    /// After an action the next sample already shows the change.
    func panelsDidRunAction(_ result: ActionResult) {}

    // MARK: Process menu

    var selectedTarget: RowTarget? { selectedID.flatMap { RowTarget.find($0, in: latest) } }

    @objc func quitSelected(_ sender: Any?) {
        guard let t = selectedTarget else { return }
        RowActions.run(t, force: false, window: window) { _ in }
    }
    @objc func forceQuitSelected(_ sender: Any?) {
        guard let t = selectedTarget else { return }
        RowActions.run(t, force: true, window: window) { _ in }
    }

    /// Test hooks: LUCID_SELECT=<name part> selects the first group or process whose name contains it.
    func selectByName(_ part: String) {
        guard let s = latest else { return }
        let q = part.lowercased()
        if q.hasPrefix("pid:"), let pid = Int32(q.dropFirst(4)) {
            if let p = s.processes.first(where: { $0.pid == pid }) { panels(select: p.id) }
            return
        }
        if let g = s.groups.first(where: { $0.name.lowercased().contains(q) }) { panels(select: g.id); return }
        if let p = s.processes.first(where: { $0.name.lowercased().contains(q) }) { panels(select: p.id) }
    }

    /// Test hook: renders the window to PNG. Glass panes do not survive cacheDisplay, so every pane is drawn
    /// on its own over the window colour, then the toolbar layer on top.
    func snapshotPNG() -> Data? {
        guard let cv = window.contentView, let frame = cv.superview else { return nil }
        cv.layoutSubtreeIfNeeded()
        let size = cv.bounds.size
        let scale = window.backingScaleFactor
        guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        out.size = size
        func rep(_ v: NSView) -> NSBitmapImageRep? {
            guard let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
            v.cacheDisplay(in: v.bounds, to: r)
            return r
        }
        guard let ctx = NSGraphicsContext(bitmapImageRep: out) else { return nil }
        // macOS 26 scroll-edge pockets (backdrop and portal layers, e.g. in the inspector's scroll view) clear
        // the WHOLE bitmap when drawn into it: hide them while capturing.
        var pockets: [NSView] = []
        func hidePockets(_ v: NSView) {
            let cls = String(describing: type(of: v))
            let lay = v.layer.map { String(describing: type(of: $0)) } ?? ""
            if !v.isHidden, cls.contains("Pocket") || lay.contains("Backdrop") || lay.contains("Portal") {
                v.isHidden = true; pockets.append(v); return
            }
            v.subviews.forEach(hidePockets)
        }
        [content.view, sidebar.view, inspector.view].forEach(hidePockets)
        defer { pockets.forEach { $0.isHidden = false } }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let windowBG = dark ? Tokens.rgb(0x1E1E1E) : Tokens.rgb(0xF3F3F3)
            windowBG.setFill()
            NSRect(origin: .zero, size: size).fill()
            let sideRect = sidebar.view.convert(sidebar.view.bounds, to: cv)
            (dark ? Tokens.rgb(0x2A2A2C) : Tokens.rgb(0xE6E6E8)).setFill()
            NSBezierPath(roundedRect: sideRect.insetBy(dx: 8, dy: 8), xRadius: 18, yRadius: 18).fill()
            for v in [content.view, sidebar.view, inspector.view] {
                let r = v.convert(v.bounds, to: cv)
                if v === inspector.view {
                    (dark ? Tokens.rgb(0x2A2A2C) : Tokens.rgb(0xE6E6E8)).setFill()
                    NSBezierPath(roundedRect: r.insetBy(dx: 8, dy: 8), xRadius: 18, yRadius: 18).fill()
                }
                NSGraphicsContext.current?.saveGraphicsState()
                let t = NSAffineTransform(); t.translateX(by: r.minX, yBy: r.minY); t.concat()
                if let c = NSGraphicsContext.current { v.displayIgnoringOpacity(v.bounds, in: c) }
                NSGraphicsContext.current?.restoreGraphicsState()
            }
            // The frame layer is opaque in the capture: keep only the toolbar strip, over a flat title-bar colour.
            let strip = NSRect(x: 0, y: size.height - 52, width: size.width, height: 52)
            windowBG.setFill()
            strip.fill()
            NSGraphicsContext.current?.saveGraphicsState()
            strip.clip()
            rep(frame)?.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.current?.restoreGraphicsState()
        }
        NSGraphicsContext.restoreGraphicsState()
        return out.representation(using: .png, properties: [:])
    }

    var statsLine: String {
        guard let t = content.currentTable else { return "overview" }
        let sel = latest?.processes.first { $0.id == selectedID }
        return "selectedPorts=\(sel?.listeningPorts ?? []) rows=\(t.rowCount) nodes=\(t.totalNodeCount) reloads=\(t.reloads) edits=\(t.editResorts) editMismatches=\(t.editMismatches) deferred=\(t.deferredByPointer)"
    }
    func refreshVisible() { content.currentTable?.refreshVisible() }
}


// MARK: - Wow: the guided "Why is my Mac slow?" tour (Wow/WowTour.swift)

extension ShellController: WowTourHost {
    var wowPage: ViewKind { currentKind }
    func wowShow(_ kind: ViewKind) { show(kind) }
    var wowOverlay: NSView { content.view }
    func wowRun(_ a: WowAction) {
        switch a {
        case .quit(let id, _):
            if let t = RowTarget.find(id, in: latest) { RowActions.run(t, force: false, window: window) { _ in } }
        case .show(let id, _): panels(select: id)
        case .loginItems: HelperInstaller.openSystemSettings()
        case .details: show(.apps)
        }
    }
    /// Runs the tour for the findings of this sample (the diagnosis card on the Apps page is filled as before; "All details" opens it).
    fileprivate func wowTour(_ s: Snapshot) {
        let layout = CPULayout.make(CPUTopology.read())
        let loads = CPUHeroMap.clusterAverages(CPUHeroMap.renderLoads(s.system.coreLoads, layout: layout), layout: layout)
        let gpu = s.groups.compactMap { g in (g.gpuPercent ?? 0) >= 0.5 ? (g.name, g.gpuPercent ?? 0) : nil }.sorted { $0.1 > $1.1 }.map(\.0)
        let plan = WowTour.plan(WowTourInput(findings: findings, snapshot: s, clusterLoads: loads, gpuWindows: Array(gpu.prefix(GPUHeroMap.maxSheets - 1))))
        WowTourRunner(plan: plan, host: self).start()
    }
}
