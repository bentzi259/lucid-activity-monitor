import AppKit
import SwiftUI
import LucidCore
import LucidInsight
import LucidDesign

/// Where the explanation text of the inspector comes from: measured facts, the curated knowledge base, or the on-device AI guess.
public enum InspectorSource: Sendable {
    case facts, curated, ai
}

/// Test and demo seams. The shell never sets these.
public struct InspectorHooks {
    /// Replaces FactsProvider (the demo injects labelled sample facts while the real provider is a stub).
    public var facts: (@Sendable (ProcessRecord, Snapshot) async -> ProcessFacts)?
    public var allowedForProcess: ((ProcessRecord) -> AllowedActions)?
    public var allowedForGroup: ((GroupRecord) -> AllowedActions)?
    public init() {}
}

/// Right-hand inspector: what the selected app or process is, its live numbers, its facts and its actions.
/// The shell calls `update` every tick (1 Hz) with the current selection id (group id or process id).
/// A tick changes text and charts in place. Layout is rebuilt only when the selection changes or its facts arrive.
@MainActor
public final class InspectorViewController: NSViewController {
    public weak var delegate: PanelsDelegate?
    public var hooks = InspectorHooks()
    /// Source badge under the header.
    public var source: InspectorSource = .facts { didSet { applyBadge() } }

    private let facts: FactsProvider
    private let series: SeriesSource?

    // views
    private var scroll: NSScrollView!
    private let root = vStack([], spacing: 12, insets: NSEdgeInsets(top: 8, left: 0, bottom: 24, right: 0))
    private let emptyBox = NSStackView()
    private let emptyTitle = makeLabel("Nothing selected", font: NSFont.systemFont(ofSize: 15, weight: .semibold), alignment: .center)
    private let emptyText = makeLabel("Pick an app or a process in the list. You will see what it is, what it uses and whether you can quit it.",
                                      font: PT.bodyFont, color: .secondaryLabelColor, lines: 0, alignment: .center)
    private let detailBox = vStack([], spacing: 16)

    private let model = InspectorHeroModel()
    private var hero: NSHostingView<InspectorHeroView>!
    private var lower: VStack!
    private var lastSnap: Snapshot?
    private var currentEntry: KBEntry?
    private var usesKBTags = false
    private var procsCardView: NSView!

    private let factsTitle = hudTitle("ABOUT THIS PROCESS")
    private let factsBody = vStack([], spacing: 11)

    private let procsBox = vStack([], spacing: 4)
    private let procsTitle = hudTitle("BIGGEST PROCESSES")
    private let procsCount = makeLabel("", font: PT.captionFont, color: .tertiaryLabelColor, alignment: .right)
    private var procRows: [ProcRow] = []

    private let actionsBox = vStack([], spacing: 9)
    private let verdictPill = Pill()
    private let verdictText = makeLabel("", font: PT.bodyFont, color: NSColor.labelColor, lines: 0)
    private let quitButton = NSButton(title: "Quit", target: nil, action: nil)
    private let forceButton = NSButton(title: "Force Quit", target: nil, action: nil)
    private let revealButton = NSButton(title: "Show in Finder", target: nil, action: nil)
    private let copyButton = NSButton(title: "Copy Path", target: nil, action: nil)
    private let feedback = makeLabel("", font: PT.captionFont, color: .secondaryLabelColor, lines: 0)

    // state
    private var currentID: String?
    private var generation = 0
    // On-device AI guess for processes with no KB entry: on demand, cached, cancelled when the selection changes.
    private lazy var aiExplainer = AIExplainer(client: AppleModelClient())
    private var aiTask: Task<Void, Never>?
    private var aiState: AIUIState = .hidden(tooltip: nil)
    private var allowed = AllowedActions(canQuit: false, canForceQuit: false)
    private var targetPath: String?
    private var targetProcess: ProcessRecord?
    private var identityRow: NSView?
    private var identityKey = ""
    private var baseName = ""
    private var baseSubtitle = ""
    private var targetGroup: GroupRecord?
    private var lastNow = 0
    private var copyResetTask: Task<Void, Never>?

    public init(facts: FactsProvider, series: SeriesSource?) {
        self.facts = facts
        self.series = series
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Height of the whole inspector content at the current width (for hosts that size to content, e.g. snapshots).
    public var contentHeight: CGFloat {
        view.layoutSubtreeIfNeeded()
        return scroll.documentView?.frame.height ?? 0
    }

    // MARK: build

    public override func loadView() {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 330, height: 700))
        view = host
        scroll = makeScroll(content: root, in: host)

