import AppKit
import LucidCore
import LucidDesign
import LucidHelperKit
import LucidReports

/// The tabs of the Settings window, in order. The raw value is also what LUCID_OPEN_SETTINGS=<tab> takes.
enum SettingsTab: String, CaseIterable {
    case general, network, helper, privacy
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .network: "network"
        case .helper: "lock.shield"
        case .privacy: "hand.raised"
        }
    }
    static let key = "settingsTab"
}

/// Settings (\u{2318},): a standard macOS tab window with toolbar icons, one tab per topic. The window title follows the tab,
/// the window resizes to fit each tab, and the last tab is remembered.
@MainActor
final class SettingsTabViewController: NSTabViewController {
    var onSelect: ((SettingsTab) -> Void)?
    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        if let id = tabViewItem?.identifier as? String, let t = SettingsTab(rawValue: id) { onSelect?(t) }
    }
}

@MainActor
final class SettingsWindow: NSObject {
    let window: NSWindow
    let tabController = SettingsTabViewController()
    let general: GeneralTab
    let network = NetworkTab()
    let helper: HelperTab
    let privacy = PrivacyTab()
    private let defaults: UserDefaults

    init(helperHealth: @escaping () -> HelperHealth = { .unknown },
         loginItem: LoginItemService = LoginItem.makeDefault(),
         defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let start = Self.initialTab(defaults: defaults)   // read first: adding the tabs selects the first one
        general = GeneralTab(loginItem: loginItem)
        helper = HelperTab(health: helperHealth)
        tabController.tabStyle = .toolbar
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: SettingsForm.width, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        let all: [SettingsTab: NSViewController] = [.general: general, .network: network, .helper: helper, .privacy: privacy]
        for t in SettingsTab.allCases {
            let item = NSTabViewItem(viewController: all[t]!)
            item.label = t.title
            item.image = NSImage(systemSymbolName: t.symbol, accessibilityDescription: t.title)
            item.identifier = t.rawValue
            tabController.addTabViewItem(item)
        }
        _ = tabController.view
        tabController.onSelect = { [weak self] t in
            self?.window.title = t.title
            self?.defaults.set(t.rawValue, forKey: SettingsTab.key)
            self?.fit(t, animated: true)
        }
        window.contentViewController = tabController
        window.isReleasedWhenClosed = false
        select(start)
    }

    static func initialTab(defaults: UserDefaults) -> SettingsTab {
        defaults.string(forKey: SettingsTab.key).flatMap(SettingsTab.init(rawValue:)) ?? .general
    }

    var selectedTab: SettingsTab {
        let i = tabController.selectedTabViewItemIndex
        return SettingsTab.allCases.indices.contains(i) ? SettingsTab.allCases[i] : .general
    }

    func select(_ tab: SettingsTab) {
        tabController.selectedTabViewItemIndex = SettingsTab.allCases.firstIndex(of: tab) ?? 0
        window.title = tab.title
        fit(tab, animated: false)
    }

    /// Sizes the window to the tab's content, keeping its top edge where it is.
    private func fit(_ tab: SettingsTab, animated: Bool) {
        guard let vc = tabController.tabViewItems.first(where: { ($0.identifier as? String) == tab.rawValue })?.viewController else { return }
        _ = vc.view
        let content = vc.preferredContentSize
        guard content.height > 0 else { return }
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: content))
        frame.origin = window.frame.origin
        frame.origin.y += window.frame.height - frame.height
        window.setFrame(frame, display: true, animate: animated && window.isVisible)
    }

    /// `tab` nil: the last one used.
    func show(tab: SettingsTab? = nil) {
        if let tab { select(tab) }
        general.refresh(); network.refresh(); helper.refresh(); privacy.refresh()
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
    }
}

// MARK: - General

