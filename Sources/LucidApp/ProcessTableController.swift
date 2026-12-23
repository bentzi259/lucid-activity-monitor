import AppKit
import LucidDesign
import LucidCore
import LucidInsight
import LucidPanels

/// A glass hero card shown above a table (the Energy page); the app provides it, the list bench does not.
@MainActor protocol TableHero: AnyObject {
    var view: NSView { get }
    func update(_ snap: Snapshot)
    /// Lays the card out for the page width class and picture height; returns the card's total height.
    func layout(wide: Bool, sceneHeight: CGFloat) -> CGFloat
    /// true: the card sits below the diagnosis card and takes a share of the page height (Memory, Network); false: above it, sized by `layout` (Energy).
    var fillsPage: Bool { get }
    func setPick(_ f: @escaping (String) -> Void)
}
extension TableHero {
    var fillsPage: Bool { false }
    /// A click on something drawn in the hero selects that id in the table (Apps, Processes).
    func setPick(_ f: @escaping (String) -> Void) {}
}

/// Page container: optional diagnosis card, optional memory strip, then the table. Without headers the
/// table runs under the toolbar (scroll edge effect); with headers it starts below them.
@MainActor
final class TableContainerView: NSView {
    let strip: MemoryStripView?
    let card: DiagnosisCardView?
    let cards: IdentityCardsView?
    let scroll: NSScrollView
    let backdrop = ListBackdropView()
    let header = ListHeaderStrip()
    private var cardHeight: CGFloat = 0
    /// A glass hero card above the table (Energy). Its height follows the window: the table keeps at least ~40% of it.
    private var hero: TableHero?
    /// Shown inside another page (the Storage page): no backdrop and no header strip of its own, the table fills the view.
    var embedded = false { didSet { needsLayout = true } }
    private let stripHeight: CGFloat = 74
    /// Centred over the table when it has no data to show ("needs helper"), instead of rows of zeros in name order.
    private let notice = NSTextField(labelWithString: "")
    func setNotice(_ text: String?) {
        notice.stringValue = text ?? ""
        notice.isHidden = text == nil
        scroll.alphaValue = text == nil ? 1 : 0.18
    }

    init(strip: MemoryStripView?, card: DiagnosisCardView?, cards: IdentityCardsView? = nil, scroll: NSScrollView) {
        self.strip = strip; self.card = card; self.cards = cards; self.scroll = scroll
        super.init(frame: .zero)
        addSubview(backdrop)
        addSubview(scroll)
        notice.font = .systemFont(ofSize: 14); notice.textColor = .secondaryLabelColor; notice.alignment = .center
        notice.maximumNumberOfLines = 3; notice.isHidden = true
        addSubview(notice)
        addSubview(header)
        if let strip { addSubview(strip) }
        if let cards { addSubview(cards) }
        if let card { addSubview(card) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func setHero(_ h: TableHero) { hero = h; addSubview(h.view) }

    /// Returns true when the card height changed (the layout then needs a pass).
    func setCardHeight(_ h: CGFloat) {
        if abs(h - cardHeight) > 0.5 { cardHeight = h; needsLayout = true }
    }
    var currentCardWidth: CGFloat { max(0, bounds.width - 40) }

    /// The least height the table box keeps under a page hero (about the column header and three rows).
    nonisolated static let minTableHeight: CGFloat = 130
    /// The least height of a page-filling hero's host view (HeroMetrics.minFillHost is this).
    nonisolated static let minHeroHost: CGFloat = 240

    /// The hairline border is a CGColor: it is resolved again when the appearance changes, not only at the next layout.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        scroll.layer?.borderColor = Palette.ink(0.12).resolvedCG(in: self)
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let top = embedded ? 0 : safeAreaInsets.top
        backdrop.frame = bounds
        backdrop.isHidden = embedded; header.isHidden = embedded
        var y = top
        if !embedded {
            header.heroMode = hero != nil
            if hero != nil {
                // the hero's header carries the title and the totals; only the grouping switch (if any) stays, as a small pill
                let aw = header.accessoryWidth
                header.isHidden = aw == 0
                if aw > 0 { header.frame = NSRect(x: w - 20 - aw - 28, y: y + 6, width: aw + 28, height: 30); y += 30 + 10 }
            } else {
                header.frame = NSRect(x: 20, y: y + 6, width: max(0, w - 40), height: ListHeaderStrip.height)
                y += ListHeaderStrip.height + 14
            }
        }
        if let hero, !hero.fillsPage {
            let wide = w >= 780
            let sceneH = wide ? max(296, min(556, (bounds.height * 0.56).rounded() - 64)) : min(420, max(260, (bounds.height * 0.50 - 40).rounded()))   // card ~53% of the page (same numbers as HeroMetrics)
            var total = hero.layout(wide: wide, sceneHeight: sceneH)
            // In a small window the table keeps at least minTableHeight: the scene gives way (not below 100 pt), the hero's own text stays.
            let deficit = Self.minTableHeight - (bounds.height - (y + 2 + total + 14) - 14 - (strip != nil ? stripHeight : 0) - (cards?.currentHeight ?? 0) - (cardHeight > 0 ? cardHeight + 16 : 0))
            if deficit > 0, sceneH > 100 { total = hero.layout(wide: wide, sceneHeight: max(100, sceneH - deficit)) }
            hero.view.frame = NSRect(x: 20, y: y + 2, width: max(0, w - 40), height: total)
            y += total + 14
        }
        if let card, cardHeight > 0 {
            card.isHidden = false
            card.frame = NSRect(x: 20, y: y + 4, width: max(0, w - 40), height: cardHeight)
            y += cardHeight + 12
        } else { card?.isHidden = true }
        if let hero, hero.fillsPage {
            var h: CGFloat = w - 40 >= 780 ? max(360, min(620, (bounds.height * 0.56).rounded())) : min(520, max(300, bounds.height * 0.45))   // ~53% of the window: the table below keeps its first rows
            // A small window (the minimum is 960 x 520): the 360 pt floor left the table nothing; keep minTableHeight for it.
            h = max(Self.minHeroHost, min(h, bounds.height - y - 8 - 14 - Self.minTableHeight - (strip != nil ? stripHeight : 0) - (cards?.currentHeight ?? 0)))
            hero.view.frame = NSRect(x: 20, y: y, width: max(0, w - 40), height: h)
            y += h + 8
        }
        if let strip {
            strip.frame = NSRect(x: 0, y: y, width: w, height: stripHeight)
            y += stripHeight
        }
        if let cards {
            let h = cards.currentHeight
            cards.isHidden = h == 0
            cards.frame = NSRect(x: 0, y: y, width: w, height: h)
            y += h
        }
        scroll.contentInsets = NSEdgeInsets()
        // The table is a box like every card above it: the same 20 pt inset, rounded corners, a hairline border (not when embedded in a page).
        let boxed = !embedded && w > 400
        scroll.frame = boxed ? NSRect(x: 20, y: y, width: w - 2 * 20, height: max(0, bounds.height - y - 14)) : NSRect(x: 0, y: y, width: w, height: max(0, bounds.height - y))
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = boxed ? 18 : 0; scroll.layer?.masksToBounds = boxed
        scroll.layer?.borderWidth = boxed ? 1 : 0
        scroll.layer?.borderColor = Palette.ink(0.12).resolvedCG(in: self)
        notice.frame = NSRect(x: 40, y: y + 90, width: max(0, w - 80), height: 60)
    }
}

/// Owns one outline view (one sidebar page). Each tick `apply(_:)` updates node values in place and
/// refreshes the visible cells. A re-sort (about every 2 s, not while the pointer is over the table) edits the
/// outline in place: rows of exited processes are removed, rows of new ones inserted, the rest moved
/// (`MovePlan`), so the visible row views are kept. It reloads (reloadData) on the first build, a filter change,
/// a sort the user picks, more than `maxEdits` changes, or when the check after an edit fails.
/// `LUCID_RELOAD=1` reloads on every re-sort (the old way, for A/B).
@MainActor
final class ProcessTableController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    let kind: ViewKind
    let strip: MemoryStripView?
    let card: DiagnosisCardView?
    let cards: IdentityCardsView?
    let scroll = NSScrollView()
    let outline = ContextOutlineView()
    /// The page's hero above the table (Energy, Memory, Network); the app installs the factory, the list bench has none.
    private(set) var hero: TableHero?
    @MainActor static var heroFactory: (@MainActor (ViewKind) -> TableHero?)?
    private(set) lazy var root: TableContainerView = {
        let r = TableContainerView(strip: strip, card: card, cards: cards, scroll: scroll)
        if let h = Self.heroFactory?(kind) { hero = h; r.setHero(h); wirePick(h) }
        return r
    }()

