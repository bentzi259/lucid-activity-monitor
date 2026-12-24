import Testing
import AppKit
import ServiceManagement
import LucidCore
import LucidDesign
import LucidHelperKit
import LucidReports
import LucidShared
@testable import Lucid

private final class FakeLogin: LoginItemService {
    var status: SMAppService.Status = .notRegistered
    var registers = 0, unregisters = 0
    func register() throws { registers += 1; status = .enabled }
    func unregister() throws { unregisters += 1; status = .notRegistered }
}

@MainActor @Suite(.serialized) struct SettingsWindowTests {
    static func suite() -> UserDefaults {
        let name = "lucid.settings.test.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func tabsAreInOrderWithIconsAndTitles() {
        #expect(SettingsTab.allCases.map(\.rawValue) == ["general", "network", "helper", "privacy"])
        #expect(SettingsTab.allCases.map(\.symbol) == ["gearshape", "network", "lock.shield", "hand.raised"])
        let w = SettingsWindow(defaults: Self.suite())
        #expect(w.tabController.tabStyle == .toolbar)
        #expect(w.tabController.tabViewItems.map(\.label) == ["General", "Network", "Helper", "Privacy"])
        #expect(w.tabController.tabViewItems.allSatisfy { $0.image != nil })
    }

    @Test func titleFollowsTabAndLastTabIsRemembered() {
        let d = Self.suite()
        let w = SettingsWindow(defaults: d)
        #expect(w.selectedTab == .general)
        w.show(tab: .privacy)
        w.tabController.tabView(w.tabController.tabView, didSelect: w.tabController.tabViewItems[3])
        #expect(w.window.title == "Privacy")
        #expect(d.string(forKey: SettingsTab.key) == "privacy")
        let w2 = SettingsWindow(defaults: d)
        #expect(w2.selectedTab == .privacy)
        w.window.close()
    }