@MainActor
final class GeneralTab: SettingsTabController {
    let appearance = NSPopUpButton(frame: .zero, pullsDown: false)
    let picture = NSPopUpButton(frame: .zero, pullsDown: false)
    let motion = MotionSettingsSection()
    let login = NSButton(checkboxWithTitle: "Open Lucid at login", target: nil, action: nil)
    let loginNote = SettingsForm.note("")
    let loginLink = NSButton(title: "Open Login Items", target: nil, action: nil)
    private let service: LoginItemService
    private var loginFailed = false
    private var observers: [NSObjectProtocol] = []

    init(loginItem: LoginItemService) {
        service = loginItem
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    isolated deinit { for o in observers { NotificationCenter.default.removeObserver(o) } }

    override var items: [SettingsForm.Item] {
        appearance.addItems(withTitles: AppearanceSetting.allCases.map(\.title))
        appearance.target = self; appearance.action = #selector(appearancePicked)
        appearance.setAccessibilityLabel("Appearance")
        picture.addItems(withTitles: OverviewPicture.allCases.map(\.title))
        picture.target = self; picture.action = #selector(picturePicked)
        picture.setAccessibilityLabel("Overview picture")
        login.target = self; login.action = #selector(loginToggled)
        loginLink.target = self; loginLink.action = #selector(openLoginItems)
        loginLink.bezelStyle = .inline
        loginLink.isHidden = true
        let loginNotes = NSStackView(views: [loginNote, loginLink])
        loginNotes.orientation = .vertical; loginNotes.alignment = .leading; loginNotes.spacing = 2
        let center = NotificationCenter.default
        for n in [AppearanceSetting.didChange, OverviewPicture.didChange, MotionSetting.didChange] {
            observers.append(center.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshLogin() }
        })
        return [
            .row(.init("Appearance", appearance)),
            .row(.init("Overview picture", picture)),
            .row(.init("Motion", motion.picker, note: motion.note)),
            .separator,
            .row(.init("Startup", login, note: loginNotes)),
        ]
    }

    override func refresh() {
        appearance.selectItem(at: AppearanceSetting.allCases.firstIndex(of: AppearanceSetting.current) ?? 0)
        picture.selectItem(at: OverviewPicture.allCases.firstIndex(of: OverviewPicture.current) ?? 0)
        motion.refresh()
        refreshLogin()
    }

    func refreshLogin() {
        let s = service.status
        login.state = LoginItem.isOn(s) ? .on : .off
        let text = LoginItem.note(s, failed: loginFailed)
        loginNote.stringValue = text ?? ""
        loginNote.isHidden = text == nil
        loginLink.isHidden = s != .requiresApproval
    }

    @objc private func appearancePicked() {
        let all = AppearanceSetting.allCases
        if all.indices.contains(appearance.indexOfSelectedItem) { AppearanceSetting.current = all[appearance.indexOfSelectedItem] }
    }

    @objc private func picturePicked() {
        let all = OverviewPicture.allCases
        if all.indices.contains(picture.indexOfSelectedItem) { OverviewPicture.current = all[picture.indexOfSelectedItem] }
    }

    @objc private func loginToggled() {
        loginFailed = false
        do { if login.state == .on { try service.register() } else { try service.unregister() } }
        catch { loginFailed = service.status == .notRegistered || service.status == .notFound }
        refreshLogin()
    }

    @objc private func openLoginItems() { HelperInstaller.openSystemSettings() }
}

// MARK: - Network

@MainActor
final class NetworkTab: SettingsTabController {
    let speed = SpeedSettingsSection()
    override var items: [SettingsForm.Item] {
        [.row(.init("Speed test", speed.toggle, note: SettingsForm.note(SpeedSettingsSection.explanation)))]
    }
    override func refresh() { speed.refresh() }
}

// MARK: - Helper

@MainActor
final class HelperTab: SettingsTabController {
    private let health: () -> HelperHealth
    let dot = NSTextField(labelWithString: "\u{25CF}")
    let status = NSTextField(labelWithString: "")
    let detail = SettingsForm.note("")
    let button = NSButton(title: "", target: nil, action: nil)
    private(set) var state = HelperPanelState.make(.unknown, runsFromApplications: false, translocated: false)
    private var timer: Timer?
    /// Last answer other than `.unknown`, kept so the tab opens on it instead of "Checking…".
    private static var lastKnown: HelperHealth = .unknown

