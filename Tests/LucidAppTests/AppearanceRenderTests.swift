import AppKit
import SwiftUI
import Testing
import LucidCore
import LucidDesign
@testable import LucidInsight
import LucidPanels
@testable import Lucid

/// Offscreen renders of the Overview, the charging card and the cloud in both appearances. No window is ever shown:
/// views live in an unordered NSWindow. Liquid Glass does not render offscreen, so cards use the flat fill.
/// With LUCID_APPEARANCE_OUT=<dir> the PNGs are saved there; the test always checks that light is really light.
@MainActor
struct AppearanceRenderTests {
    static let sizes = (overview: CGSize(width: 1320, height: 900), battery: CGSize(width: 1000, height: 760))

    // MARK: fixtures

    static func snapshot() -> Snapshot {
        let names: [(String, String, GroupKind, Double, UInt64)] = [
            ("xcode", "Xcode", .app, 2.4, 6), ("safari", "Safari", .app, 0.6, 3), ("chrome", "Google Chrome", .app, 1.3, 5),
            ("code", "Code", .app, 0.9, 4), ("slack", "Slack", .app, 0.2, 2), ("music", "Music", .app, 0.1, 1),
            ("sys", "System", .system, 0.4, 3), ("claude", "Claude", .app, 0.7, 3), ("mail", "Mail", .app, 0.05, 1),
        ]
        var groups: [GroupRecord] = []
        var pid: Int32 = 200
        for (id, name, kind, cpu, gib) in names {
            var procs: [ProcessRecord] = []
            let count = kind == .system ? 6 : 5
            for i in 0..<count {
                pid += 1
                procs.append(ProcessRecord(id: "\(pid)-1", pid: pid, ppid: i == 0 ? 1 : pid - Int32(i), uid: 501, name: i == 0 ? name : "\(name) Helper \(i)",
                                           path: "/Applications/\(name).app/Contents/MacOS/\(name)", startSec: 1, groupID: id, source: .own,
                                           footprint: gib * 1_073_741_824 / UInt64(count) , cpuCores: cpu / Double(count)))
            }
            var g = GroupRecord(id: id, name: name, kind: kind, bundlePath: kind == .app ? "/Applications/\(name).app" : nil, processes: procs,
                                footprint: gib * 1_073_741_824, cpuCores: cpu, energyW: cpu * 1.4, diskBytesPerSec: 2e6 * cpu)
            g.netInBytesPerSec = 4e5 * cpu; g.netOutBytesPerSec = 1e5 * cpu
            g.cpuHistory = (0..<60).map { Float(cpu) * (0.6 + 0.4 * Float(sin(Double($0) / 5))) }
            groups.append(g)
        }
        var sys = SystemStats()
        sys.cpuCoresUsed = 6.3; sys.cpuCoresTotal = 14; sys.coreLoads = (0..<14).map { 0.1 + 0.8 * abs(sin(Double($0) * 0.9)) }
        sys.systemPowerW = 14.5; sys.cpuPowerW = 6.1; sys.gpuPowerW = 1.2; sys.anePowerW = 0.2; sys.gpuUtilization = 18; sys.hottestSensorC = 58
        let mem = SystemMemory(total: 36 << 30, app: 14 << 30, wired: 5 << 30, compressed: 2 << 30, cached: 9 << 30, free: 6 << 30,
                               swapUsedMiB: 800, swapTotalMiB: 14336, pressureLevel: 1)
        return Snapshot(timestampNs: 1, groups: groups, memory: mem, processCount: groups.reduce(0) { $0 + $1.processes.count }, system: sys)
    }