    @Test func generalControlsReflectStoredSettings() {
        let keys = [AppearanceSetting.key, OverviewPicture.key, MotionSetting.key]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (k, v) in zip(keys, saved) { UserDefaults.standard.set(v, forKey: k) }; AppearanceSetting.apply() }
        UserDefaults.standard.set("light", forKey: AppearanceSetting.key)
        UserDefaults.standard.set("processCloud", forKey: OverviewPicture.key)
        UserDefaults.standard.set("still", forKey: MotionSetting.key)
        let g = GeneralTab(loginItem: FakeLogin())
        _ = g.view
        #expect(g.appearance.titleOfSelectedItem == "Light")
        #expect(g.picture.titleOfSelectedItem == "Process cloud")
        #expect(g.motion.picker.selectedSegment == MotionSetting.allCases.firstIndex(of: .still))
        #expect(g.motion.note.stringValue.hasPrefix("Still"))
    }

    @Test func menuAndSettingsStayInSync() {
        let keys = [AppearanceSetting.key, OverviewPicture.key, MotionSetting.key]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (k, v) in zip(keys, saved) { UserDefaults.standard.set(v, forKey: k) }; AppearanceSetting.apply() }
        let g = GeneralTab(loginItem: FakeLogin())
        _ = g.view
        // The View menu writes the same stored value and posts the same notification: the tab follows.
        AppearanceSetting.current = .dark
        OverviewPicture.current = .glassInstruments
        MotionSetting.current = .calm
        #expect(g.appearance.titleOfSelectedItem == "Dark")
        #expect(g.picture.titleOfSelectedItem == "Glass instruments")
        #expect(g.motion.picker.selectedSegment == MotionSetting.allCases.firstIndex(of: .calm))
        // And the tab writes what the menu reads.
        g.appearance.selectItem(at: AppearanceSetting.allCases.firstIndex(of: .light)!)
        _ = g.appearance.target?.perform(g.appearance.action, with: g.appearance)
        #expect(AppearanceSetting.current == .light)
        g.picture.selectItem(at: OverviewPicture.allCases.firstIndex(of: .holographicVitals)!)
        _ = g.picture.target?.perform(g.picture.action, with: g.picture)
        #expect(OverviewPicture.current == .holographicVitals)
    }

    @Test func loginItemFollowsServiceStatus() {
        let f = FakeLogin()
        let g = GeneralTab(loginItem: f)
        _ = g.view
        #expect(g.login.state == .off)
        g.login.state = .on
        _ = g.login.target?.perform(g.login.action, with: g.login)
        #expect(f.registers == 1)
        #expect(g.login.state == .on)
        g.login.state = .off
        _ = g.login.target?.perform(g.login.action, with: g.login)
        #expect(f.unregisters == 1)
        f.status = .requiresApproval
        g.refreshLogin()
        #expect(g.login.state == .on)
        #expect(!g.loginLink.isHidden)
        #expect(LoginItem.note(.requiresApproval) != nil)
        #expect(LoginItem.note(.enabled) == nil)
    }

    @Test func loginItemIsNeverTouchedInDiagnostics() {
        #expect(Diagnostics.enabled)
        let s = LoginItem.makeDefault()
        #expect(s is InertLoginItem)
        try? s.register()
        #expect(s.status == .notRegistered)
    }

    @Test func networkToggleReflectsSetting() {
        let saved = UserDefaults.standard.object(forKey: SpeedSettings.autoKey)
        defer { UserDefaults.standard.set(saved, forKey: SpeedSettings.autoKey) }
        UserDefaults.standard.set(false, forKey: SpeedSettings.autoKey)
        let n = NetworkTab(); _ = n.view
        #expect(n.speed.toggle.state == .off)
        UserDefaults.standard.set(true, forKey: SpeedSettings.autoKey)
        n.refresh()
        #expect(n.speed.toggle.state == .on)
    }

    @Test func helperTabStates() {
        let r = HelperPanelState.make(.running(version: "v7"), runsFromApplications: true, translocated: false)
        #expect(r.status == "Running (v7)" && r.action == nil)
        #expect(HelperPanelState.make(.needsApproval, runsFromApplications: true, translocated: false).action == .openLoginItems)
        #expect(HelperPanelState.make(.notRegistered, runsFromApplications: true, translocated: false).action == .enable)
        let t = HelperPanelState.make(.notRegistered, runsFromApplications: false, translocated: true)
        #expect(t.action == nil && t.detail?.contains("temporary copy") == true)
        #expect(HelperPanelState.make(.notRegistered, runsFromApplications: false, translocated: false).detail?.contains("/Applications") == true)
        let h = HelperTab(health: { .needsApproval }); _ = h.view
        #expect(h.status.stringValue == "Needs approval")
        #expect(!h.button.isHidden && h.button.title == "Open Login Items")
    }

    @Test func privacyTabHasFourIdentitySwitchesWithPlainTitles() {
        let keys = IdentitySource.allCases.map { "identity.\($0.rawValue)" }
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (k, v) in zip(keys, saved) { UserDefaults.standard.set(v, forKey: k) } }
        IdentitySettings.set(.docker, false)
        IdentitySettings.set(.claude, true)
        let p = PrivacyTab(); _ = p.view
        #expect(p.identityBoxes.count == 4)
        #expect(p.identityBoxes[.docker]?.state == .off)
        #expect(p.identityBoxes[.claude]?.state == .on)
        #expect(IdentitySource.allCases.map(\.title) == ["Coding session names (Claude Code)", "Project and script names", "Docker container names", "VS Code helper roles"])
        #expect(IdentitySource.allCases.map(\.rawValue) == ["claude", "git", "docker", "vscode"])
    }

    @Test func privacyTabHasUsageAndProblemReportSwitchesWithTheirOwnButtons() {
        let saved = TelemetrySettings.current
        defer { TelemetrySettings.current = saved }
        let d = Self.suite()
        TelemetrySettings.current = TelemetrySettings(defaults: d)
        let p = PrivacyTab(); _ = p.view
        let r = p.reports
        #expect(r.usageToggle.title == "Usage statistics" && r.reportsToggle.title == "Problem reports")
        #expect(r.usageToggle.state == .off && r.reportsToggle.state == .off)   // undecided shows off
        #expect(r.showSent.title == "Show what is sent\u{2026}" && r.resetID.title == "Reset ID")
        // each switch writes only its own answer
        r.usageToggle.state = .on
        _ = r.usageToggle.target?.perform(r.usageToggle.action, with: r.usageToggle)
        #expect(TelemetrySettings.current.usageEnabled)
        #expect(TelemetrySettings.current.usageConsent == .on && ReportsSettings(defaults: d).consent == .undecided)
        r.reportsToggle.state = .on
        _ = r.reportsToggle.target?.perform(r.reportsToggle.action, with: r.reportsToggle)
        #expect(TelemetrySettings.current.problemReportsEnabled)
        r.usageToggle.state = .off
        _ = r.usageToggle.target?.perform(r.usageToggle.action, with: r.usageToggle)
        #expect(!TelemetrySettings.current.usageEnabled && TelemetrySettings.current.problemReportsEnabled)
        // Reset ID: a new random id
        let before = TelemetrySettings.current.installID()
        _ = r.resetID.target?.perform(r.resetID.action, with: r.resetID)
        #expect(TelemetrySettings.current.installID() != before)
        // the switches follow the stored answers when the tab refreshes
        TelemetrySettings.current.usageEnabled = true; TelemetrySettings.current.problemReportsEnabled = false
        p.refresh()
        #expect(r.usageToggle.state == .on && r.reportsToggle.state == .off)
    }

    @Test func tabsFitTheirContent() {
        let w = SettingsWindow(defaults: Self.suite())
        for vc in w.tabController.tabViewItems.map(\.viewController!) {
            _ = vc.view
            #expect(vc.preferredContentSize.width == SettingsForm.width)
            #expect(vc.preferredContentSize.height > 100 && vc.preferredContentSize.height < 700)
        }
    }
}
