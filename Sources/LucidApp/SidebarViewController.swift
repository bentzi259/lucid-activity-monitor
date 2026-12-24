import LucidShared
import AppKit
import LucidShared
import LucidCore
import LucidDesign
import LucidHelperKit
import LucidInsight

@MainActor
protocol SidebarDelegate: AnyObject {
    func sidebar(didSelect kind: ViewKind)
}

/// Source list: "Now" pages, "Resources" with live values, and the helper / memory status at the bottom.
/// The sidebar item of the split view gives it the Liquid Glass background; this view stays transparent.
@MainActor
final class SidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    weak var delegate: SidebarDelegate?

    private enum Row {
        case header(String)
        case page(ViewKind)
    }
    private var rows: [Row] = [
        .header("Now"), .page(.overview), .page(.apps), .page(.processes),
        .header("Resources"), .page(.cpu), .page(.memory), .page(.energy), .page(.gpu), .page(.disk), .page(.network),
    ]

    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let status = SidebarStatusView()
    private var values: [ViewKind: String] = [:]
    private var suppress = false
    private var showsBattery = false
    private var showsFans = false
    /// The page the shell asked for: re-applied when the Battery row appears later (it needs the first sample).
    private var wanted: ViewKind?
    private var batterySymbol = ""

    override func loadView() {
        let v = SidebarRoot()
        v.scroll = scroll
        v.status = status
        view = v
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c"))
        table.addTableColumn(col)
        table.headerView = nil
        table.style = .sourceList
        table.rowSizeStyle = .default
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.allowsEmptySelection = false
        table.floatsGroupRows = false
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.automaticallyAdjustsContentInsets = true
        v.addSubview(scroll)
        v.addSubview(status)
    }

    func select(_ kind: ViewKind) {
        wanted = kind
        guard let i = rows.firstIndex(where: { if case .page(let k) = $0 { return k == kind } else { return false } }) else { return }
        suppress = true
        table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
        suppress = false
    }

    /// 1 Hz: only labels whose text changed are touched.
    func update(_ snap: Snapshot) {
        let sys = snap.system
        // The Battery row exists only on a Mac with a battery.
        let hasBattery = sys.battery != nil
        if hasBattery != showsBattery { setBatteryRow(hasBattery) }
        // The Fans row exists only on a Mac with fans (an Air has none).
        let hasFans = !sys.fans.isEmpty
        if hasFans != showsFans { setFansRow(hasFans) }
        var v: [ViewKind: String] = [:]
        v[.apps] = "\(snap.appCount)"
        v[.processes] = "\(snap.processCount)"
        let cpu = sys.cpuCoresUsed ?? snap.groups.reduce(0.0) { $0 + ($1.cpuCores ?? 0) }
        v[.cpu] = cpu < 0.05 ? "idle" : String(format: "%.1f cores", cpu)
        v[.memory] = Fmt.bytes(snap.memory.used)
        let watts: Double? = sys.systemPowerW ?? {
            let parts = [sys.cpuPowerW, sys.gpuPowerW, sys.anePowerW].compactMap { $0 }
            return parts.isEmpty ? nil : parts.reduce(0, +)
        }()
        v[.energy] = watts.map { String(format: "%.1f W", $0) } ?? Fmt.unavailable
        if let g = sys.gpuUtilization { v[.gpu] = String(format: "%.0f%%", g) } else { v[.gpu] = Fmt.unavailable }
        let disk = snap.groups.compactMap(\.diskBytesPerSec)
        v[.disk] = StorageModel.shared.sidebarValue.isEmpty ? (disk.isEmpty ? Fmt.unavailable : Fmt.rate(disk.reduce(0, +))) : StorageModel.shared.sidebarValue
        let netIn = snap.groups.compactMap(\.netInBytesPerSec), netOut = snap.groups.compactMap(\.netOutBytesPerSec)
        v[.network] = netIn.isEmpty && netOut.isEmpty ? Fmt.unavailable : Fmt.rate(netIn.reduce(0, +) + netOut.reduce(0, +))
        let bm = BatteryModel.shared
        if hasBattery { v[.battery] = bm.sidebarValue }
        // The same smoothed reading as Overview, Apps and the Fans page (the model's tracker), not a raw SMC sample.
        if let c = HeroSparks.live?.cooling.value, c.hasFans { v[.fans] = c.stopped ? "off" : "\(CoolingText.rpm(c.rpm)) rpm" }
        else if let f = sys.fans.max(by: { $0.actual < $1.actual }) { v[.fans] = f.actual < 100 ? "off" : "\(CoolingText.rpm(f.actual)) rpm" }
        let symbol = hasBattery ? bm.sidebarSymbol : ""
        let symbolChanged = symbol != batterySymbol
        if symbolChanged { batterySymbol = symbol }
        if v != values || symbolChanged {
            values = v
            let range = table.rows(in: table.visibleRect)
            for r in range.location..<NSMaxRange(range) {
                (table.view(atColumn: 0, row: r, makeIfNecessary: false) as? SidebarCell)?.setValue(values, row: rowKind(r), symbol: batterySymbol)
            }
        }
        status.update(snap)
    }

    private func setBatteryRow(_ on: Bool) {
        showsBattery = on
        let selected = wanted ?? rowKind(table.selectedRow)
        rows.removeAll { if case .page(.battery) = $0 { return true } else { return false } }
        if on { rows.append(.page(.battery)) }
        // reloadData can move the selection to another row and fire selectionDidChange; that is not a user click.
        suppress = true
        table.reloadData()
        suppress = false
        if let k = selected, k != .battery || on { select(k) }
    }

    private func setFansRow(_ on: Bool) {
        showsFans = on
        let selected = wanted ?? rowKind(table.selectedRow)
        rows.removeAll { if case .page(.fans) = $0 { return true } else { return false } }
        if on, let i = rows.firstIndex(where: { if case .page(.network) = $0 { return true } else { return false } }) { rows.insert(.page(.fans), at: i + 1) }
        suppress = true
        table.reloadData()
        suppress = false
        if let k = selected, k != .fans || on { select(k) }
    }

    private func rowKind(_ r: Int) -> ViewKind? {
        if r >= 0, r < rows.count, case .page(let k) = rows[r] { return k }
        return nil
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .header = rows[row] { return true }
        return false
    }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { rowKind(row) != nil }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .header = rows[row] { return 28 }
        return 30
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .header(let t):
            let id = NSUserInterfaceItemIdentifier("header")
            let c = (tableView.makeView(withIdentifier: id, owner: nil) as? SidebarHeaderCell) ?? SidebarHeaderCell()
            c.identifier = id
            c.label.stringValue = t
            return c
        case .page(let k):
            let id = NSUserInterfaceItemIdentifier("page")
            let c = (tableView.makeView(withIdentifier: id, owner: nil) as? SidebarCell) ?? SidebarCell()
            c.identifier = id
            c.configure(k)
            c.setValue(values, row: k, symbol: batterySymbol)
            return c
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !suppress, let k = rowKind(table.selectedRow) else { return }
        wanted = k
        delegate?.sidebar(didSelect: k)
    }
}