    @inline(never) private func wirePick(_ h: TableHero) { h.setPick { [weak self] id in _ = self?.select(id: id) } }

    /// Called when the user changes the selection (nil = nothing selected).
    var onSelect: ((String?) -> Void)?

    /// Grouping of the table (Memory, Apps, Processes): by app, by project or by task. Saved per page.
    private(set) var grouping: Grouping = .app
    /// Processes are a flat list only when grouped by app.
    private var flat: Bool { kind.isFlat && grouping == .app }
    /// The groups the table shows: the sampler's app groups, or the synthetic groups made from them.
    private var groups: [GroupRecord] = []
    private var leads: [String: String] = [:]
    private let groupingControl = NSSegmentedControl()
    /// Where identities come from (a test replaces it).
    var identityView: () -> IdentityView = { IdentityStore.shared.view() }
    private var nodes: [String: Node] = [:]
    private var roots: [Node] = []
    private(set) var latest: Snapshot?
    private var membership: [String: String] = [:]
    private var displayedMembership: [String: String] = [:]
    private var displayedOrder: [String] = []
    private var expanded = Set<String>()
    private var knownGroups = Set<String>()
    private var suppressTracking = false
    private var sortKey: SortKey
    private var ascending: Bool
    private var lastSortNs: UInt64 = 0
    private var totalRAM: UInt64 = 0
    private let expandAll: Bool
    /// Re-sort about every 2 s. 1.75 s, not 2: ticks come every 2.000 s, and a few ms of jitter must not
    /// push a sort to the tick after.
    private let sortInterval: UInt64 = 1_750_000_000
    private(set) var selectedID: String?
    private var filter = ""
    private var filterDirty = false
    private var cardFindings: [Finding] = []
    private var cardKinds: [String] = []
    private var cardTextAtNs: UInt64 = 0
    private var cardVisible = false
    private var cardWidth: CGFloat = 0

    /// Counters for the test hook / measurements.
    private(set) var reloads = 0
    /// Re-sorts done by editing rows in place, and edits that left the outline out of step (then it reloaded).
    private(set) var editResorts = 0
    private(set) var editMismatches = 0
    private static let alwaysReload = ProcessInfo.processInfo.environment["LUCID_RELOAD"] == "1"
    /// Above this many row changes in one re-sort a reload is simpler (a sort the user picks reverses everything).
    private static let maxEdits = 150
    private var tick = 0
    private static let skip = ProcessInfo.processInfo.environment["LUCID_SKIP"] ?? ""
    private var reloadedThisTick = false
    private let refreshEvery = Int(ProcessInfo.processInfo.environment["LUCID_REFRESH_TICKS"] ?? "") ?? Cadence.ticks(every: 2)
    private(set) var deferredByPointer = 0

