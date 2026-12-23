import AppKit
import SwiftUI
import LucidCore
import LucidDesign
import LucidInsight

/// The Wow binding of each hero card: what a click on one of its objects says, which table row belongs to an object (and back), and how the card's
/// own legend is lit. Each closure reads the card's live model when it is called, so it always says the latest numbers.
@MainActor
enum WowBindings {
    private static var snap: Snapshot? { WowCenter.shared.snapshot }

    static func cpu(live: Live<[Double]>, topology: CPUTopology, hover: ChipHeroHover) -> WowBinding {
        let layout = CPULayout.make(topology)
        let clusters = Array(topology.clusters.prefix(CPULayout.maxClusters))
        return WowBinding(describe: { hit in
            if hit.slot >= CPUHeroView.coreSlot {
                let k = hit.slot - CPUHeroView.coreSlot
                guard k < layout.cores.count else { return nil }
                let core = layout.cores[k], c = clusters[min(core.cluster, clusters.count - 1)]
                let l = CPUHeroMap.renderLoads(live.value, layout: layout)[k]
                let l2 = c.l2Bytes > 0 ? " The \(c.cores) cores of the cluster share \(CPUTopology.size(c.l2Bytes)) of L2 cache." : ""
                return WowCard(hero: .cpu, slot: hit.slot, title: "\(c.name) core \(core.tag)", value: l < 0.01 ? "idle" : WowExplain.pct(l) + " busy",
                               body: "One core of the \(c.name.lowercased()) cluster.\(l2) The system does not say which app is running on a single core, and it changes many times a second; the apps listed beside the picture are the total over all cores.", hint: nil, rowID: nil)
            }
            guard hit.slot < clusters.count else { return nil }
            let avg = CPUHeroMap.clusterAverages(CPUHeroMap.renderLoads(live.value, layout: layout), layout: layout)
            let c = clusters[hit.slot]
            return WowExplain.cpuCluster(index: hit.slot, name: c.name, cores: c.cores, l2Bytes: c.l2Bytes, load: hit.slot < avg.count ? avg[hit.slot] : 0, snapshot: snap)
        }, hover: { hover.slot = $0 })
    }

    static func gpu(live: Live<GPUState>, hover: ChipHeroHover) -> WowBinding {
        func sheets() -> [GPUHeroMap.Sheet] { GPUHeroMap.sheets(apps: live.value.apps, busy: live.value.busy) }
        return WowBinding(describe: { hit in
            let s = live.value, sh = sheets()
            guard hit.slot < sh.count else { return nil }
            let w = sh[hit.slot], app = w.isRest ? nil : s.apps.first { $0.name == w.name }
            return WowExplain.gpuWindow(index: hit.slot, name: w.name, percent: w.percent, isRest: w.isRest, busy: s.busy, cores: s.cores, appID: app?.id, why: app?.why)
        }, slotForRow: { id in
            let s = live.value
            guard let app = s.apps.first(where: { $0.id == id }) else { return nil }
            return sheets().firstIndex { !$0.isRest && $0.name == app.name }
        }, hover: { hover.slot = $0 })
    }

    static func memory(model: MemoryHeroModel) -> WowBinding {
        WowBinding(describe: { hit in
            guard let i = model.input, let cat = MemCat(rawValue: hit.slot) else { return nil }
            let bytes: [UInt64] = [i.wired, i.app, i.compressed, i.cached, i.free]
            return WowExplain.memoryLayer(cat, bytes: bytes[cat.rawValue], total: i.total, swapMiB: i.swapUsedMiB, pressure: i.pressure, snapshot: snap)
        }, slotForRow: { id in
            // an app's memory is the "App memory" layer
            snap?.groups.first { $0.id == id }.map { $0.kind == .app ? MemCat.app.rawValue : nil } ?? nil
        }, hover: { model.hover.index = $0 })
    }

    static func network(model: NetworkHeroModel) -> WowBinding {
        WowBinding(describe: { hit in
            guard let i = model.input else { return nil }
            switch hit.slot {
            case WowNetSlot.link, WowNetSlot.mac, WowNetSlot.router: return WowExplain.networkObject(slot: hit.slot, input: i)
            case NetworkHeroMap.elseSlot: return WowExplain.networkApp(slot: hit.slot, name: "Everything else", down: i.elseDown, up: i.elseUp, appID: nil, snapshot: snap)
            default:
                guard hit.slot < i.apps.count else { return nil }
                let a = i.apps[hit.slot]
                return WowExplain.networkApp(slot: hit.slot, name: a.name, down: a.down, up: a.up, appID: a.id, snapshot: snap)
            }
        }, slotForRow: { id in model.input?.apps.firstIndex { $0.id == id } },
           hover: { model.hover.index = $0 })
    }