@MainActor
private final class SidebarRoot: NSView {
    var scroll: NSScrollView?
    var status: SidebarStatusView?
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        let h = status?.fittingHeight(width: bounds.width) ?? 0
        status?.frame = NSRect(x: 0, y: bounds.height - h, width: bounds.width, height: h)
        scroll?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - h))
    }
}

@MainActor
private final class SidebarHeaderCell: NSTableCellView {
    let label = makeLabel(font: .systemFont(ofSize: 11, weight: .semibold), color: .tertiaryLabelColor)
    override init(frame: NSRect) { super.init(frame: frame); addSubview(label) }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        label.frame = NSRect(x: 10, y: 4, width: max(0, bounds.width - 20), height: 16)
    }
}

@MainActor
private final class SidebarCell: NSTableCellView {
    private let icon = NSImageView()
    private let title = makeLabel(font: .systemFont(ofSize: 13))
    private let value = makeLabel(font: Tokens.fontNumber.withSize(12), color: .secondaryLabelColor, align: .right)
    private var kind: ViewKind?
    private var last = ""
    private var lastSymbol = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        icon.imageScaling = .scaleProportionallyDown
        addSubview(icon); addSubview(title); addSubview(value)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ k: ViewKind) {
        kind = k
        let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        icon.image = NSImage(systemSymbolName: k.symbol, accessibilityDescription: k.title)?.withSymbolConfiguration(cfg)
        icon.contentTintColor = k.tint ?? .secondaryLabelColor
        title.stringValue = k.title
        value.textColor = k.tint ?? .secondaryLabelColor
        needsLayout = true
    }

    func setValue(_ values: [ViewKind: String], row: ViewKind?, symbol: String = "") {
        guard let k = row ?? kind else { return }
        if k == .battery, !symbol.isEmpty, symbol != lastSymbol {
            lastSymbol = symbol
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: k.title)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular))
        }
        let t = values[k] ?? ""
        if t != last { last = t; value.stringValue = t; needsLayout = true }
    }

    override func layout() {
        super.layout()
        let h = bounds.height, w = bounds.width
        icon.frame = NSRect(x: 8, y: (h - 18) / 2, width: 20, height: 18)
        // The title keeps its full width; a long value (e.g. the battery's) truncates instead.
        let tw = ceil(title.intrinsicContentSize.width) + 2
        let room = max(0, w - 36 - tw - 16 - 10)
        let vw = min(ceil(value.intrinsicContentSize.width) + 4, room)
        value.frame = NSRect(x: w - vw - 10, y: (h - 16) / 2, width: vw, height: 16)
        title.frame = NSRect(x: 36, y: (h - 17) / 2, width: max(0, w - 36 - vw - 16), height: 17)
    }
}