    init(health: @escaping () -> HelperHealth) {
        self.health = health
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var items: [SettingsForm.Item] {
        dot.font = .systemFont(ofSize: 9)
        status.font = .systemFont(ofSize: 13)
        let line = NSStackView(views: [dot, status])
        line.spacing = 6
        button.bezelStyle = .rounded
        button.target = self; button.action = #selector(act)
        let col = NSStackView(views: [line, detail, button])
        col.orientation = .vertical; col.alignment = .leading; col.spacing = 6
        return [
            .row(.init("Status", col)),
            .separator,
            .row(.init("What it adds", SettingsForm.note("Numbers for macOS system processes and other users\u{2019} processes. Lucid works without it."))),
            .row(.init("To remove it", SettingsForm.note("Switch Lucid off in System Settings \u{203A} General \u{203A} Login Items & Extensions."))),
        ]
    }

    override func refresh() {
        var h = health()
        if h == .unknown { h = Self.lastKnown } else { Self.lastKnown = h }
        state = HelperPanelState.make(h, runsFromApplications: HelperInstaller.runsFromApplications(), translocated: HelperInstaller.isTranslocated())
        dot.attributedStringValue = NSAttributedString(string: "\u{25CF}", attributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: state.dot])
        status.stringValue = state.status
        detail.stringValue = state.detail ?? ""
        detail.isHidden = state.detail == nil
        switch state.action {
        case .enable: button.title = "Enable helper"; button.isHidden = false
        case .openLoginItems: button.title = "Open Login Items"; button.isHidden = false
        case nil: button.isHidden = true
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
    }
    override func viewDidDisappear() { super.viewDidDisappear(); timer?.invalidate(); timer = nil }

    /// Same steps as the sidebar button: register (only from /Applications), then Login Items for the approval.
    @objc private func act() {
        guard state.action == .enable else { HelperInstaller.openSystemSettings(); return }
        do {
            try HelperInstaller.register()
            TelemetryController.shared.feature(.helperEnabled)
            HelperInstaller.openSystemSettings()
        } catch {
            if HelperInstaller.statusText() == "requiresApproval" { TelemetryController.shared.feature(.helperEnabled); HelperInstaller.openSystemSettings() }
            else { detail.stringValue = "Could not enable the helper."; detail.toolTip = "\(error)"; detail.isHidden = false }
        }
    }
}

// MARK: - Privacy

@MainActor
final class PrivacyTab: SettingsTabController {
    let reports = PrivacySettingsSection()
    private var boxes: [IdentitySource: NSButton] = [:]

    var identityBoxes: [IdentitySource: NSButton] { boxes }

    override var items: [SettingsForm.Item] {
        var out: [SettingsForm.Item] = [
            .row(.init("Usage statistics", reports.usageToggle, note: reports.usageNote)),
            .row(.init("Problem reports", reports.reportsToggle, note: reports.reportsNote)),
            .row(.init(nil, reports.buttons)),
            .separator,
            .row(.init("Smarter process names", SettingsForm.note("Read on this Mac only. Never sent or saved."))),
        ]
        for s in IdentitySource.allCases {
            let b = NSButton(checkboxWithTitle: s.title, target: self, action: #selector(toggled(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(s.rawValue)
            boxes[s] = b
            out.append(.row(.init(nil, b, note: SettingsForm.note(s.detail))))
        }
        return out
    }

    override func refresh() {
        reports.refresh()
        for (s, b) in boxes { b.state = IdentitySettings.isOn(s) ? .on : .off }
    }

    @objc private func toggled(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let s = IdentitySource(rawValue: id) else { return }
        IdentitySettings.set(s, sender.state == .on)
    }
}
