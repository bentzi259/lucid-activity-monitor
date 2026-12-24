import AppKit
import LucidDesign
import LucidCore
import LucidInsight
import LucidHelperKit
import LucidShared
import LucidReports

/// The only place that builds the privileged (root helper) data source: the helper client when this
/// is the installed app bundle (the helper answers only that path), else nil.
func makePrivilegedSource() -> (any PrivilegedSource)? {
    if MachineProfile.active?.helperAvailable == false { return nil }   // LUCID_MACHINE=nohelper: a Mac where the helper is not installed
    let source = PrivilegedSourceFactory.make()
    // At a 2 s tick every tick asks the helper (prefetch at age 1.5 s). Wait up to freshWait for that
    // answer instead of showing the previous one: else root processes would lag the others by one tick.
    if let c = source as? HelperClient, Cadence.tickSeconds >= 1.5 { c.reuseAge = c.prefetchAge }
    return source
}

/// main.swift creates this with `AppDelegate()`.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    private var shell: ShellController?
    private var sampler: Sampler?
    private var loop: Task<Void, Never>?
    private let env = ProcessInfo.processInfo.environment
    /// Test hooks keep sampling even when macOS reports the window as occluded (display off, other Space).
    /// LUCID_ALWAYS_SAMPLE=1 (long-run test) samples even when the window is hidden, without other test behaviour.
    private var testHooks: Bool { env["LUCID_EXPAND_ALL"] != nil || env["LUCID_SNAPSHOT"] != nil || env["LUCID_ALWAYS_SAMPLE"] == "1" }

    override init() { super.init() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        PerfLog.start()
        GPUHold.startMonitoring()
        HeroPrewarm.start()
        ProcessTableController.heroFactory = { $0 == .energy ? EnergyTableHero() : MNHeroes.pane($0) ?? APHeroes.pane($0) }
        // View > Appearance (System by default); LUCID_APPEARANCE=system|dark|light overrides it for test runs.
        AppearanceSetting.apply()
        MotionSetting.watchSystemOptions()

        // Measurement hooks (off by default): LUCID_SOURCES_OFF=network,power,... drops sampler sources;
        // LUCID_NO_HELPER=1 samples without the root helper.
        var sources = SamplerSources.all
        let named: [String: SamplerSources] = ["gpu": .gpu, "network": .network, "details": .details, "cpuHost": .cpuHost,
                                               "power": .power, "smc": .smc, "hid": .hid, "history": .history, "battery": .battery, "fans": .fans]
        for k in (env["LUCID_SOURCES_OFF"] ?? "").split(separator: ",") { if let o = named[String(k)] { sources.remove(o) } }
        let sampler = Sampler(privileged: env["LUCID_NO_HELPER"] == "1" ? nil : makePrivilegedSource(), sources: sources)
        self.sampler = sampler
        let series: any SeriesSource = sampler
        let shell = ShellController(expandAll: env["LUCID_EXPAND_ALL"] == "1", series: series)
        self.shell = shell
        // Chip watts (IOReport) and the hottest sensor are on the Overview only: read them only there.
        let demand: @MainActor (ViewKind) -> Void = { kind in
            let d = PageDemand.sources(for: kind)
            Task { await sampler.setDemand(d) }
            // docker stats and code --status run only while a page that can show them is open
            IdentityStore.shared.setHeavyPageVisible(kind == .memory || kind == .apps || kind == .processes)
        }
        // LUCID_IDENTITY=off: no identity providers (A/B cost measurements).
        if env["LUCID_IDENTITY"] != "off" { IdentityStore.shared.start() }
        shell.onViewChange = demand
        shell.onFocusChange = { pids in Task { await sampler.setFocus(pids) } }
        demand(shell.currentKind)
        buildMenu()
        if let v = env["LUCID_VIEW"], let kind = ViewKind(rawValue: v) { shell.show(kind) }
        // Test hook: LUCID_SIZE=WxH sets the window size (page-height shots).
        if env["LUCID_SIZE"] == "min" {
            // LUCID_SIZE=min: the smallest window the user can drag to (window.minSize is a frame size).
            shell.window.setContentSize(shell.window.contentRect(forFrameRect: NSRect(origin: .zero, size: shell.window.minSize)).size)
        } else if let z = env["LUCID_SIZE"]?.split(separator: "x").compactMap({ Double($0) }), z.count == 2 {
            shell.window.setContentSize(NSSize(width: z[0], height: z[1]))
        }
        // Measurement hook: LUCID_VIEW_THEN=<view>@<seconds>[,<view>@<seconds>...] switches page at those times.
        for step in (env["LUCID_VIEW_THEN"] ?? "").split(separator: ",") {
            let t = step.split(separator: "@")
            if t.count == 2, let k = ViewKind(rawValue: String(t[0])), let d = Double(t[1]) {
                DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak shell] in shell?.show(k) }
            }
        }
        if let c = env["LUCID_COLLAPSE"] { shell.collapse(c) }
        shell.window.center()
        // Test hook: LUCID_FRONT=<n> (LUCID_SNAPSHOT implies 0) floats the window on the current Space, also
        // over a full-screen app, shifted n x 60 pt so parallel runs stay partly visible. A window on another
        // Space is not drawn: its snapshot comes out blank and the sampler pauses. The window never becomes
        // key and lets clicks through, so it does not take keystrokes or clicks from the app in use.
        if let f = env["LUCID_FRONT"] ?? (env["LUCID_SNAPSHOT"] != nil ? "0" : nil), let n = Double(f) {
            // Only an accessory app (no Dock icon) may put a window on another app's full-screen Space.
            NSApp.setActivationPolicy(.accessory)
            let w = shell.window
            w.collectionBehavior.formUnion([.canJoinAllSpaces, .fullScreenAuxiliary])
            w.level = .floating
            w.ignoresMouseEvents = env["LUCID_PERF_MOUSE"] != "1"   // LUCID_PERF_MOUSE=1: measurement runs move the pointer over the picture
            var o = w.frame.origin; o.x += n * 60; o.y -= n * 40; w.setFrameOrigin(o)
            if env["LUCID_INVISIBLE"] == "1" { w.alphaValue = 0 } else if env["LUCID_INVISIBLE"] == "3" { w.orderFrontRegardless(); var f = w.frame; f.origin = NSPoint(x: 9000, y: 9000); w.setFrame(f, display: true)
                // ordering front clamped the window to this Mac's screen; off every screen it can be any size again (LUCID_SIZE=WxH larger than the display)
                if let z = env["LUCID_SIZE"]?.split(separator: "x").compactMap({ Double($0) }), z.count == 2 { w.setContentSize(NSSize(width: z[0], height: z[1])) } }  // 3: fully drawn but far off every screen
            else if env["LUCID_INVISIBLE"] == "2" { w.alphaValue = 0.004 }  // 2: near-invisible but still captured   // measurement: on screen for the system (not occluded) but never seen
            w.orderFrontRegardless()
            if env["LUCID_PERF_MOUSE"] == "1" { NSApp.activate(); w.makeKey() }   // hover tracking needs a key window
        } else {
            shell.window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        // Hidden window: its heroes release their GPU state after a few seconds; hand the freed heap pages back too.
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: shell.window, queue: .main) { n in
            if let w = n.object as? NSWindow, !w.occlusionState.contains(.visible) { MemoryRelief.trimSoon(); DispatchQueue.main.asyncAfter(deadline: .now() + 4) { MemoryRelief.trimSoon() } }
        }
        if Diagnostics.enabled, let f = env["LUCID_SPEED_FAKE"], !f.isEmpty {
            if f == "1" || f == "testing" || f == "failed" { SpeedTestController.shared.useSampleResults() }
            if f != "1" { SpeedTestController.shared.useSampleState(f) }
        }   // test hook: sample results, no test
        SpeedTestController.shared.start()   // the daily test: never in diagnostics runs
        startSampling(sampler)
        // A Mac that cannot report sensors (a VM): say so once. Not in test-hook runs (no sheet over a snapshot).
        if !testHooks && env["LUCID_FRONT"] == nil && env["LUCID_SNAP_DIR"] == nil { LaunchCheck.showIfNeeded(on: shell.window) }

        // Anonymous problem reports: crash-file scan, own events, and the one-click first-launch question (a sheet on the window).
        ReportsController.shared.start(window: shell.window, forceSheet: env["LUCID_SHOW_CONSENT"] == "1")
        if let o = env["LUCID_OPEN_SETTINGS"], !o.isEmpty { openSettings(tab: SettingsTab(rawValue: o)) }   // test hook (diagnostics only)

        if let q = env["LUCID_FILTER"] { shell.setSearch(q) }
        // Measurement hook: LUCID_ORDER=out@<s>,front@<s>... hides / shows the window (occlusion: the heroes pause, then release after 30 s).
        for step in (env["LUCID_ORDER"] ?? "").split(separator: ",") {
            let t = step.split(separator: "@")
            if t.count == 2, let d = Double(t[1]) {
                let out = t[0] == "out"
                DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in
                    guard let w = self?.shell?.window else { return }
                    if out { self?.savedOrigin = w.frame.origin; w.setFrameOrigin(NSPoint(x: 9000, y: 9000)) } else { w.setFrameOrigin(self?.savedOrigin ?? NSPoint(x: 100, y: 100)); w.orderFrontRegardless() }
                }
            }
        }
        // Measurement hook: LUCID_SNAP_SERIES=<seconds>[,<seconds>...] with LUCID_SNAP_DIR writes <dir>/<n>.png at those times (return-render checks).
        if let rawDir = env["LUCID_SNAP_DIR"], let dir = SafeOutput.checked(rawDir + "/x", for: "LUCID_SNAP_DIR").map({ ($0 as NSString).deletingLastPathComponent }) {
            for (i, d) in (env["LUCID_SNAP_SERIES"] ?? "").split(separator: ",").compactMap({ Double($0) }).enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in self?.writeSnapshot(to: "\(dir)/\(i).png") }
            }
        }
        if let raw = env["LUCID_SNAPSHOT"], let path = SafeOutput.checked(raw, for: "LUCID_SNAPSHOT") {
            Task { [weak self] in
                let delay = Double(self?.env["LUCID_SNAPSHOT_DELAY"] ?? "") ?? 5
                try? await Task.sleep(for: .seconds(delay))
                if let name = self?.env["LUCID_SELECT"] {
                    self?.shell?.selectByName(name)
                    try? await Task.sleep(for: .seconds(Double(self?.env["LUCID_SELECT_WAIT"] ?? "") ?? 1.5))
                }
                if self?.env["LUCID_DIAGNOSE"] == "1" {
                    self?.shell?.diagnoseClicked(nil)
                    try? await Task.sleep(for: .seconds(1))
                }
                self?.writeSnapshot(to: path)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { BatteryModel.shared.save(); TelemetryController.shared.flushAtQuit() }

    private func startSampling(_ sampler: Sampler) {
        let hooks = testHooks
        // Measurement hook: LUCID_NO_APPLY=1 samples but never touches the UI (cost of the sampler alone).
        let noApply = env["LUCID_NO_APPLY"] == "1"
        loop = Task(priority: .utility) { [weak self] in
            _ = await sampler.sample()                       // primer: fills caches, no rates yet
            try? await Task.sleep(for: .milliseconds(300))
            let clock = ContinuousClock()
            var tick = 0
            let diagnoseEvery = Cadence.ticks(every: 3)
            // While the window is hidden only the battery is read (about 0.07 ms): history, events and chargers go on.
            let hiddenBattery = BatterySource()
            while !Task.isCancelled {
                let started = clock.now
                guard let self else { return }
                // A hidden window needs no updates; deltas just span a longer interval.
                if hooks || (self.shell?.window.occlusionState.contains(.visible) ?? true) {
                    let p0 = Prof.on ? Prof.procNs() : 0
                    let snap = await sampler.sample()
                    ReportsController.shared.observe(snap.system)
                    if Prof.on { Prof.add("sample(process cpu)", Prof.procNs() &- p0) }
                    if !noApply { self.shell?.apply(snap) }
                    if tick % diagnoseEvery == 0 {
                        // Diagnosis about every 3 s (every 2nd tick at 2 s), off the main thread.
                        let found = await Task.detached(priority: .utility) { () -> [Finding] in
                            let t = Prof.threadNs(); let f = Diagnosis.run(snap)
                            if Prof.on { let d = Prof.threadNs() &- t; Task { @MainActor in Prof.add("diagnosis", d) } }
                            return f
                        }.value
                        if !Self.skipCard {
                            Prof.time("setFindings") { self.shell?.setFindings(found) }
                        }
                    }
                    Prof.tick()
                    tick += 1
                } else if let hiddenBattery {
                    var b = hiddenBattery.read()
                    b?.healthPercent = BatteryHealthReader.shared.current()
                    BatteryModel.shared.ingestBatteryOnly(b)
                }
                try? await Task.sleep(until: started + .seconds(Cadence.tickSeconds), tolerance: .seconds(Cadence.tickSeconds * 0.1), clock: clock)
            }
        }
    }

    /// LUCID_SKIP=card (measuring only): findings are not shown. Read once.
    private static let skipCard = (ProcessInfo.processInfo.environment["LUCID_SKIP"] ?? "").contains("card")
    private var savedOrigin: NSPoint?
    private func writeSnapshot(to path: String) {
        shell?.refreshVisible()
        // Real capture of our own window (glass included); LUCID_SNAPSHOT_METHOD=cache forces the old cacheDisplay path.
        var png: Data? = nil
        if env["LUCID_SNAPSHOT_METHOD"] != "cache", let w = shell?.window { png = WindowCapture.png(of: w) }
        if png == nil { png = shell?.snapshotPNG() }
        let ok = (try? png?.write(to: URL(fileURLWithPath: path))) != nil
        print("LUCID_SNAPSHOT written=\(ok) path=\(path) \(shell?.statsLine ?? "")")
        fflush(stdout)
    }

    // MARK: menu

    private func buildMenu() {
        guard let shell else { return }
        let main = NSMenu()

        func item(_ menu: NSMenu, _ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) {
            let it = NSMenuItem(title: title, action: action, keyEquivalent: key)
            it.keyEquivalentModifierMask = key.isEmpty ? [] : mods
            it.target = target
            menu.addItem(it)
        }
        func submenu(_ title: String) -> NSMenu {
            let host = NSMenuItem(); main.addItem(host)
            let m = NSMenu(title: title); host.submenu = m
            return m
        }

        let app = submenu("Lucid")
        item(app, "About Lucid", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        app.addItem(.separator())
        item(app, "Settings\u{2026}", #selector(openSettings(_:)), ",", target: self)
        app.addItem(.separator())
        item(app, "Hide Lucid", #selector(NSApplication.hide(_:)), "h")
        item(app, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        app.addItem(.separator())
        item(app, "Quit Lucid", #selector(NSApplication.terminate(_:)), "q")

        // ⌘W closes the front window (Settings or the main window; closing the main window quits, see applicationShouldTerminateAfterLastWindowClosed)
        let file = submenu("File")
        item(file, "Close", #selector(NSWindow.performClose(_:)), "w")

        let edit = submenu("Edit")
        item(edit, "Copy", #selector(NSText.copy(_:)), "c")
        item(edit, "Select All", #selector(NSText.selectAll(_:)), "a")
        edit.addItem(.separator())
        item(edit, "Find", #selector(ShellController.focusSearch(_:)), "f", target: shell)

        let view = submenu("View")
        for (i, k) in ViewKind.allCases.enumerated() {
            if !k.isAvailable(hasBattery: BatteryModel.machineHasBattery, hasFans: FanProbe.machineHasFans) { continue }
            let it = NSMenuItem(title: k.title, action: #selector(goToPage(_:)), keyEquivalent: k.shortcut)
            it.target = self
            it.tag = i
            view.addItem(it)
        }
        view.addItem(.separator())
        let motionItem = NSMenuItem(title: "Motion", action: nil, keyEquivalent: "")
        let motionMenu = NSMenu(title: "Motion")
        motionMenu.delegate = self
        for m in MotionSetting.allCases {
            let it = NSMenuItem(title: m.title, action: #selector(setMotion(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = m.rawValue
            motionMenu.addItem(it)
        }
        motionItem.submenu = motionMenu
        view.addItem(motionItem)
        let picItem = NSMenuItem(title: "Overview Picture", action: nil, keyEquivalent: "")
        let picMenu = NSMenu(title: "Overview Picture")
        for p in OverviewPicture.allCases {
            let it = NSMenuItem(title: p.title, action: #selector(setPicture(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = p.rawValue
            picMenu.addItem(it)
        }
        picItem.submenu = picMenu
        view.addItem(picItem)
        let lookItem = NSMenuItem(title: "Appearance", action: nil, keyEquivalent: "")
        let lookMenu = NSMenu(title: "Appearance")
        for a in AppearanceSetting.allCases {
            let it = NSMenuItem(title: a.title, action: #selector(setAppearance(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = a.rawValue
            lookMenu.addItem(it)
        }
        lookItem.submenu = lookMenu
        view.addItem(lookItem)
        view.addItem(.separator())
        item(view, "Show/Hide Sidebar", #selector(ShellController.toggleSidebar(_:)), "s", [.command, .control], target: shell)
        item(view, "Show/Hide Inspector", #selector(ShellController.toggleInspector(_:)), "i", [.command, .option], target: shell)
        view.addItem(.separator())
        item(view, "Why Is My Mac Slow?", #selector(ShellController.diagnoseClicked(_:)), "d", [.command, .shift], target: shell)

        let go = submenu("Go")
        item(go, "Back", #selector(ShellController.goBack(_:)), "[", target: shell)
        item(go, "Forward", #selector(ShellController.goForward(_:)), "]", target: shell)

        let proc = submenu("Process")
        item(proc, "Quit Process", #selector(ShellController.quitSelected(_:)), "q", [.command, .option], target: shell)
        item(proc, "Force Quit Process", #selector(ShellController.forceQuitSelected(_:)), "q", [.command, .option, .shift], target: shell)

        let win = submenu("Window")
        item(win, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        item(win, "Zoom", #selector(NSWindow.performZoom(_:)))
        NSApp.windowsMenu = win

        let help = submenu("Help")
        item(help, "Report a Problem\u{2026}", #selector(reportAProblem(_:)), target: self)
        item(help, "Copy Diagnostics", #selector(copyDiagnostics(_:)), target: self)
        NSApp.helpMenu = help

        NSApp.mainMenu = main
    }

    @objc private func reportAProblem(_ sender: Any?) { ReportsController.shared.reportAProblem() }
    @objc private func copyDiagnostics(_ sender: Any?) { ReportsController.shared.copyDiagnostics() }

    private var settingsWindow: SettingsWindow?
    @objc private func openSettings(_ sender: Any?) { openSettings(tab: nil) }
    private func openSettings(tab: SettingsTab?) {
        TelemetryController.shared.settingsOpened()
        if settingsWindow == nil { settingsWindow = SettingsWindow(helperHealth: { [weak self] in self?.shell?.helperHealth ?? .unknown }) }
        settingsWindow?.show(tab: tab)
    }

    @objc private func setMotion(_ sender: NSMenuItem) {
        if let r = sender.representedObject as? String, let m = MotionSetting(rawValue: r) { MotionSetting.current = m }
    }

    /// The Motion menu says why its choices are off while Reduce Motion is on.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu.title == "Motion" else { return }
        while let first = menu.items.first, first.tag == 999 { menu.removeItem(first) }
        guard MotionSetting.reduceMotion else { return }
        let note = NSMenuItem(title: "Reduce Motion is on (System Settings): Still", action: nil, keyEquivalent: "")
        note.tag = 999
        let sep = NSMenuItem.separator(); sep.tag = 999
        menu.insertItem(sep, at: 0); menu.insertItem(note, at: 0)
    }

    @objc private func setPicture(_ sender: NSMenuItem) {
        OverviewPicture.current = OverviewPicture.resolve(sender.representedObject as? String)
    }

    @objc private func setAppearance(_ sender: NSMenuItem) {
        if let r = sender.representedObject as? String, let a = AppearanceSetting(rawValue: r) { AppearanceSetting.current = a }
    }

    @objc private func goToPage(_ sender: NSMenuItem) {
        guard sender.tag < ViewKind.allCases.count else { return }
        shell?.show(ViewKind.allCases[sender.tag])
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let shell else { return true }
        if item.action == #selector(setMotion(_:)) {
            // Reduce Motion (System Settings > Accessibility > Display) forces Still: the choices are disabled and say so.
            let reduce = MotionSetting.reduceMotion
            item.state = (item.representedObject as? String) == MotionSetting.effective.rawValue ? .on : .off
            item.toolTip = reduce ? "Reduce Motion is on in System Settings, so the app stays Still." : nil
            return !reduce
        }
        if item.action == #selector(setPicture(_:)) {
            item.state = (item.representedObject as? String) == OverviewPicture.current.rawValue ? .on : .off
            return true
        }
        if item.action == #selector(setAppearance(_:)) {
            item.state = (item.representedObject as? String) == AppearanceSetting.current.rawValue ? .on : .off
            return true
        }
        return true
    }
}