/// Helper state, memory pressure and swap. Rarely changes, so it uses plain stack layout.
@MainActor
final class SidebarStatusView: NSView {
    private let sep = NSBox()
    private let helperDot = makeLabel(font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
    private let helperText = NSTextField(wrappingLabelWithString: "")
    private let helperButton = NSButton(title: "Open Login Items", target: nil, action: nil)
    private let pressureLabel = makeLabel(font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
    private let pressureValue = makeLabel(font: .systemFont(ofSize: 11, weight: .medium), align: .right)
    private let bar = PressureBar()
    private let swapLabel = makeLabel(font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
    private let swapValue = makeLabel(font: Tokens.fontNumber.withSize(11), align: .right)
    private var helper: HelperHealth = .unknown
    private var showButton = false
    private var lastKey = ""
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        sep.boxType = .separator
        helperText.font = .systemFont(ofSize: 11)
        helperText.textColor = .secondaryLabelColor
        helperText.isSelectable = false
        helperButton.bezelStyle = .rounded
        helperButton.controlSize = .small
        helperButton.target = self
        helperButton.action = #selector(openSettings)
        pressureLabel.stringValue = "Memory pressure"
        swapLabel.stringValue = "Swap"
        for v in [sep, helperDot, helperText, helperButton, pressureLabel, pressureValue, bar, swapLabel, swapValue] as [NSView] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Not installed: "Enable helper" registers it (only from /Applications), then macOS asks for approval in
    /// Login Items. Installed but switched off or not answering: opens Login Items.
    @objc private func openSettings() {
        guard helper == .notRegistered else { HelperInstaller.openSystemSettings(); return }
        do {
            try HelperInstaller.register()
            TelemetryController.shared.feature(.helperEnabled)
            HelperInstaller.openSystemSettings()
        } catch {
            LucidLog.error(.helperRegisterFailed, in: .helper, "\(error)")
            // SMAppService answers "requires approval" as an error on first registration: that is the normal path.
            if HelperInstaller.statusText() == "requiresApproval" { TelemetryController.shared.feature(.helperEnabled); HelperInstaller.openSystemSettings() }
            else { helperText.stringValue = "Could not enable the helper."; helperText.toolTip = "\(error)"; needsLayout = true }
        }
    }

    func update(_ snap: Snapshot) {
        let m = snap.memory
        let h = snap.system.helper
        let level: (String, NSColor) = m.pressureLevel >= 4 ? ("critical", .systemRed) : (m.pressureLevel >= 2 ? ("warning", .systemOrange) : ("normal", .secondaryLabelColor))
        let swap = m.swapTotalMiB <= 0 ? "none" : "\(Fmt.mib(m.swapUsedMiB)) of \(Fmt.mib(m.swapTotalMiB))"
        let barKey = Int(Double(m.used) / Double(max(m.total, 1)) * 200)
        let key = "\(h)|\(level.0)|\(swap)|\(barKey)"
        guard key != lastKey else { return }
        lastKey = key
        let dot: NSColor
        let text: String
        showButton = false
        switch h {
        case .running(let v): dot = .systemGreen; text = "Helper running (\(v))"
        case .needsApproval: dot = .systemOrange; text = "Helper needs approval in Login Items. Without it, system processes show no numbers."; showButton = true
        case .enabledNotAnswering: dot = .systemOrange; text = "Helper is not answering. Turn it off and on again in Login Items."; showButton = true
        case .notRegistered:
            dot = .tertiaryLabelColor
            showButton = HelperInstaller.runsFromApplications()
            text = showButton ? "Lucid works without its optional helper. Turn it on to see numbers for macOS system processes."
                              : (HelperInstaller.isTranslocated()
                                 ? "macOS opened a temporary copy of Lucid. To use the optional helper, quit Lucid and open it again from Applications."
                                 : "Lucid works without its optional helper. To use it, move Lucid to /Applications.")
            helperButton.title = "Enable helper"
        case .unknown: dot = .tertiaryLabelColor; text = "Checking helper\u{2026}"
        }
        helperDot.attributedStringValue = NSAttributedString(string: "\u{25CF}", attributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: dot])
        helperText.stringValue = text
        if h != .notRegistered { helperButton.title = "Open Login Items" }
        helperButton.isHidden = !showButton
        pressureValue.stringValue = level.0
        pressureValue.textColor = level.1 == .secondaryLabelColor ? .labelColor : level.1
        swapValue.stringValue = swap
        bar.set(used: Double(m.used) / Double(max(m.total, 1)), level: m.pressureLevel)
        let wasHelper = helper
        helper = h
        if wasHelper != h || superview != nil { superview?.needsLayout = true }
        needsLayout = true
    }

    func fittingHeight(width: CGFloat) -> CGFloat {
        let tw = max(60, width - 32)
        let th = helperText.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: tw, height: 1000)).height ?? 16
        return 12 + ceil(th) + (showButton ? 28 : 0) + 8 + 18 + 12 + 18 + 12
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        sep.frame = NSRect(x: 12, y: 0, width: w - 24, height: 1)
        var y: CGFloat = 12
        let tw = max(60, w - 32)
        let th = ceil(helperText.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: tw, height: 1000)).height ?? 16)
        helperDot.frame = NSRect(x: 14, y: y + 1, width: 12, height: 14)
        helperText.frame = NSRect(x: 28, y: y, width: max(0, w - 40), height: th)
        y += th
        if showButton { helperButton.frame = NSRect(x: 26, y: y + 4, width: 130, height: 20); y += 28 }
        y += 8
        pressureLabel.frame = NSRect(x: 14, y: y, width: 100, height: 16)
        pressureValue.frame = NSRect(x: w - 90, y: y, width: 76, height: 16)
        y += 16
        bar.frame = NSRect(x: 14, y: y + 3, width: w - 28, height: 5)
        y += 12
        swapLabel.frame = NSRect(x: 14, y: y, width: 60, height: 16)
        swapValue.frame = NSRect(x: 60, y: y, width: w - 74, height: 16)
    }
}

/// Thin bar: used share of RAM, coloured by the pressure level.
@MainActor
private final class PressureBar: NSView {
    private var fraction = 0.0
    private var level = 1
    override var isFlipped: Bool { true }
    func set(used: Double, level: Int) {
        let f = (min(1, max(0, used)) * 200).rounded() / 200
        if f != fraction || level != self.level { fraction = f; self.level = level; needsDisplay = true }
    }
    override func draw(_ dirtyRect: NSRect) {
        let r = bounds
        NSColor.tertiaryLabelColor.withAlphaComponent(0.25).setFill()
        NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
        let c: NSColor = level >= 4 ? .systemRed : (level >= 2 ? .systemOrange : .systemGreen)   // normal = green, never the memory pink
        c.setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: max(r.height, r.width * fraction), height: r.height),
                     xRadius: r.height / 2, yRadius: r.height / 2).fill()
    }
}