        // empty state
        // The app's own icon (the Lucid lens) when the bundle has one; the demo targets fall back to a symbol.
        let sym: NSImageView
        if Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") != nil, let icon = NSApp?.applicationIconImage {
            sym = NSImageView(image: icon)
            sym.imageScaling = .scaleProportionallyUpOrDown
            sym.widthAnchor.constraint(equalToConstant: 72).isActive = true
            sym.heightAnchor.constraint(equalToConstant: 72).isActive = true
        } else {
            sym = NSImageView(image: NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: nil) ?? NSImage())
            sym.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 30, weight: .light)
            sym.contentTintColor = .tertiaryLabelColor
        }
        emptyBox.orientation = .vertical
        emptyBox.alignment = .centerX
        emptyBox.spacing = 8
        emptyBox.translatesAutoresizingMaskIntoConstraints = false
        emptyBox.edgeInsets = NSEdgeInsets(top: 70, left: 10, bottom: 0, right: 10)
        emptyBox.setViews([sym, emptyTitle, emptyText], in: .top)
        emptyText.widthAnchor.constraint(lessThanOrEqualToConstant: 260).isActive = true

        // the SwiftUI top: header, tags, what it is, why this much, family, numbers, charts
        model.onSelect = { [weak self] id in self?.delegate?.panels(select: id) }
        hero = NSHostingView(rootView: InspectorHeroView(model: model))
        hero.translatesAutoresizingMaskIntoConstraints = false
        hero.sizingOptions = [.intrinsicContentSize]

        // facts
        let factsBox = glassCard([factsTitle, factsBody], spacing: 10)

        // processes (groups)
        let procHead = hStack([procsTitle, procsCount], spacing: 6)
        procsTitle.setContentHuggingPriority(.required, for: .horizontal)
        procsCount.setContentHuggingPriority(.defaultLow, for: .horizontal)
        procsBox.addArrangedSubview(procHead)
        procsBox.setCustomSpacing(8, after: procHead)
        for _ in 0..<8 {
            let r = ProcRow()
            procRows.append(r)
            procsBox.addArrangedSubview(r)
        }

        // actions
        let verdictTitle = hudTitle("SAFE TO QUIT?")
        let verdict = hStack([verdictPill, verdictText], spacing: 8, alignment: .top)
        verdictText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for (b, sel) in [(quitButton, #selector(quitTapped)), (forceButton, #selector(forceTapped)),
                         (revealButton, #selector(revealTapped)), (copyButton, #selector(copyTapped))] {
            b.target = self; b.action = sel
            b.bezelStyle = .rounded
            b.controlSize = .large
            b.translatesAutoresizingMaskIntoConstraints = false
        }
        forceButton.hasDestructiveAction = true
        let mainRow = hStack([quitButton, forceButton], spacing: 8)
        mainRow.distribution = .fillEqually
        let secRow = hStack([revealButton, copyButton], spacing: 8)
        secRow.distribution = .fillEqually
        actionsBox.set([verdictTitle, verdict, mainRow, secRow, feedback])
        actionsBox.setCustomSpacing(12, after: verdict)
        actionsBox.setCustomSpacing(6, after: mainRow)
        feedback.isHidden = true

        let procsCard = glassCard([procsBox], spacing: 0)
        procsCardView = procsCard
        let actionsCard = glassCard([actionsBox], spacing: 0)
        lower = vStack([procsCard, factsBox, actionsCard], spacing: 12, insets: NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 14))
        detailBox.set([hero, lower])
        root.set([emptyBox, detailBox])
        detailBox.isHidden = true
    }

    private func applyBadge() {
        guard isViewLoaded else { return }
        refreshTags()
    }

    private var sourceTag: HeroTag {
        switch source {
        case .facts: HeroTag(text: "FACTS", tone: .dim, tip: "Built from what this Mac reports about the process: path, signature, launchd, parents.")
        case .curated: HeroTag(text: "CURATED", tone: .cyan, tip: "Written and checked by hand.")
        case .ai: HeroTag(text: "AI", tone: .amber, tip: "Written by the on-device model. Check before you rely on it.")
        }
    }

    /// category \u{00B7} normal/check \u{00B7} confidence, from the curated entry. No entry: say so, never invent a rating.
    private func refreshTags() {
        var tags: [HeroTag] = []
        if let e = currentEntry, let snap = lastSnap {
            tags.append(HeroTag(text: e.category.uppercased(), tone: .violet, tip: "Category in the knowledge base."))
            let g = targetGroup
            let v = InspectorVerdict.evaluate(entry: e, cpuCores: g?.cpuCores ?? targetProcess?.cpuCores,
                                              footprint: g?.footprint ?? targetProcess?.footprint, totalMemory: snap.memory.total)
            switch v {
            case .normal: tags.append(HeroTag(text: "NORMAL", tone: .cyan, tip: e.isNormal ?? "Nothing unusual for what this is, at the current load."))
            case .check: tags.append(HeroTag(text: "CHECK", tone: .amber,
                                             tip: "Using a lot right now (1 core or more, or 5% or more of the RAM) and the knowledge base gives no reason for it."))
            case .notRated: break
            }
            let c = e.confidence
            tags.append(HeroTag(text: "\(c.rawValue.uppercased()) CONFIDENCE", tone: c == .high ? .cyan : (c == .medium ? .violet : .dim),
                                tip: e.confidenceNote ?? "How sure the knowledge base is about this explanation."))
        } else if currentID != nil {
            var tip = "No entry in the knowledge base for this one. The facts below come from this Mac only."
            if case .hidden(let why?) = aiState { tip += " " + why }
            tags.append(HeroTag(text: "NOT RATED", tone: .dim, tip: tip))
            if case .guess(let g) = aiState {
                tags.append(HeroTag(text: "AI GUESS \u{00B7} ON-DEVICE", tone: .ai,
                                    tip: "Guessed by Apple's on-device model from facts read on this Mac. Nothing leaves this Mac. It can be wrong; it is not a rating."))
                tags.append(HeroTag(text: "\u{2248} " + g.category.rawValue.uppercased(), tone: .ai, tip: "Category guessed by the on-device model."))
            }
        }
        tags.append(sourceTag)
        if model.tags != tags { model.tags = tags }
    }

    // MARK: update (1 Hz)

    private enum Sel {
        case group(GroupRecord)
        case process(ProcessRecord, GroupRecord?)
    }

    private func resolve(_ id: String, _ snap: Snapshot) -> Sel? {
        for g in snap.groups where g.id == id { return .group(g) }
        for g in snap.groups {
            for p in g.processes where p.id == id { return .process(p, g) }
        }
        return nil
    }

    /// selectedID: a GroupRecord.id or ProcessRecord.id, or nil for "nothing selected".
    public func update(selectedID: String?, snapshot: Snapshot) {
        _ = view
        guard let id = selectedID else { showEmpty(ended: false); return }
        guard let sel = resolve(id, snapshot) else { showEmpty(ended: true); return }
        lastNow = Int(Date().timeIntervalSince1970)
        lastSnap = snapshot
        if id != currentID {
            currentID = id
            generation += 1
            selectionChanged(sel, snapshot)
        }
        switch sel {
        case .group(let g): refresh(group: g)
        case .process(let p, _): refresh(process: p)
        }
        fetchSeries(id: id)
    }

    private func showEmpty(ended: Bool) {
        if currentID != nil || emptyBox.isHidden {
            currentID = nil
            generation += 1
            cancelAI()
        }
        let t = ended ? "This is no longer running" : "Nothing selected"
        let d = ended ? "The process you picked has quit. Pick another one in the list."
                      : "Pick an app or a process in the list. You will see what it is, what it uses and whether you can quit it."
        setText(emptyTitle, t); setText(emptyText, d)
        if !detailBox.isHidden { detailBox.isHidden = true }
        if emptyBox.isHidden { emptyBox.isHidden = false }
    }

    // MARK: numbers (every tick; the SwiftUI model rolls them)

    private func set<T: Equatable>(_ kp: ReferenceWritableKeyPath<InspectorHeroModel, T>, _ v: T) {
        if model[keyPath: kp] != v { model[keyPath: kp] = v }
    }

    private func metric(_ text: String?, tip: String? = nil) -> HeroMetric {
        HeroMetric(value: text ?? PanelFmt.dash, tip: text == nil ? (tip ?? Fmt.unavailableTip) : nil)
    }

    /// The label a provider found for this process (Claude Code session title, tool and project, VS Code role ...):
    /// it becomes the title, the real name moves to the small line, and a "WHY THIS LABEL?" row says where it came from.
    private func applyIdentity(_ p: ProcessRecord) {
        guard !baseName.isEmpty else { return }
        let v = IdentityStore.shared.view()
        let ident = v.identity(pid: p.pid, startSec: p.startSec)
        let note = v.insightText(pid: p.pid, identity: ident)
        let key = "\(ident?.title ?? "")|\(ident?.subtitle ?? "")|\(note ?? "")|\(ident?.status ?? "")|\(ident?.ports ?? [])"
        guard key != identityKey else { return }
        identityKey = key
        if let ident, ident.title != baseName {
            set(\.name, ident.title)
            set(\.subtitle, baseName + " \u{00B7} " + baseSubtitle)
        } else {
            set(\.name, baseName)
            set(\.subtitle, baseSubtitle)
        }
        if let old = identityRow { factsBody.removeArrangedSubview(old); old.removeFromSuperview(); identityRow = nil }
        guard ident != nil || note != nil else { return }
        var lines: [String] = []
        if let i = ident {
            lines.append(i.source)
            if let st = i.status { lines.append("Status: \(st)") }
            if let pr = i.project { lines.append("Project: \(pr)" + (i.branch.map { ", \($0)" } ?? "")) }
            if !i.ports.isEmpty { lines.append("Listening on " + i.ports.map { ":\($0)" }.joined(separator: " ")) }
            if let c = i.command { lines.append("Command: " + c) }
        }
        if let n = note { lines.append(n) }
        let l = makeLabel(lines.joined(separator: "\n"), lines: 0)
        l.isSelectable = true
        let row = factRow(ident == nil ? "WHAT IT IS DOING" : "WHY THIS LABEL?", l)
        factsBody.insertArrangedSubview(row, at: 0)
        identityRow = row
    }

    private func refresh(process p: ProcessRecord) {
        targetProcess = p   // the fresh record every tick: the Why rows, sentence and verdict tag read it
        applyIdentity(p)
        set(\.mem, metric(p.footprint.map(Fmt.bytes)))
        set(\.cpu, metric(p.cpuCores.map(PanelFmt.coresTile), tip: Fmt.unavailableTip))
        set(\.energy, metric(p.energyW.map(Fmt.watts), tip: Fmt.unavailableTip))
        set(\.gpu, metric(p.gpuPercent.map(Fmt.percent), tip: Fmt.unavailableTip))
        set(\.net, netMetric(p.netInBytesPerSec, p.netOutBytesPerSec))
        set(\.running, HeroMetric(value: Fmt.age(since: p.startSec, now: lastNow)))
        set(\.cpuNow, p.cpuCores.map(Fmt.cores) ?? PanelFmt.dash)
        set(\.memNow, p.footprint.map(Fmt.bytes) ?? PanelFmt.dash)
        if let snap = lastSnap { refreshWhy(snap) }
        refreshTags()
    }

    /// "App \u{00B7} 13 processes": refreshed every tick, the count changes while the group is selected.
    private func groupKind(_ g: GroupRecord) -> String {
        let n = g.processes.count
        switch g.kind {
        case .app: return "App \u{00B7} \(n) \(n == 1 ? "process" : "processes")"
        case .system: return "macOS and other users \u{00B7} \(n) processes"
        case .other: return "Your other processes \u{00B7} \(n) \(n == 1 ? "process" : "processes")"
        }
    }

    private func refresh(group g: GroupRecord) {
        targetGroup = g   // the fresh record every tick: the Why rows, sentence and verdict tag read it
        set(\.subtitle, groupKind(g))
        set(\.mem, metric(g.footprint.map(Fmt.bytes), tip: g.unavailableCount > 0 ? "\(g.unavailableCount) processes could not be read" : nil))
        set(\.cpu, metric(g.cpuCores.map(PanelFmt.coresTile)))
        set(\.energy, metric(g.energyW.map(Fmt.watts)))
        set(\.gpu, metric(g.gpuPercent.map(Fmt.percent)))
        set(\.net, netMetric(g.netInBytesPerSec, g.netOutBytesPerSec))
        set(\.running, HeroMetric(value: Fmt.age(since: g.startSec, now: lastNow)))
        set(\.cpuNow, g.cpuCores.map(Fmt.cores) ?? PanelFmt.dash)
        set(\.memNow, g.footprint.map(Fmt.bytes) ?? PanelFmt.dash)
        if let snap = lastSnap { refreshWhy(snap) }
        refreshTags()

        // top 8 by memory, in place
        let top = g.processes.sorted { ($0.footprint ?? 0) > ($1.footprint ?? 0) }.prefix(8)
        setText(procsCount, g.processes.count > 8 ? "top 8 of \(g.processes.count)" : "\(g.processes.count)")
        for (i, row) in procRows.enumerated() {
            if i < top.count {
                let p = top[top.startIndex + i]
                row.isHidden = false
                row.set(p, onSelect: { [weak self] in self?.delegate?.panels(select: p.id) })
            } else if !row.isHidden { row.isHidden = true }
        }
    }

    private func netMetric(_ i: Double?, _ o: Double?) -> HeroMetric {
        guard let t = PanelFmt.sum(i, o) else { return HeroMetric(value: PanelFmt.dash, tip: Fmt.unavailableTip) }
        return HeroMetric(value: Fmt.rate(t), tip: "in \(Fmt.rate(i ?? 0)), out \(Fmt.rate(o ?? 0))")
    }

    // MARK: why this much (F3)

    private func shortPct(_ f: Double) -> String {
        let p = f * 100
        return p <= 0 ? "0%" : (p < 0.1 ? "<0.1%" : (p < 10 ? String(format: "%.1f%%", p) : String(format: "%.0f%%", p)))
    }

    private func refreshWhy(_ snap: Snapshot) {
        let total = snap.memory.total
        let cores = snap.system.cpuCoresTotal
        let tipNone = "could not be read: \(Fmt.unavailableTip)"
        var rows: [WhyRow]
        var name = "", memPart: UInt64? = nil, appPart: GroupRecord? = nil, processCount = 1
        if let g = targetGroup {
            rows = WhyThisMuch.rows(group: g, snapshot: snap)
            name = g.name; memPart = g.footprint; processCount = g.processes.count
        } else if let p = targetProcess {
            let app = snap.groups.first(where: { $0.id == p.groupID }).flatMap { $0.kind == .app ? $0 : nil }
            rows = WhyThisMuch.rows(process: p, group: app, snapshot: snap)
            name = p.name; memPart = p.footprint; appPart = app
        } else { return }

        var out: [HeroWhyRow] = []
        for r in rows {
            let part = r.part, whole = r.whole
            func b(_ v: Double?) -> String { v.map { Fmt.bytes(UInt64($0)) } ?? PanelFmt.dash }
            let pctText = r.fraction.map(shortPct) ?? PanelFmt.dash
            switch r.kind {
            case .thisVsApp:
                out.append(HeroWhyRow(id: "a", label: "THIS PROCESS VS ITS APP", fraction: r.fraction, percent: pctText,
                                      detail: r.fraction == nil ? "not measured" : "\(b(part)) of \(b(whole))", tone: 0, strip: 0,
                                      tip: r.fraction == nil ? tipNone : "\(name) holds \(b(part)) of the \(b(whole)) the whole app holds."))
            case .topProcessVsApp:
                out.append(HeroWhyRow(id: "a", label: "BIGGEST PROCESS VS THE APP", fraction: r.fraction, percent: pctText,
                                      detail: r.fraction == nil ? "not measured" : "\(b(part)) of \(b(whole))", tone: 0, strip: 0,
                                      tip: "The biggest single process of this app, against all of it."))
            case .appVsMemory:
                let isApp = targetGroup != nil || appPart != nil
                out.append(HeroWhyRow(id: "b", label: isApp ? "ITS APP VS ALL MEMORY" : "THIS PROCESS VS ALL MEMORY", fraction: r.fraction, percent: pctText,
                                      detail: r.fraction == nil ? "not measured" : "\(b(part)) of \(b(whole))", tone: 1, strip: 0,
                                      tip: r.fraction == nil ? tipNone : "Share of the \(Fmt.bytes(total)) of memory in this Mac (footprint, as Activity Monitor counts it)."))
            case .cpuVsCores:
                out.append(HeroWhyRow(id: "c", label: "CPU VS \(cores) CORES", fraction: r.fraction, percent: pctText,
                                      detail: r.fraction == nil ? "not measured" : "\(PanelFmt.coresNumber(part ?? 0)) of \(cores) cores", tone: 2,
                                      strip: cores > 0 && cores <= 24 ? cores : 0,
                                      tip: r.fraction == nil ? tipNone : "CPU over the last 2 seconds; 1 core fully busy is 1.0."))
            case .energyVsMac:
                out.append(HeroWhyRow(id: "d", label: "ENERGY VS WHOLE-MAC POWER", fraction: r.fraction, percent: pctText,
                                      detail: r.fraction == nil ? "not measured" : "\(Fmt.watts(part ?? 0)) of \(Fmt.watts(whole ?? 0))", tone: 3, strip: 0,
                                      tip: r.fraction == nil ? (whole == nil ? "Whole-Mac power is not readable on this Mac right now." : tipNone)
                                                             : "Energy the process is charged for, against what the whole Mac draws (SMC)."))
            }
        }
        set(\.whyRows, out)

        var text: String
        if let m = memPart {
            text = "\(name) holds \(Fmt.bytes(m))"
            if total > 0 { text += ", \(shortPct(min(Double(m) / Double(total), 1))) of this Mac\u{2019}s \(Fmt.bytes(total))" }
            if targetGroup != nil {
                text += processCount > 1 ? ", across \(processCount) processes." : "."
            } else if let app = appPart, app.processes.count > 1, let ag = app.footprint, ag > 0 {
                text += ", and \(shortPct(min(Double(m) / Double(ag), 1))) of what \(app.name) holds in total (\(Fmt.bytes(ag)) across \(app.processes.count) processes)."
            } else { text += "." }
        } else {
            text = "Memory could not be read for \(name) (\(Fmt.unavailableTip))."
        }
        let cpu = targetGroup?.cpuCores ?? targetProcess?.cpuCores
        if let c = cpu, cores > 0 { text += c < 0.005 ? " It is idle right now." : " It is using \(PanelFmt.coresNumber(c)) of \(cores) cores." }
        set(\.whySentence, text)
    }

    private func fetchSeries(id: String) {
        guard let series else { return }
        let gen = generation
        Task { [weak self] in
            let c = await series.series(id: id, metric: .cpu, seconds: 60)
            let m = await series.series(id: id, metric: .memory, seconds: 60)
            guard let self, self.generation == gen else { return }
            self.set(\.cpuSeries, c)
            self.set(\.memSeries, m)
        }
    }

    // MARK: selection change (layout rebuild happens here, once)

    private func outerApp(of path: String) -> String? {
        guard let r = path.range(of: ".app/") else { return path.hasSuffix(".app") ? path : nil }
        return String(path[..<path.index(r.lowerBound, offsetBy: 4)])
    }

    private func isSystemPath(_ p: String) -> Bool {
        ["/System/", "/usr/", "/sbin/", "/bin/", "/Library/Apple/", "/Library/Developer/CommandLineTools/"].contains { p.hasPrefix($0) }
    }

    private var animated: Bool { UserDefaults.standard.string(forKey: "motion") != "still" }

    private func selectionChanged(_ sel: Sel, _ snap: Snapshot) {
        emptyBox.isHidden = true
        detailBox.isHidden = false
        // Top = minus the top inset (the toolbar height): y 0 would leave the header under the toolbar.
        scroll.contentView.scroll(to: NSPoint(x: 0, y: -scroll.contentView.contentInsets.top))
        scroll.reflectScrolledClipView(scroll.contentView)
        copyResetTask?.cancel(); copyButton.title = "Copy Path"
        feedback.isHidden = true
        cancelAI()
        clearFacts()
        addFactsPlaceholder()
        model.animated = animated
        // The cards under the hero fade in; the hero cross-fades itself (key change).
        if animated {
            lower.alphaValue = 0
            NSAnimationContext.runAnimationGroup { c in c.duration = 0.22; lower.animator().alphaValue = 1 }
        } else { lower.alphaValue = 1 }

        model.whyReasons = []
        model.oneLiner = nil
        model.cpuSeries = []; model.memSeries = []
        currentEntry = nil
        switch sel {
        case .group(let g):
            targetGroup = g; targetProcess = nil; targetPath = g.bundlePath
            model.key = g.id
            model.isGroup = true
            model.name = g.name
            model.subtitle = groupKind(g)
            baseName = ""; identityKey = ""
            if let r = identityRow { factsBody.removeArrangedSubview(r); r.removeFromSuperview(); identityRow = nil }
            model.pidText = nil
            model.family = []
            if let b = g.bundlePath { model.iconPath = b } else { model.iconPath = nil; model.iconSymbol = g.kind == .system ? "gearshape.2" : "terminal" }
            setHud(factsTitle, g.kind == .app ? "ABOUT THIS APP" : "ABOUT THESE PROCESSES")
            procsCardView.isHidden = false
            allowed = hooks.allowedForGroup?(g) ?? ActionPolicy.allowed(for: g)
            currentEntry = KB.entry(for: g)
            // facts come from the main process of the app
            let lead = leadProcess(of: g)
            if let lead { loadFacts(for: lead, snap: snap, isGroup: true) } else { clearFacts(); factsTitle.isHidden = true }
        case .process(let p, let g):
            targetProcess = p; targetGroup = nil; targetPath = p.path.isEmpty ? nil : p.path
            model.key = p.id
            model.isGroup = false
            model.name = p.name
            let app = g?.kind == .app ? g!.name : nil
            model.subtitle = isSystemPath(p.path) ? "macOS system process" : (app ?? "Process")
            baseName = p.name; baseSubtitle = model.subtitle
            identityKey = "\u{0}"
            model.pidText = "pid \(p.pid) \u{00B7} runs as \(PanelFmt.userName(p.uid))"
            if let a = outerApp(of: p.path) { model.iconPath = a } else if !p.path.isEmpty { model.iconPath = p.path } else { model.iconPath = nil; model.iconSymbol = "gearshape" }
            model.family = Family.nodes(Family.steps(of: p, in: snap), limit: 6)
            setHud(factsTitle, "ABOUT THIS PROCESS")
            procsCardView.isHidden = true
            allowed = hooks.allowedForProcess?(p) ?? ActionPolicy.allowed(for: p)
            currentEntry = KB.entry(for: p)
            loadFacts(for: p, snap: snap, isGroup: false)
        }
        if let c = currentEntry { model.oneLiner = c.oneLiner }
        #if DEBUG
        // Test hook (debug builds only): LUCID_INSPECTOR_SCROLL=<points> scrolls the inspector so a snapshot can show its lower sections.
        if let y = ProcessInfo.processInfo.environment["LUCID_INSPECTOR_SCROLL"].flatMap(Double.init) {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(0.4))
                guard let self else { return }
                self.scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                self.scroll.reflectScrolledClipView(self.scroll.contentView)
            }
        }
        #endif
        refreshTags()
        configureActions()
    }

    private func leadProcess(of g: GroupRecord) -> ProcessRecord? {
        if let b = g.bundlePath, let m = g.processes.first(where: { $0.path.hasPrefix(b + "/Contents/MacOS/") }) { return m }
        if let b = g.bundlePath, let m = g.processes.first(where: { AppPaths.isMainExecutable($0.path, ofAppLike: b) }) { return m }
        return g.processes.max { ($0.footprint ?? 0) < ($1.footprint ?? 0) }
    }

    // MARK: facts

    private func clearFacts() {
        identityRow = nil
        identityKey = "\u{0}"
        for v in factsBody.arrangedSubviews { factsBody.removeArrangedSubview(v); v.removeFromSuperview() }
        factsTitle.isHidden = false
    }

    private func addFactsPlaceholder() {
        factsBody.addArrangedSubview(makeLabel("Looking this up\u{2026}", font: PT.bodyFont, color: .tertiaryLabelColor))
    }

    // MARK: AI guess (on-device, on demand)

    private func cancelAI() {
        aiTask?.cancel(); aiTask = nil
        aiState = .hidden(tooltip: nil)
        model.aiLoading = false; model.aiText = nil; model.aiNote = nil
    }

    private func applyAI(_ st: AIUIState) {
        aiState = st
        switch st {
        case .hidden: model.aiLoading = false; model.aiText = nil; model.aiNote = nil
        case .loading: model.aiLoading = true; model.aiText = nil; model.aiNote = nil
        case .guess(let g):
            model.aiLoading = false; model.aiText = g.explanation
            model.aiNote = g.safeToQuit ? "The guess is that it is normally safe to quit." : nil
        }
        refreshTags()
    }

    /// Only for a selection with no KB entry; one request at most, none when the answer is cached.
    private func startAI(facts f: ProcessFacts, process p: ProcessRecord, hasKB: Bool) {
        aiTask?.cancel(); aiTask = nil
        guard !hasKB else { applyAI(.hidden(tooltip: nil)); return }
        let explainer = aiExplainer
        let avail = explainer.availability
        guard avail == .available else { applyAI(AIUI.state(hasKBEntry: false, availability: avail, cached: nil, inFlight: false)); return }
        let input = AIInput.make(process: p, facts: f)
        let gen = generation
        aiTask = Task { [weak self] in
            if let c = await explainer.cached(input) {
                guard let self, self.generation == gen, !Task.isCancelled else { return }
                self.applyAI(.guess(c)); return
            }
            guard let self, self.generation == gen, !Task.isCancelled else { return }
            self.applyAI(AIUI.state(hasKBEntry: false, availability: avail, cached: nil, inFlight: true))
            let r = await explainer.explain(input)
            guard self.generation == gen, !Task.isCancelled else { return }
            self.applyAI(r.map { .guess($0.guess) } ?? .hidden(tooltip: nil))
        }
    }

    private func loadFacts(for p: ProcessRecord, snap: Snapshot, isGroup: Bool) {
        let gen = generation
        let provider = facts
        let override = hooks.facts
        Task { [weak self] in
            let f: ProcessFacts
            if let override { f = await override(p, snap) } else { f = await provider.facts(for: p, in: snap) }
            guard let self, self.generation == gen else { return }   // a late answer for an old selection is dropped
            self.renderFacts(f, process: p, snap: snap, isGroup: isGroup)
        }
    }

    /// The curated explanation (docs/KB.md), word for word from the entry: what it does, why it can use a lot of
    /// what it uses a lot of right now, whether that is normal, what to do, sources. Nothing is made up here.
    /// The KB's reasons for what it uses a lot of at the moment it is selected. Shown in the "Why this much" card.
    private func whyReasons(_ e: KBEntry, process p: ProcessRecord, isGroup: Bool) -> [(title: String, text: String)] {
        guard let w = e.whyHigh else { return [] }
        let g = isGroup ? targetGroup : nil
        let cpu = g?.cpuCores ?? p.cpuCores ?? 0
        let mem = Double(g?.footprint ?? p.footprint ?? 0)
        let watts = g?.energyW ?? p.energyW ?? 0
        let disk = g?.diskBytesPerSec ?? p.diskBytesPerSec ?? 0
        let net = (g?.netInBytesPerSec ?? p.netInBytesPerSec ?? 0) + (g?.netOutBytesPerSec ?? p.netOutBytesPerSec ?? 0)
        let picks: [(Bool, String?, String)] = [
            (mem >= 300 * 1_048_576, w.ram, "WHY THE MEMORY"),
            (cpu >= 0.25, w.cpu, "WHY THE CPU"),
            (watts >= 1, w.energy, "WHY THE ENERGY"),
            (disk >= 1_048_576, w.disk, "WHY THE READS AND WRITES"),
            (net >= 262_144, w.network, "WHY THE NETWORK"),
        ]
        return picks.compactMap { on, text, title in on ? text.map { (title, $0) } : nil }
    }

    private func kbRows(_ e: KBEntry, process p: ProcessRecord, isGroup: Bool) -> [NSView] {
        var rows: [NSView] = [factRow("WHAT IT DOES", makeLabel(e.whatItDoes, lines: 0))]
        if let n = e.isNormal { rows.append(factRow("IS THIS NORMAL?", makeLabel(n, lines: 0))) }
        if let d = e.whatToDo, !d.isEmpty {
            rows.append(factRow("WHAT YOU CAN DO", makeLabel(d.map { "\u{2022} " + $0 }.joined(separator: "\n"), lines: 0)))
        }
        if let st = e.ifStopped { rows.append(factRow("IF IT STOPS", makeLabel(st, lines: 0))) }
        if e.confidence == .low {
            rows.append(makeLabel("Low confidence: what this one is for could not be confirmed from documentation.",
                                  font: PT.captionFont, color: .secondaryLabelColor, lines: 0))
        }
        if let src = kbSources(e.sources) { rows.append(factRow("SOURCES", src)) }
        return rows
    }

    /// Source references of a KB entry as links: published pages, manual pages, launchd files, Info.plist files.
    /// Internal tags ("path:...") are not shown.
    private func kbSources(_ refs: [String]) -> NSView? {
        var items: [NSView] = []
        func link(_ text: String, tip: String, _ action: @escaping () -> Void) {
            let l = LinkLabel(text, font: PT.captionFont, color: .linkColor, lines: 2)
            l.onClick = action
            l.toolTip = tip
            items.append(l)
        }
        for r in refs {
            if let src = KB.index.sourceTable[r], let u = URL(string: src.url) {
                link("\(src.title) (\(src.publisher))", tip: src.url) { NSWorkspace.shared.open(u) }
            } else if r.hasPrefix("https://"), let u = URL(string: r) {
                link(u.host.map { $0 + u.path } ?? r, tip: r) { NSWorkspace.shared.open(u) }
            } else if r.hasPrefix("man:") {
                let page = String(r.dropFirst(4))
                let name = page.split(separator: "(").first.map(String.init) ?? page
                link("\(page) manual page", tip: "Open in Terminal's manual viewer") {
                    if let u = URL(string: "x-man-page://\(name)") { NSWorkspace.shared.open(u) }
                }
            } else if r.hasPrefix("plist:") || r.hasPrefix("info:") {
                let path = String(r.drop(while: { $0 != ":" }).dropFirst())
                link(PanelFmt.breakablePath(path), tip: "Show in Finder") { [weak self] in self?.reveal(path) }
            }
        }
        return items.isEmpty ? nil : vStack(items, spacing: 3)
    }

    private func factRow(_ title: String, _ content: NSView) -> NSView {
        let s = vStack([hudTitle(title), content], spacing: 4)
        return s
    }

    private func signerText(_ s: SignerInfo) -> (String, NSColor) {
        switch s.kind {
        case .apple: return ("Apple", .labelColor)
        case .appStore: return ("Mac App Store", .labelColor)
        case .developerID(let team, let name): return ("Developer ID: \(name) (\(team))", .labelColor)
        case .adHoc: return ("ad-hoc", PT.caution)
        case .unsigned: return ("unsigned", PT.bad)
        case .unknown: return ("could not be read", .secondaryLabelColor)
        }
    }

    private func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    private func renderFacts(_ f: ProcessFacts, process p: ProcessRecord, snap: Snapshot, isGroup: Bool) {
        clearFacts()
        // The curated explanation (KB). For an app: the entry of its main executable, never the one of the
        // process the facts came from (the biggest one, often a helper such as a browser renderer).
        let kb = isGroup ? targetGroup.flatMap { KB.entry(for: $0) } : f.kbEntry
        let line = kb?.oneLiner ?? f.summary
        withAnimation(model.animated ? .easeInOut(duration: 0.22) : nil) {
            model.oneLiner = line.isEmpty ? nil : line
            currentEntry = kb
            refreshTags()
            model.whyReasons = kb.map { whyReasons($0, process: p, isGroup: isGroup) } ?? []
        }
        startAI(facts: f, process: p, hasKB: kb != nil)
        var rows: [NSView] = []
        if let e = kb { rows += kbRows(e, process: p, isGroup: isGroup) }

        let path = isGroup ? (targetGroup?.bundlePath ?? f.path) : f.path
        if !path.isEmpty {
            let l = LinkLabel(PanelFmt.breakablePath(path), font: NSFont.systemFont(ofSize: 12), color: .labelColor, lines: 3, charWrap: false)
            l.onClick = { [weak self] in self?.reveal(path) }
            l.toolTip = "Show in Finder"
            rows.append(factRow("WHERE IT LIVES", l))
        }
        if f.bundleID != nil || f.bundleVersion != nil || f.bundleName != nil {
            var parts: [String] = []
            if let id = f.bundleID { parts.append(id) } else if let n = f.bundleName { parts.append(n) }
            if let v = f.bundleVersion { parts.append("version \(v)") }
            rows.append(factRow("APP BUNDLE", makeLabel(parts.joined(separator: " \u{00B7} "), lines: 0)))
        }
        if let s = f.signer {
            let (t, c) = signerText(s)
            rows.append(factRow("SIGNED BY", makeLabel(t, color: c, lines: 0)))
        }
        if !isGroup {
            if let j = f.launchdJob {
                rows.append(factRow("STARTED BY LAUNCHD", makeLabel("\(j.label)\n\(j.domain)", lines: 0)))
            }
            if let m = f.manPage {
                let name = m.split(separator: "(").first.map(String.init) ?? m
                let l = LinkLabel("\(m) manual page", font: PT.bodyFont, color: .linkColor)
                l.onClick = {
                    if let u = URL(string: "x-man-page://\(name)") { NSWorkspace.shared.open(u) }
                }
                l.toolTip = "Open in Terminal's manual viewer"
                rows.append(factRow("MANUAL", l))
            }
            // part of
            if let g = targetGroup ?? snap.groups.first(where: { $0.id == p.groupID }), g.kind == .app {
                let l = LinkLabel(g.name, font: PT.bodyFont, color: .linkColor)
                let gid = g.id
                l.onClick = { [weak self] in self?.delegate?.panels(select: gid) }
                rows.append(factRow("PART OF", l))
            }
            // The parent chain is the Family card at the top (same ppid chain, each step clickable).
            if let r = f.responsibleApp {
                rows.append(factRow("RESPONSIBLE APP", makeLabel(r, lines: 0)))
            }
            if let cwd = f.cwd {
                let l = LinkLabel(PanelFmt.breakablePath(cwd), font: NSFont.systemFont(ofSize: 12), color: .labelColor, lines: 3, charWrap: false)
                l.onClick = { [weak self] in self?.reveal(cwd) }
                l.toolTip = "Show in Finder"
                rows.append(factRow("WORKING FOLDER", l))
            }
            if let a = f.arguments, a.count > 1 {
                let l = makeLabel(a.joined(separator: " "), font: PT.monoSmall, color: .secondaryLabelColor, lines: 5)
                l.lineBreakMode = .byCharWrapping
                l.isSelectable = true
                rows.append(factRow("COMMAND LINE", l))
            }
            if !f.listeningPorts.isEmpty {
                let t = f.listeningPorts.sorted().map { String($0) }.joined(separator: ", ")
                rows.append(factRow("LISTENING ON PORT", makeLabel(t, lines: 0)))
            }
        }
        if rows.isEmpty { factsBody.addArrangedSubview(makeLabel("Nothing more is known about this one.", color: .tertiaryLabelColor)) }
        for r in rows { factsBody.addArrangedSubview(r) }
        if !isGroup { applyIdentity(p) }
        copyButton.isEnabled = targetPath != nil
    }

    // MARK: actions

    private func configureActions() {
        let isGroup = targetGroup != nil
        let name = targetGroup?.name ?? targetProcess?.name ?? "this"
        quitButton.title = isGroup ? "Quit App" : "Quit"
        quitButton.isEnabled = allowed.canQuit
        forceButton.isEnabled = allowed.canForceQuit
        forceButton.isHidden = false
        revealButton.isEnabled = targetPath != nil
        copyButton.isEnabled = targetPath != nil
        quitButton.toolTip = allowed.canQuit ? nil : allowed.reason
        forceButton.toolTip = forceButton.isEnabled ? nil : allowed.reason

        if allowed.canQuit {
            verdictPill.set("Yes", fill: PT.pillGoodFill, color: PT.good)
            verdictText.stringValue = allowed.consequence ?? "You can quit \(name)."
        } else if allowed.canForceQuit {
            verdictPill.set("Only Force Quit", fill: PT.pillCautionFill, color: PT.caution)
            verdictText.stringValue = allowed.reason ?? allowed.consequence ?? "It does not quit politely."
        } else {
            verdictPill.set("No", fill: PT.pillBadFill, color: PT.bad)
            verdictText.stringValue = allowed.reason ?? "This one is not safe to quit from here."
        }
    }

    private func confirm(title: String, info: String, button: String, destructive: Bool, run: @escaping @MainActor () -> ActionResult) {
        let alert = NSAlert()
        alert.alertStyle = destructive ? .critical : .warning
        alert.messageText = title
        alert.informativeText = info
        let go = alert.addButton(withTitle: button)
        go.hasDestructiveAction = destructive
        alert.addButton(withTitle: "Cancel")
        let handle: @MainActor (NSApplication.ModalResponse) -> Void = { [weak self] resp in
            guard resp == .alertFirstButtonReturn, let self else { return }
            let r = run()
            self.showResult(r)
            self.delegate?.panelsDidRunAction(r)
        }
        if let w = view.window { alert.beginSheetModal(for: w) { resp in MainActor.assumeIsolated { handle(resp) } } }
        else { handle(alert.runModal()) }
    }

    private func showResult(_ r: ActionResult) {
        switch r {
        case .done: feedback.stringValue = "Done. The list updates in a moment."; feedback.textColor = PT.good
        case .refused(let s): feedback.stringValue = s; feedback.textColor = PT.caution
        case .failed(let s): feedback.stringValue = s; feedback.textColor = PT.bad
        }
        feedback.isHidden = false
    }

    @objc private func quitTapped() {
        if let g = targetGroup {
            confirm(title: "Quit \u{201C}\(g.name)\u{201D}?",
                    info: allowed.consequence ?? "Unsaved work in this app may be lost.",
                    button: "Quit", destructive: false) { ProcessActions.quit(g) }
        } else if let p = targetProcess {
            confirm(title: "Quit \u{201C}\(p.name)\u{201D}?",
                    info: allowed.consequence ?? "The process is asked to stop. Unsaved work in it may be lost.",
                    button: "Quit", destructive: false) { ProcessActions.quit(p) }
        }
    }

    @objc private func forceTapped() {
        if let g = targetGroup {
            confirm(title: "Force Quit \u{201C}\(g.name)\u{201D}?",
                    info: (allowed.consequence ?? "Unsaved work in this app is lost.") + " The app stops at once and cannot clean up.",
                    button: "Force Quit", destructive: true) { ProcessActions.forceQuit(g) }
            return
        }
        guard let p = targetProcess else { return }
        confirm(title: "Force Quit \u{201C}\(p.name)\u{201D}?",
                info: (allowed.consequence ?? "Unsaved work in it is lost.") + " It stops at once and cannot clean up.",
                button: "Force Quit", destructive: true) { ProcessActions.forceQuit(p) }
    }

    @objc private func revealTapped() { if let p = targetPath { reveal(p) } }

    @objc private func copyTapped() {
        guard let p = targetPath else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(p, forType: .string)
        copyButton.title = "Copied"
        copyResetTask?.cancel()
        copyResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.4))
            if !Task.isCancelled { self?.copyButton.title = "Copy Path" }
        }
    }
}

