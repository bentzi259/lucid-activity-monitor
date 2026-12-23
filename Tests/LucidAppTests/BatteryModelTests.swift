import Foundation
import Observation
import Testing
import LucidCore
@testable import LucidInsight
@testable import Lucid

final class Counter: @unchecked Sendable { private(set) var n = 0; func bump() { n += 1 } }

/// BatteryModel with no window and no sampler: the model is fed directly.
@MainActor
struct BatteryModelTests {
    private func model() -> BatteryModel {
        BatteryModel(store: FileManager.default.temporaryDirectory.appendingPathComponent("lucid-bm-\(UUID().uuidString).json"))
    }
    private func snap(plugged: Bool, pct: Int = 60, mA: Int = 1000) -> BatterySnapshot {
        BatterySnapshot(externalConnected: plugged, isCharging: plugged, percent: pct, voltageMV: 12000, amperageMA: mA,
                        designCapacityMAh: 6249)
    }

    // U3: a hidden window still feeds the battery

    @Test func batteryOnlyFeedRecordsHistoryAndEvents() {
        let m = model()
        var events: [BatteryEvent] = []
        m.onEvent = { events.append($0) }
        m.ingestBatteryOnly(snap(plugged: true))
        #expect(m.hasBattery)
        #expect(m.history.points.count == 1)
        #expect(m.content != nil)
        #expect(!m.sidebarValue.isEmpty)
        m.ingestBatteryOnly(snap(plugged: false, pct: 59, mA: -1500))
        #expect(events.contains { $0.kind == .unplugged })
        #expect(m.onBatterySince != nil)
        #expect(m.latest?.externalConnected == false)
    }

    // O2: the page's observed properties change at most once a minute

    @Test func historyAndChargersAreNotRewrittenOnEveryTick() {
        let m = model()
        var b = snap(plugged: true)
        b.adapter = AdapterInfo(name: "96W", manufacturer: "Apple", watts: 94)
        m.ingestBatteryOnly(b)
        let fired = Counter()
        func watch() {
            withObservationTracking { _ = m.history; _ = m.chargers } onChange: { fired.bump() }
        }
        for _ in 0..<5 {
            watch()
            m.ingestBatteryOnly(b)                                  // same minute: nothing to add
        }
        #expect(fired.n == 0)
        #expect(m.history.points.count == 1)
    }
}