    init(kind: ViewKind, expandAll: Bool) {
        self.kind = kind
        self.expandAll = expandAll
        self.strip = kind.showsMemoryStrip ? MemoryStripView() : nil
        self.card = kind == .apps ? DiagnosisCardView() : nil
        self.cards = kind == .memory ? IdentityCardsView() : nil
        let saved = UserDefaults.standard.string(forKey: "sort.\(kind.rawValue)")?.split(separator: "|")
        if let saved, saved.count == 2, let k = SortKey(rawValue: String(saved[0])),
           kind.columns.contains(where: { $0.key == k }) {
            sortKey = k; ascending = saved[1] == "1"
        } else {
            (sortKey, ascending) = kind.defaultSort
        }
        super.init()
        if let g = UserDefaults.standard.string(forKey: "grouping.\(kind.rawValue)").flatMap(Grouping.init(rawValue:)) { grouping = g }
        if let g = ProcessInfo.processInfo.environment["LUCID_GROUPING"].flatMap(Grouping.init(rawValue:)) { grouping = g }
        setup()
    }

    private func setup() {
        for spec in kind.columns {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(spec.key.rawValue))
            c.title = spec.title
            let hc = ListHeaderCell(textCell: spec.title)
            hc.sortKey = spec.key.rawValue
            hc.rightAligned = spec.rightAligned
            c.headerCell = hc
            c.width = spec.width
            c.minWidth = spec.minWidth
            c.sortDescriptorPrototype = NSSortDescriptor(key: spec.key.rawValue, ascending: spec.ascendingFirst)
            c.resizingMask = spec.key == .name ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            outline.addTableColumn(c)
            if spec.key == .name { outline.outlineTableColumn = c }
        }
        if flat { outline.outlineTableColumn = nil }
        installGroupingControl()
        outline.rowHeight = 40
        outline.intercellSpacing = NSSize(width: 0, height: 0)
        outline.style = .fullWidth
        outline.indentationPerLevel = 18
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.allowsMultipleSelection = false
        outline.autoresizesOutlineColumn = false
        outline.usesAutomaticRowHeights = false
        outline.backgroundColor = .clear
        outline.gridStyleMask = []
        outline.selectionHighlightStyle = .regular
        outline.headerView = ListHeaderView(frame: NSRect(x: 0, y: 0, width: 100, height: ListTokens.columnHeaderHeight))
        outline.sortDescriptors = [NSSortDescriptor(key: sortKey.rawValue, ascending: ascending)]
        outline.dataSource = self
        outline.delegate = self
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu
        // Project and Task group rows have synthetic ids that no process or app owns: no menu for them.
        outline.hasMenu = { [weak self] row in
            guard let self, let n = self.outline.item(atRow: row) as? Node else { return false }
            return RowTarget.find(n.id, in: self.latest) != nil
        }
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.automaticallyAdjustsContentInsets = false
        scroll.scrollerStyle = .overlay
    }

    // MARK: grouping

    /// The small "App | Project | Task" switch in the header strip (Processes: "Flat").
    private func installGroupingControl() {
        guard kind == .memory || kind == .apps || kind == .processes else { grouping = .app; return }
        let labels = [kind.isFlat ? "Flat" : "App", "Project", "Task"]
        groupingControl.segmentCount = 3
        for (i, l) in labels.enumerated() { groupingControl.setLabel(l, forSegment: i); groupingControl.setWidth(56, forSegment: i) }
        groupingControl.segmentStyle = .rounded
        groupingControl.controlSize = .small
        groupingControl.font = NSFont.systemFont(ofSize: 11)
        groupingControl.trackingMode = .selectOne
        groupingControl.selectedSegment = Grouping.allCases.firstIndex(of: grouping) ?? 0
        groupingControl.target = self
        groupingControl.action = #selector(groupingChanged(_:))
        groupingControl.toolTip = "Group the rows by app, by git project (repo, worktrees, Claude Code sessions, dev servers) or by task (one Claude Code session or dev server with what it started)."
        groupingControl.setAccessibilityLabel("Grouping")
        root.header.accessory = groupingControl
    }

    @objc private func groupingChanged(_ sender: NSSegmentedControl) {
        setGrouping(Grouping.allCases[max(0, min(sender.selectedSegment, 2))])
    }

    func setGrouping(_ g: Grouping) {
        guard g != grouping else { return }
        grouping = g
        UserDefaults.standard.set(g.rawValue, forKey: "grouping.\(kind.rawValue)")
        groupingControl.selectedSegment = Grouping.allCases.firstIndex(of: g) ?? 0
        // A different outline: the old rows and what was open in them mean nothing now.
        outline.outlineTableColumn = flat ? nil : outline.tableColumns.first { $0.identifier.rawValue == SortKey.name.rawValue }
        roots = []; displayedOrder = []; displayedMembership = [:]; knownGroups = []; expanded = []
        selectedID = nil
        onSelect?(nil)   // the shell and the inspector must not keep a row that is no longer in the table
        if let snap = latest { apply(snap); rebuild(allowEdits: false); refreshVisible(); updateHeader(snap) }
    }

    // MARK: updates

    func apply(_ snap: Snapshot) {
        latest = snap
        hero?.update(snap)
        if kind == .network {
            let any = snap.groups.contains { ($0.netInBytesPerSec ?? 0) > 0 || ($0.netOutBytesPerSec ?? 0) > 0 }
            var text: String? = nil
            if !any {
                if case .running = snap.system.helper { text = "No app is sending or receiving right now" }
                else { text = "Per-app network traffic needs the helper \u{2014} turn it on in Login Items" }
            }
            root.setNotice(text)
        }
        totalRAM = snap.memory.total
        if !Self.skip.contains("strip") { strip?.update(snap.memory) }
        
        var newMembership: [String: String] = [:]
        newMembership.reserveCapacity(snap.processCount)
        // Identities (Claude Code titles, tool names ...) come from background providers; this is one lock and a copy.
        let ids = Self.skip.contains("identity") ? IdentityView() : identityView()
        let idNow = Date()
        if grouping == .app { groups = snap.groups; leads = [:]; regroupHistory = RegroupHistory() }
        else { let r = Regroup.groups(snap.groups, mode: grouping, ids: ids); groups = r.groups; leads = r.leads; regroupHistory.apply(&groups, original: snap.groups) }
        var appGroupOf: [Int32: GroupRecord] = [:]
        if grouping != .app { for g in snap.groups { for p in g.processes { appGroupOf[p.pid] = g } } }
        for g in groups {
            if !flat {
                let gn = node(g.id, isGroup: true, name: g.name)
                gn.update(group: g, note: ids.hasAnything && g.detail == nil ? Self.groupNote(g, ids) : nil)
            }
            // Rows of a collapsed app are not on screen: refresh their numbers only when needed
            // (expanded, searching, flat list) or when the row is new.
            let fresh = flat || !filter.isEmpty || expanded.contains(g.id)
            for p in g.processes {
                if fresh || nodes[p.id] == nil {
                    let pn = node(p.id, isGroup: false, name: p.name)
                    let ident = ids.identity(pid: p.pid, startSec: p.startSec)
                    pn.update(process: p, group: grouping == .app ? g : (appGroupOf[p.pid] ?? g), identity: ident, insight: ids.insightText(pid: p.pid, identity: ident, now: idNow))
                }
                newMembership[p.id] = g.id
            }
        }
        membership = newMembership

        let now = Libprocish.nowNs()
        let structureDirty = membership != displayedMembership || filterDirty
        let sortDue = now &- lastSortNs >= sortInterval
        if roots.isEmpty || structureDirty || sortDue {
            if roots.isEmpty || filterDirty || !pointerOverTable() {
                rebuild()
                lastSortNs = now
            } else {
                deferredByPointer += 1
            }
        }
        // Cells repaint about every 2 s (`refreshEvery` ticks): numbers that jitter every second are noise, and every
        // changed label costs a repaint (measured: the table is the biggest part of the app's own CPU).
        tick &+= 1
        if let cards, tick % refreshEvery == 0 {
            if cards.update(ids) { root.needsLayout = true }
        }
        if !Self.skip.contains("cells"), tick % refreshEvery == 0 || reloadedThisTick { refreshVisible(); updateHeader(snap) }
        reloadedThisTick = false
    }

    /// "includes 3 Claude Code sessions \u{00B7} VS Code file watcher 2.4 GB": what is inside a collapsed app row.
    static func groupNote(_ g: GroupRecord, _ ids: IdentityView) -> String? {
        var sessions = Set<String>()
        var heaviest: (title: String, bytes: UInt64)?
        for p in g.processes {
            guard let i = ids.identity(pid: p.pid, startSec: p.startSec) else { continue }
            if i.kind == .claude { sessions.insert(i.groupKey ?? "pid\(p.pid)") }
            else if i.kind == .vscode || i.kind == .docker, let b = p.footprint, b > (heaviest?.bytes ?? 0) { heaviest = (i.title, b) }
        }
        var parts: [String] = []
        if !sessions.isEmpty { parts.append("\(sessions.count) Claude Code \(sessions.count == 1 ? "session" : "sessions")") }
        if let h = heaviest, h.bytes >= 300 << 20 { parts.append("\(h.title) \(Fmt.bytes(h.bytes))") }
        return parts.isEmpty ? nil : "includes " + parts.joined(separator: " \u{00B7} ")
    }

    func setFilter(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard t != filter else { return }
        filter = t
        filterDirty = true
        if let snap = latest { rebuild(); lastSortNs = Libprocish.nowNs(); refreshVisible(); updateHeader(snap) }
        dropHiddenSelection()
    }

    /// The filter hid the selected row: clear the selection, so the inspector and Process > Quit no longer act on a row the user cannot see.
    private func dropHiddenSelection() {
        guard let id = selectedID else { return }
        let row = nodes[id].map { outline.row(forItem: $0) } ?? -1
        guard row < 0 else { return }
        outline.deselectAll(nil)
        selectedID = nil
        onSelect?(nil)
    }

    /// HUD label and live totals of the glass strip. Text is compared before it is set, so a quiet tick touches nothing.
    private func updateHeader(_ snap: Snapshot) {
        let apps = snap.appCount
        let unit = grouping == .app ? "APPS" : "GROUPS"
        var title = "\u{25C6} " + kind.title.uppercased()
        switch kind {
        case .apps: title += " \u{00B7} \(apps)\(grouping == .app ? "" : " " + unit) \u{00B7} \(snap.processCount) PROCESSES"
        case .processes: title += " \u{00B7} \(snap.processCount)" + (grouping == .app ? "" : " \u{00B7} \(apps) \(unit)") + " \u{00B7} \(snap.system.cpuCoresTotal) CORES"
        default: title += " \u{00B7} \(apps) \(unit) \u{00B7} \(snap.processCount) PROCESSES"
        }
        if !filter.isEmpty { title += " \u{00B7} \(rowCount) SHOWN" }
        var chips: [(title: String, value: String, color: NSColor)] = []
        if let used = snap.system.cpuCoresUsed {
            chips.append(("CPU", snap.system.cpuCoresTotal > 0 ? String(format: "%.1f / %d cores", used, snap.system.cpuCoresTotal) : String(format: "%.1f cores", used), Tokens.cpu))
        }
        if strip == nil, snap.memory.total > 0 {
            chips.append(("MEMORY", "\(Fmt.bytes(snap.memory.used)) / \(Fmt.bytes(snap.memory.total))", Tokens.memory))
        }
        if let w = snap.system.systemPowerW { chips.append(("ENERGY", Fmt.watts(w), Tokens.energy)) }
        root.header.update(hud: title, chips: chips)
    }

    /// Diagnosis card above the table (Apps page only).
    func setDiagnosis(findings: [Finding], visible: Bool) {
        guard let card else { return }
        let width = root.currentCardWidth
        // Called every tick: do nothing unless the findings, the visibility or the width changed.
        if findings == cardFindings, visible == cardVisible, width == cardWidth { return }
        // Same findings with new numbers: refresh the text at most every 15 s (each refresh lays out the card
        // and the table under it). A new, gone or changed-severity finding shows at once.
        let kinds = findings.map { "\($0.id)|\($0.severity)" }
        let nowNs = Libprocish.nowNs()
        let textDue = kinds != cardKinds || nowNs &- cardTextAtNs >= 15_000_000_000
        let textChanged = findings != cardFindings && textDue
        if !textChanged, visible == cardVisible, width == cardWidth { return }
        if textChanged {
            cardKinds = kinds
            cardTextAtNs = nowNs
            cardFindings = findings
            var names: [String: String] = [:]
            for g in latest?.groups ?? [] { names[g.id] = g.name }
            card.update(findings: findings, names: names)
        }
        cardVisible = visible
        cardWidth = width
        root.setCardHeight(visible ? card.fittingHeight(forWidth: width) : 0)
    }

    private func node(_ id: String, isGroup: Bool, name: String) -> Node {
        if let n = nodes[id] { return n }
        let n = Node(id: id, isGroup: isGroup, name: name)
        nodes[id] = n
        return n
    }

    private func pointerOverTable() -> Bool {
        guard let w = scroll.window, w.isVisible else { return false }
        let p = scroll.convert(w.mouseLocationOutsideOfEventStream, from: nil)
        return scroll.bounds.contains(p)
    }

    private func rebuild(allowEdits: Bool = true) {
        guard let snap = latest else { return }
        let filterChanged = filterDirty
        var newRoots: [Node] = []
        var order: [String] = []
        var forced = Set<String>()
        var oldKids: [String: [Node]] = [:]
        let q = filter
        if flat {
            for g in groups {
                for p in g.processes {
                    guard let pn = nodes[p.id], q.isEmpty || pn.haystack.contains(q) else { continue }
                    newRoots.append(pn)
                }
            }
            newRoots.sort(by: less)
            order = newRoots.map(\.id)
        } else {
            for g in groups {
                guard let gn = nodes[g.id] else { continue }
                var kids = g.processes.compactMap { nodes[$0.id] }
                if !q.isEmpty && !gn.haystack.contains(q) {
                    kids = kids.filter { $0.haystack.contains(q) }
                    if kids.isEmpty { continue }
                    forced.insert(gn.id)
                }
                oldKids[gn.id] = gn.children
                gn.children = kids.sorted(by: less)
                newRoots.append(gn)
            }
            newRoots.sort(by: less)
            for r in newRoots { order.append(r.id); for c in r.children { order.append(c.id) } }
        }
        filterDirty = false

        // drop nodes that are gone
        if nodes.count > snap.processCount + groups.count + 8 {
            var live = Set<String>()
            for g in groups { live.insert(g.id); for p in g.processes { live.insert(p.id) } }
            nodes = nodes.filter { live.contains($0.key) }
        }

        if order == displayedOrder && membership == displayedMembership { return }
        let displayedOrderBefore = displayedOrder
        displayedOrder = order
        displayedMembership = membership
        reloadedThisTick = true
        for r in newRoots where !knownGroups.contains(r.id) {
            knownGroups.insert(r.id)
            if expandAll { expanded.insert(r.id) }
        }

        if !Self.alwaysReload, allowEdits, !filterChanged, !roots.isEmpty,
           editRows(to: newRoots, oldKids: oldKids, forced: forced) {
            if outlineMatchesModel() {
                editResorts += 1
                Prof.count("resort(edits)")
                restoreSelection()
                return
            }
            editMismatches += 1
            Prof.count("edit mismatch")
        }
        reloads += 1
        if Prof.on { Prof.count(order == displayedOrderBefore ? "reload(membership only)" : "reload(order)") }

        suppressTracking = true
        roots = newRoots
        outline.reloadData()
        if !flat {
            for r in roots where expanded.contains(r.id) || forced.contains(r.id) { outline.expandItem(r) }
        }
        restoreSelection()
        suppressTracking = false
    }

    private struct RowEdit {
        var removed = IndexSet()
        var moves: [MovePlan.Move] = []
        var inserted = IndexSet()
        var count: Int { removed.count + moves.count + inserted.count }
    }

    /// Removes (indexes in `old`), then moves (`MovePlan`, among the rows in both), then inserts (indexes in
    /// `new`): the order NSOutlineView applies them in one beginUpdates/endUpdates. nil on duplicate ids.
    private static func rowEdit(from old: [Node], to new: [Node]) -> RowEdit? {
        var oldIDs = Set<String>(minimumCapacity: old.count), newIDs = Set<String>(minimumCapacity: new.count)
        for n in old where !oldIDs.insert(n.id).inserted { return nil }
        for n in new where !newIDs.insert(n.id).inserted { return nil }
        var e = RowEdit()
        var kept: [String] = [], target: [String] = []
        for (i, n) in old.enumerated() { if newIDs.contains(n.id) { kept.append(n.id) } else { e.removed.insert(i) } }
        for (i, n) in new.enumerated() { if oldIDs.contains(n.id) { target.append(n.id) } else { e.inserted.insert(i) } }
        guard let m = MovePlan.moves(from: kept, to: target) else { return nil }
        e.moves = m
        return e
    }

    /// Re-sorts the outline in place: no visible row view is made again unless its process is new. Returns
    /// false, having changed nothing, when an edit cannot be planned or is too large (the caller reloads).
    private func editRows(to newRoots: [Node], oldKids: [String: [Node]], forced: Set<String>) -> Bool {
        guard let rootEdit = Self.rowEdit(from: roots, to: newRoots) else { Prof.count("edit refused: duplicate ids"); return false }
        var kidEdits: [(Node, RowEdit)] = []
        if !flat {
            // Only expanded groups that stay: a collapsed group reads its children again when it is expanded
            // and a removed group takes its rows with it.
            let staying = Set(newRoots.map(\.id))
            for g in roots where staying.contains(g.id) && outline.isItemExpanded(g) {
                guard let old = oldKids[g.id], let e = Self.rowEdit(from: old, to: g.children) else { return false }
                if e.count > 0 { kidEdits.append((g, e)) }
            }
        }
        let total = kidEdits.reduce(rootEdit.count) { $0 + $1.1.count }
        guard total <= Self.maxEdits else {
            if Prof.on { Prof.count("edit refused: \(total / 50 * 50)+ changes (r\(rootEdit.removed.count) m\(rootEdit.moves.count) i\(rootEdit.inserted.count))") }
            return false
        }
        if Prof.on { for _ in 0..<total { Prof.count("row edits") } }
        suppressTracking = true
        defer { suppressTracking = false }
        roots = newRoots
        // No animation: inserts and removes change the table height, and AppKit animates that frame change on the
        // main thread every display frame (about 17% of the Processes view's main thread).
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        NSAnimationContext.current.allowsImplicitAnimation = false
        defer { NSAnimationContext.endGrouping() }
        outline.beginUpdates()
        // Removals first everywhere, so a process that changed group is never in the outline twice.
        for (g, e) in kidEdits where !e.removed.isEmpty { outline.removeItems(at: e.removed, inParent: g, withAnimation: []) }
        if !rootEdit.removed.isEmpty { outline.removeItems(at: rootEdit.removed, inParent: nil, withAnimation: []) }
        for m in rootEdit.moves { outline.moveItem(at: m.from, inParent: nil, to: m.to, inParent: nil) }
        for (g, e) in kidEdits {
            for m in e.moves { outline.moveItem(at: m.from, inParent: g, to: m.to, inParent: g) }
        }
        if !rootEdit.inserted.isEmpty { outline.insertItems(at: rootEdit.inserted, inParent: nil, withAnimation: []) }
        for (g, e) in kidEdits where !e.inserted.isEmpty { outline.insertItems(at: e.inserted, inParent: g, withAnimation: []) }
        outline.endUpdates()
        if !flat {
            for r in newRoots where (expanded.contains(r.id) || forced.contains(r.id)) && !outline.isItemExpanded(r) {
                outline.expandItem(r)
            }
        }
        return true
    }

    /// True when every row of the outline shows the node the model puts there.
    private func outlineMatchesModel() -> Bool {
        var row = 0
        let total = outline.numberOfRows
        for r in roots {
            guard row < total, (outline.item(atRow: row) as? Node) === r else { return false }
            row += 1
            if !flat, outline.isItemExpanded(r) {
                for c in r.children {
                    guard row < total, (outline.item(atRow: row) as? Node) === c else { return false }
                    row += 1
                }
            }
        }
        return row == total
    }

    private func restoreSelection() {
        guard let id = selectedID, let n = nodes[id] else { return }
        let row = outline.row(forItem: n)
        if row >= 0, outline.selectedRow != row {
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
    }

    private var regroupHistory = RegroupHistory()
    private static let exactSort = ProcessInfo.processInfo.environment["LUCID_EXACT_SORT"] == "1"
    private static let measured: Set<SortKey> = [.cpu, .memory, .energy, .gpu, .disk, .netIn, .netOut]

    private func raw(_ n: Node) -> Double? {
        switch sortKey {
        case .cpu: return n.cpu
        case .memory: return n.footprint.map { Double($0) }
        case .energy: return n.energy
        case .gpu: return n.gpu
        case .disk: return n.disk
        case .netIn: return n.netIn
        case .netOut: return n.netOut
        default: return nil
        }
    }

    private func less(_ a: Node, _ b: Node) -> Bool {
        // Sort on the value the cell shows (Fmt.shown*): rows that show the same number stay in name order.
        // LUCID_EXACT_SORT=1 sorts on the raw values (the old way, for A/B).
        func num(_ n: Node) -> Double? {
            if Self.exactSort, Self.measured.contains(sortKey) { return raw(n) }
            switch sortKey {
            case .cpu: return n.cpu.map(Fmt.shownCores)
            case .memory: return n.footprint.map(Fmt.shownBytes)
            case .energy: return n.energy.map(Fmt.shownWatts)
            case .gpu: return n.gpu.map(Fmt.shownPercent)
            case .disk: return n.disk.map(Fmt.shownRate)
            case .netIn: return n.netIn.map(Fmt.shownRate)
            case .netOut: return n.netOut.map(Fmt.shownRate)
            case .threads: return n.threads.map { Double($0) }
            case .procs: return n.isGroup ? Double(n.procCount) : nil
            case .running: return n.startSec > 0 ? Double(n.startSec) : nil
            case .pid: return n.pid > 0 ? Double(n.pid) : nil
            case .name: return nil
            }
        }
        if sortKey == .name {
            if a.sortName != b.sortName { return ascending ? a.sortName < b.sortName : a.sortName > b.sortName }
            return a.id < b.id
        }
        let x = num(a), y = num(b)
        switch (x, y) {
        case (nil, nil): break
        case (nil, _): return false          // unavailable values always at the bottom
        case (_, nil): return true
        case let (x?, y?):
            if x != y {
                // "running" sorts by age: oldest (smallest start) first when descending
                let asc = sortKey == .running ? !ascending : ascending
                return asc ? x < y : x > y
            }
        }
        if a.sortName != b.sortName { return a.sortName < b.sortName }
        return a.id < b.id
    }

    private var scaleGroups = ListScale()
    private var scaleProcs = ListScale()

    /// Keeps the previous top value while the new one is within 15%: bars do not all shift a step on every tick.
    private static func sticky(_ new: Double, _ old: Double, floor: Double) -> Double {
        let n = max(new, floor)
        return abs(n - old) <= old * 0.15 ? old : n
    }

    /// Top value per column, one set for the group rows and one for the process rows (only rows that are on the page).
    private func updateScales() {
        var g = ListScale(cpu: 0, mem: 0, energy: 0, gpu: 0, disk: 0, net: 0), p = g
        func take(_ n: Node, _ s: inout ListScale) {
            if let v = n.cpu { s.cpu = max(s.cpu, v) }
            if let v = n.footprint { s.mem = max(s.mem, Double(v)) }
            if let v = n.energy { s.energy = max(s.energy, v) }
            if let v = n.gpu { s.gpu = max(s.gpu, v) }
            if let v = n.disk { s.disk = max(s.disk, v) }
            if let v = n.netIn { s.net = max(s.net, v) }
            if let v = n.netOut { s.net = max(s.net, v) }
        }
        for r in roots {
            if flat { take(r, &p) } else { take(r, &g) }
            if !flat, outline.isItemExpanded(r) { for c in r.children { take(c, &p) } }
        }
        let ram = Double(max(totalRAM, 1))
        func merge(_ new: ListScale, _ old: ListScale) -> ListScale {
            ListScale(cpu: Self.sticky(new.cpu, old.cpu, floor: 0.25), mem: Self.sticky(new.mem, old.mem, floor: ram * 0.01),
                      energy: Self.sticky(new.energy, old.energy, floor: 0.05), gpu: Self.sticky(new.gpu, old.gpu, floor: 1),
                      disk: Self.sticky(new.disk, old.disk, floor: 1024), net: Self.sticky(new.net, old.net, floor: 1024))
        }
        scaleGroups = merge(g, scaleGroups)
        scaleProcs = merge(p, scaleProcs)
    }

    private func cellContext(now: Int? = nil) -> CellContext {
        CellContext(now: now ?? Int(Date().timeIntervalSince1970), totalRAM: totalRAM, sortKey: sortKey, groups: scaleGroups, procs: scaleProcs)
    }

    func refreshVisible() {
        Prof.count("refreshVisible")
        let range = outline.rows(in: outline.visibleRect)
        guard range.length > 0 else { return }
        updateScales()
        let ctx = cellContext()
        let cols = outline.numberOfColumns
        for row in range.location..<NSMaxRange(range) {
            guard let n = outline.item(atRow: row) as? Node else { continue }
            for col in 0..<cols {
                (outline.view(atColumn: col, row: row, makeIfNecessary: false) as? BaseCell)?.configure(n, ctx: ctx)
            }
        }
    }

    var rowCount: Int { outline.numberOfRows }
    var totalNodeCount: Int { displayedOrder.count }

    // MARK: selection

    /// Selects and reveals a group or process id. Returns false when it is not in this table (e.g. filtered out).
    @discardableResult
    func select(id: String) -> Bool {
        if latest != nil { rebuild() }
        guard let n = nodes[id] else { return false }
        if !flat, !n.isGroup, let gid = membership[id], let g = nodes[gid] {
            expanded.insert(gid)
            suppressTracking = true
            outline.expandItem(g)
            suppressTracking = false
        }
        let row = outline.row(forItem: n)
        guard row >= 0 else { return false }
        selectedID = id
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        outline.scrollRowToVisible(row)
        onSelect?(leads[id] ?? id)
        return true
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !suppressTracking else { return }
        let id = (outline.item(atRow: outline.selectedRow) as? Node)?.id
        if id != selectedID || id == nil {
            selectedID = id
            onSelect?(id.map { leads[$0] ?? $0 })
        }
    }

    // MARK: data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let item else { return roots.count }
        return (item as? Node)?.children.count ?? 0
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let n = item as? Node else { return roots[index] }
        return n.children[index]
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let n = item as? Node else { return false }
        return n.isGroup && !n.children.isEmpty
    }
    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard let n = item as? Node else { return 40 }
        return flat ? 40 : (n.isGroup ? 42 : 36)
    }

    // MARK: delegate

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let n = item as? Node, let col = tableColumn else { return nil }
        let id = col.identifier
        let reuse = NSUserInterfaceItemIdentifier(kind.rawValue + "." + id.rawValue)
        let cell: BaseCell
        if let c = outlineView.makeView(withIdentifier: reuse, owner: nil) as? BaseCell {
            cell = c
        } else {
            let spec = kind.columns.first(where: { $0.key.rawValue == id.rawValue }) ?? kind.columns[0]
            cell = makeListCell(spec)
            cell.identifier = reuse
        }
        if scaleProcs.isInitial && scaleGroups.cpu == ListScale().cpu { updateScales() }   // the bar scales were never computed
        cell.configure(n, ctx: cellContext())
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("ListRow")
        let v = (outlineView.makeView(withIdentifier: id, owner: nil) as? ListRowView) ?? { let r = ListRowView(); r.identifier = id; return r }()
        v.tinted = !flat && ((item as? Node)?.isGroup ?? false)
        return v
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !suppressTracking, let n = notification.userInfo?["NSObject"] as? Node else { return }
        expanded.insert(n.id)
    }
    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !suppressTracking, let n = notification.userInfo?["NSObject"] as? Node else { return }
        expanded.remove(n.id)
    }

    func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let d = outlineView.sortDescriptors.first, let key = d.key, let k = SortKey(rawValue: key) else { return }
        sortKey = k
        ascending = d.ascending
        UserDefaults.standard.set("\(k.rawValue)|\(d.ascending ? 1 : 0)", forKey: "sort.\(kind.rawValue)")
        rebuild(allowEdits: false)      // the user asked: sort now, even with the pointer over the table
        lastSortNs = Libprocish.nowNs()
        refreshVisible()
        outline.headerView?.needsDisplay = true
    }

    // MARK: context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = outline.clickedRow
        guard row >= 0, let n = outline.item(atRow: row) as? Node, let target = RowTarget.find(n.id, in: latest) else { return }
        let allowed = target.allowed

        func add(_ title: String, _ sel: Selector, enabled: Bool = true, tip: String? = nil) {
            let it = NSMenuItem(title: title, action: enabled ? sel : nil, keyEquivalent: "")
            it.target = self
            it.representedObject = n.id
            it.isEnabled = enabled
            if !enabled { it.toolTip = tip }
            menu.addItem(it)
        }
        let reason = allowed.reason
        add("Quit \(target.name)", #selector(menuQuit(_:)), enabled: allowed.canQuit, tip: reason)
        add("Force Quit \(target.name)", #selector(menuForceQuit(_:)), enabled: allowed.canForceQuit, tip: reason)
        menu.addItem(.separator())
        add("Reveal in Finder", #selector(menuReveal(_:)), enabled: target.filePath != nil, tip: "No file is known for this row")
        add("Copy Path", #selector(menuCopyPath(_:)), enabled: target.filePath != nil, tip: "No file is known for this row")
        if target.pidText != nil { add("Copy PID", #selector(menuCopyPID(_:))) }
    }

    private func target(_ sender: Any?) -> RowTarget? {
        guard let id = (sender as? NSMenuItem)?.representedObject as? String else { return nil }
        return RowTarget.find(id, in: latest)
    }
    @objc private func menuQuit(_ s: Any?) {
        guard let t = target(s) else { return }
        RowActions.run(t, force: false, window: outline.window) { _ in }   // the next sample shows the result
    }
    @objc private func menuForceQuit(_ s: Any?) {
        guard let t = target(s) else { return }
        RowActions.run(t, force: true, window: outline.window) { _ in }   // the next sample shows the result
    }
    @objc private func menuReveal(_ s: Any?) { if let t = target(s) { RowActions.reveal(t) } }
    @objc private func menuCopyPath(_ s: Any?) { if let p = target(s)?.filePath { RowActions.copy(p) } }
    @objc private func menuCopyPID(_ s: Any?) { if let p = target(s)?.pidText { RowActions.copy(p) } }
}

/// Outline view whose right-click also selects the row under the pointer (so the inspector follows the menu).
/// Also tracks the pointer for the row hover tint: one tracking area for the whole table, not one per row.
@MainActor
final class ContextOutlineView: NSOutlineView {
    private var hoverRow = -1
    private var tracking: NSTrackingArea?
    /// Whether the row has a context menu (the controller knows which ids resolve to something that can be acted on).
    var hasMenu: ((Int) -> Bool)?
    /// The id of the node under the pointer (nil when none): the Wow layer lights the matching 3D object.
    static var hoverSink: ((String?) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t); tracking = t
    }
    private func setHover(_ row: Int) {
        guard row != hoverRow else { return }
        if hoverRow >= 0, let v = rowView(atRow: hoverRow, makeIfNecessary: false) as? ListRowView { v.hovered = false }
        hoverRow = row
        if row >= 0, let v = rowView(atRow: row, makeIfNecessary: false) as? ListRowView { v.hovered = true }
        Self.hoverSink?(row >= 0 ? (item(atRow: row) as? Node)?.id : nil)
    }
    override func mouseMoved(with event: NSEvent) { setHover(row(at: convert(event.locationInWindow, from: nil))) }
    override func mouseExited(with event: NSEvent) { setHover(-1) }
    override func scrollWheel(with event: NSEvent) { setHover(-1); super.scrollWheel(with: event) }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0, selectedRow != row { selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        if row >= 0, hasMenu?(row) == false { return nil }
        return super.menu(for: event)
    }
}

enum Libprocish {
    static func nowNs() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
}