/// One of the "biggest processes" rows of a group.
@MainActor
private final class ProcRow: ClickableRow {
    private let name = makeLabel("", font: PT.bodyFont)
    private let mem = makeLabel("", font: PT.monoSmall, alignment: .right)
    private let cpu = makeLabel("", font: PT.monoSmall, color: .secondaryLabelColor, alignment: .right)
    private var shownID = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        for v in [name, mem, cpu] { addSubview(v) }
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            name.leadingAnchor.constraint(equalTo: leadingAnchor),
            name.centerYAnchor.constraint(equalTo: centerYAnchor),
            cpu.trailingAnchor.constraint(equalTo: trailingAnchor),
            cpu.centerYAnchor.constraint(equalTo: centerYAnchor),
            cpu.widthAnchor.constraint(equalToConstant: 76),
            mem.trailingAnchor.constraint(equalTo: cpu.leadingAnchor, constant: -6),
            mem.centerYAnchor.constraint(equalTo: centerYAnchor),
            mem.widthAnchor.constraint(equalToConstant: 58),
            name.trailingAnchor.constraint(lessThanOrEqualTo: mem.leadingAnchor, constant: -8),
        ])
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func set(_ p: ProcessRecord, onSelect: @escaping () -> Void) {
        onClick = onSelect
        if shownID != p.id { shownID = p.id; toolTip = "pid \(p.pid)" }
        setText(name, p.name)
        setText(mem, p.footprint.map(Fmt.bytes) ?? PanelFmt.dash)
        setText(cpu, p.cpuCores.map { String(format: "%.2f cores", $0) } ?? PanelFmt.dash)
        setAccessibilityLabel("\(p.name), \(mem.stringValue), \(cpu.stringValue)")
    }
}