    static func storage(model: StorageModel, hover: StorageHover) -> WowBinding {
        WowBinding(describe: { hit in
            guard hit.slot < StorageDiscMap.kinds.count else { return nil }
            let kind = StorageDiscMap.kinds[hit.slot]
            let bytes = model.segments.first { $0.kind == kind }?.bytes ?? 0
            return WowExplain.storageSegment(kind: kind, bytes: bytes, total: model.space?.total ?? 0)
        }, hover: { hover.kind = $0.flatMap { $0 < StorageDiscMap.kinds.count ? StorageDiscMap.kinds[$0] : nil } })
    }

    static func city(model: APCityModel) -> WowBinding {
        WowBinding(describe: { hit in
            guard let apps = model.apps, hit.slot < apps.count else { return nil }
            return WowExplain.appTower(rank: hit.slot, app: apps[hit.slot], snapshot: snap)
        }, slotForRow: { id in model.apps?.prefix(APCityMap.maxTowers).firstIndex { $0.id == id } },
           hover: { model.hover = $0 })
    }

    static func root(model: APRootModel) -> WowBinding {
        WowBinding(describe: { hit in
            guard let i = model.input else { return nil }
            let dom = APRootMap.classify(i.procs)
            if let id = hit.rowID, let p = i.procs.first(where: { $0.id == id }) {
                return WowExplain.processNeedle(slot: hit.slot, proc: p, domain: dom[id], snapshot: snap)
            }
            guard let d = APDomain(rawValue: hit.slot) else { return nil }
            return WowExplain.domain(d, count: APRootMap.counts(dom)[d.rawValue])
        }, slotForRow: { id in
            guard let i = model.input else { return nil }
            return APRootMap.classify(i.procs)[id]?.rawValue
        }, hover: { model.hover = $0 })
    }
}

extension WowExplain {
    /// Network objects the scene draws: the link (Wi-Fi waves or the cable), this Mac, the router.
    static func networkObject(slot: Int, input i: NetworkHeroInput) -> WowCard {
        let l = i.link
        let rate = "\(Fmt.rate(i.down ?? 0)) down and \(Fmt.rate(i.up ?? 0)) up"
        switch slot {
        case WowNetSlot.link:
            switch l.kind {
            case .wifi:
                var b = "\(NetworkText.wifiLine(l))."
                if let r = l.rssi { b += " Signal \(NetworkText.dbm(r))" + (l.noise.map { " over \(NetworkText.dbm($0)) noise" } ?? "") + ": \(NetworkText.signalWord(rssi: r))." }
                if let tx = l.txMbps { b += " The radios agreed on \(Int(tx.rounded())) Mbps; that is the link's ceiling, not your download speed." }
                return WowCard(hero: .network, slot: slot, title: "Wi-Fi link", value: l.rssi.map { NetworkText.dbm($0) }, body: b,
                               hint: (l.rssi ?? 0) < -70 ? "A weak signal slows everything: move closer to the router or switch to its 5 GHz band." : nil)
            case .wired:
                return WowCard(hero: .network, slot: slot, title: l.name.isEmpty ? "Wired link" : l.name, value: l.linkMbps.map { NetworkText.linkSpeed($0) },
                               body: "A cable on \(l.iface)" + (l.linkMbps.map { " negotiated \(NetworkText.linkSpeed($0))" } ?? "") + ". Right now it carries \(rate).")
            case .none:
                return WowCard(hero: .network, slot: slot, title: "Not connected", body: "This Mac has no default route, so no network path out.", hint: "Check Wi-Fi or the cable in System Settings, Network.")
            }
        case WowNetSlot.mac:
            let top = i.apps.first
            return WowCard(hero: .network, slot: slot, title: "This Mac", value: Fmt.rate((i.down ?? 0) + (i.up ?? 0)),
                           body: "Everything on this Mac together moves \(rate)." + (top.map { " The busiest app is \($0.name) (\(Fmt.rate($0.down + $0.up)))." } ?? " No app is using the network right now."),
                           rowID: top?.id)
        default:
            return WowCard(hero: .network, slot: slot, title: l.kind == .wifi ? "Router" : "The other end", body: l.kind == .none ? "Nothing is connected." : "The other end of the link: your router or access point. Its distance, the walls between and its band (5 GHz is faster but shorter-range than 2.4) decide how good a Wi-Fi link is.")
        }
    }
}