    static func render(_ view: NSView, size: CGSize, dark: Bool) async -> NSBitmapImageRep {
        let win = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.frame = CGRect(origin: .zero, size: size)
        win.contentView = view
        for _ in 0..<4 {
            view.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(120))
        }
        view.layoutSubtreeIfNeeded()
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        win.contentView = nil
        return rep
    }

    static func meanLuma(_ rep: NSBitmapImageRep) -> Double {
        var sum = 0.0, n = 0.0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 7) { for x in stride(from: 0, to: rep.pixelsWide, by: 7) {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            sum += 0.2126 * Double(c.redComponent) + 0.7152 * Double(c.greenComponent) + 0.0722 * Double(c.blueComponent); n += 1
        } }
        return n > 0 ? sum / n : 0
    }

    static func save(_ rep: NSBitmapImageRep, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["LUCID_APPEARANCE_OUT"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if let d = rep.representation(using: .png, properties: [:]) { try? d.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name)) }
    }

    // MARK: tests

    @Test func overviewIsLightInLightAndDarkInDark() async {
        OVDiag.flatShots = true
        defer { OVDiag.flatShots = false }
        var lumas: [Bool: Double] = [:]
        for dark in [false, true] {
            let model = OverviewModel()
            let snap = Self.snapshot()
            model.animates = false
            model.ingest(snap)
            model.publish(snap, findings: [])
            let host = NSHostingView(rootView: OverviewPage(model: model))
            host.sizingOptions = []
            let rep = await Self.render(host, size: Self.sizes.overview, dark: dark)
            Self.save(rep, "overview-\(dark ? "dark" : "light").png")
            lumas[dark] = Self.meanLuma(rep)
        }
        // The Neural cosmos picture is a dark space panel inside a light glass frame (additive glow cannot be inverted),
        // so a light page is lighter than 0.5 on average, not the 0.75 of the old all-light cloud page.
        #expect(lumas[false]! > 0.5)
        #expect(lumas[false]! > lumas[true]! + 0.3)
        #expect(lumas[true]! < 0.28)           // the picture card is now 16:10 and larger on the page, so a little brighter than before
    }

    /// Glass instruments, like the cosmos, is a dark panel inside a light glass frame: a light page stays light overall.
    @Test func glassInstrumentsIsADarkPanelInALightFrame() async {
        OVDiag.flatShots = true
        defer { OVDiag.flatShots = false }
        var lumas: [Bool: Double] = [:]
        for dark in [false, true] {
            let model = OverviewModel()
            model.picture = .glassInstruments
            let snap = Self.snapshot()
            model.animates = false
            model.ingest(snap)
            model.publish(snap, findings: [])
            let host = NSHostingView(rootView: OverviewPage(model: model))
            host.sizingOptions = []
            let rep = await Self.render(host, size: Self.sizes.overview, dark: dark)
            Self.save(rep, "overview-instruments-\(dark ? "dark" : "light").png")
            lumas[dark] = Self.meanLuma(rep)
        }
        #expect(lumas[false]! > 0.45)
        #expect(lumas[false]! > lumas[true]! + 0.25)
        #expect(lumas[true]! < 0.25)
    }

    @Test func chargingCardRendersInBothAppearances() async {
        BatteryChrome.flat = true
        defer { BatteryChrome.flat = false }
        var lumas: [Bool: Double] = [:]
        for dark in [false, true] {
            let card = ChargingCardModel()
            card.has = true; card.pill = "Charging"; card.title = "Charging at full speed"; card.sub = "About 42 minutes to full, 20 V x 4.7 A from the charger."
            card.tone = .green; card.percent = 72; card.showBolt = true; card.meter = 0.7
            card.flow = [BatteryFlowItem(label: "Charger", value: "94 W", tip: "", tone: .teal), BatteryFlowItem(label: "Mac uses", value: "14 W", tip: "", tone: .purple),
                         BatteryFlowItem(label: "Into battery", value: "62 W", tip: "", tone: .green)]
            card.reasons = [BatteryReasonBox(symbol: "bolt.fill", text: "The charger is strong enough to fill the battery quickly.", tone: .green)]
            card.charger = BatteryCharger(name: "96 W USB-C Power Adapter", electrical: "20 V x 4.7 A = 94 W")
            card.health = "Health 96%"; card.cycles = "212 cycles"; card.temperature = "31.2 \u{00B0}C"
            let now = Date().timeIntervalSince1970
            let pts = (0..<300).map { i in BatteryHistory.Point(t: now - Double(300 - i) * 60 * 4, percent: 30 + (i * 40 / 300), plugged: i > 150) }
            let page = ZStack { PageBackdrop(); VStack(spacing: 14) { ChargingCard(model: card); ChargeChart(points: pts).frame(height: 130).padding(16).lucidGlassCard(24, flat: true) }.padding(22).frame(width: 1000, height: 760, alignment: .top) }
            let host = NSHostingView(rootView: page)
            host.sizingOptions = []
            let rep = await Self.render(host, size: Self.sizes.battery, dark: dark)
            Self.save(rep, "battery-\(dark ? "dark" : "light").png")
            lumas[dark] = Self.meanLuma(rep)
        }
        #expect(lumas[false]! > 0.7)
        #expect(lumas[true]! < 0.3)
    }

    /// The charging card fed with real readings (the four readings, a taper, a weak charger), in the Battery page and the Overview.
    @Test func chargingCardCauseScenariosRender() async {
        BatteryChrome.flat = true
        OVDiag.flatShots = true
        let shared = BatteryModel.shared
        defer { BatteryChrome.flat = false; OVDiag.flatShots = false; shared.ingest(battery: nil, timestampNs: nil, groups: []) }
        func reading(pct: Int, mA: Int, charging: Bool = true, wall: Int, load: Int, cell: Int, adapterW: Int = 94, name: String = "96W USB-C Power Adapter", stamp: Int) -> BatterySnapshot {
            BatterySnapshot(externalConnected: true, isCharging: charging, percent: pct, voltageMV: 12400, amperageMA: mA, minutesToFull: charging ? 104 : nil,
                            temperatureC: 33.1, cycleCount: 212, designCycleCount: 1000, nominalCapacityMAh: 5600, designCapacityMAh: 6249,
                            adapter: AdapterInfo(name: name, manufacturer: "Apple Inc.", watts: adapterW, voltageMV: 20000, currentMA: 4690),
                            systemPowerInMW: wall, systemLoadMW: load, adapterLossMW: 2600, chargingCurrentMA: 2315, chargingVoltageMV: 4150,
                            thermallyLimitedCounter: 0, healthPercent: 94, slowChargingReason: 0, notChargingReason: 0, cellVoltageMaxMV: cell, telemetryStamp: stamp)
        }
        let scenarios: [(String, BatterySnapshot)] = [
            ("a-mac-busy", reading(pct: 72, mA: 1417, wall: 85600, load: 69700, cell: 4130, stamp: 1)),
            ("d-draining", reading(pct: 72, mA: -1520, charging: false, wall: 88100, load: 103100, cell: 4070, stamp: 2)),
            ("taper-85", reading(pct: 85, mA: 1100, wall: 40000, load: 20000, cell: 4120, stamp: 3)),
            ("weak-30w", reading(pct: 63, mA: 500, wall: 28000, load: 24000, cell: 3900, adapterW: 30, name: "30W USB-C Power Adapter", stamp: 4)),
        ]
        var groups = Self.snapshot().groups
        for i in groups.indices { groups[i].energyW = (groups[i].energyW ?? 0) * 4 }
        for (name, b) in scenarios {
            shared.ingest(battery: nil, timestampNs: nil, groups: [])
            for tick in 1...4 { shared.ingest(battery: b, timestampNs: UInt64(tick) * 2_000_000_000, groups: groups) }
            #expect(shared.content?.reasons.isEmpty == false)
            for dark in [false, true] {
                let page = NSHostingView(rootView: BatteryPage(model: shared)); page.sizingOptions = []
                Self.save(await Self.render(page, size: Self.sizes.battery, dark: dark), "battery-\(name)-\(dark ? "dark" : "light").png")
                if name == "a-mac-busy" || name == "taper-85" {
                    let om = OverviewModel(); let snap = Self.snapshot(); om.animates = false; om.ingest(snap); om.publish(snap, findings: [])
                    let host = NSHostingView(rootView: OverviewPage(model: om)); host.sizingOptions = []
                    Self.save(await Self.render(host, size: CGSize(width: 1320, height: 1500), dark: dark), "overview-\(name)-\(dark ? "dark" : "light").png")
                }
            }
        }
    }

    @Test func cloudFollowsAppearanceAndSwitchesLive() async {
        let snap = Self.snapshot()
        let nodes = CloudNodes.make(from: snap, selected: nil) { _ in nil }
        let cloud = ProcessCloudView(frame: CGRect(x: 0, y: 0, width: 980, height: 440))
        cloud.motion = .still
        var lumas: [Bool: Double] = [:]
        // The same view object goes dark -> light -> dark: appearance changes are applied live.
        let win = NSWindow(contentRect: cloud.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = cloud
        for dark in [true, false, true] {
            win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            cloud.update(nodes: nodes, animated: false)
            for _ in 0..<3 { cloud.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(100)) }
            let rep = cloud.bitmapImageRepForCachingDisplay(in: cloud.bounds)!
            cloud.cacheDisplay(in: cloud.bounds, to: rep)
            let l = Self.meanLuma(rep)
            if lumas[dark] == nil { lumas[dark] = l }
            Self.save(rep, "cloud-\(dark ? "dark" : "light").png")
        }
        #expect(lumas[false]! > 0.7)
        #expect(lumas[true]! < 0.25)
    }
}