// MARK: HUD building blocks for the AppKit part of the inspector

/// Small mono caps title in the HUD style. Set text with `setHud` (an attributed string carries the tracking).
@MainActor
func hudTitle(_ s: String) -> NSTextField {
    let l = makeLabel("", font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold), color: .secondaryLabelColor)
    setHud(l, s)
    return l
}

@MainActor
func setHud(_ l: NSTextField, _ s: String) {
    let a = NSMutableAttributedString(string: "\u{25C6} ", attributes: [
        .font: NSFont.systemFont(ofSize: 6.5), .foregroundColor: Palette.violet, .baselineOffset: 1.5])
    a.append(NSAttributedString(string: s, attributes: [
        .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor, .kern: 1.0]))
    if l.attributedStringValue.string != a.string { l.attributedStringValue = a }
}

/// A Liquid Glass card (macOS 26) around a vertical stack of views.
@MainActor
func glassCard(_ views: [NSView], spacing: CGFloat) -> NSView {
    // A faint dynamic-colour surface under the glass keeps the card readable wherever the glass is not drawn
    // (scrolled content, offscreen renders).
    let surface = SurfaceView()
    surface.radius = 16
    surface.translatesAutoresizingMaskIntoConstraints = false
    let glass = NSGlassEffectView()
    glass.cornerRadius = 16
    glass.translatesAutoresizingMaskIntoConstraints = false
    glass.contentView = vStack(views, spacing: spacing, insets: NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14))
    surface.addSubview(glass)
    NSLayoutConstraint.activate([
        glass.leadingAnchor.constraint(equalTo: surface.leadingAnchor), glass.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
        glass.topAnchor.constraint(equalTo: surface.topAnchor), glass.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
    ])
    return surface
}
