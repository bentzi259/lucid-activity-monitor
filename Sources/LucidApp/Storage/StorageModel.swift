import AppKit
import Foundation
import Observation
import LucidCore
import LucidInsight

/// Read and write bytes per second of the whole internal disk.
struct DiskRate: Equatable {
    var read: Double
    var write: Double
}

/// Values that change on every sample: Core Animation views follow them, SwiftUI never sees them.
@MainActor
final class StorageLive {
    let rate = Live<DiskRate?>(nil)
    let busy = Live<DiskBusy?>(nil)
    let space = Live<StorageSpace?>(nil)
    let readHist = Live<[Double]>([]), writeHist = Live<[Double]>([])
    let top = Live<[DiskUser]>([])
}

/// Everything the Storage page and the Overview card show.
///
/// Cost rules (measured): per 2 s sample, one IOKit counter read (< 1 ms) and a sort of the app list.
/// Volume space (12 ms, because macOS works out the purgeable part) is read at most every 30 s, off the main thread.
/// Folder sizes, the APFS layout, snapshots and the SSD page are read only when the Storage page is open, off the main
/// thread, at most once per 10 minutes, with a time cap per folder.
@MainActor @Observable
final class StorageModel {
    static let shared = StorageModel()

    // Structure: written only when the value changed, so SwiftUI re-evaluates only when something really moved.
    private(set) var space: StorageSpace?
    private(set) var layout: APFSLayout?
    private(set) var others: [StorageVolumeInfo] = []
    private(set) var items: [StorageItem] = []
    private(set) var snapshots: LocalSnapshots?
    private(set) var ssd: SSDHealth?
    private(set) var ssdChecked = false
    private(set) var measuring = false
    private(set) var measuredAt: Date?
    private(set) var swapUsedMiB: Double = 0
    private(set) var swapTotalMiB: Double = 0
    private(set) var topRows: [DiskUser] = []
    private(set) var sidebarValue = ""

    @ObservationIgnored let live = StorageLive()
    @ObservationIgnored private var lastCounters: DiskIOCounters?
    @ObservationIgnored private var lastNs: UInt64 = 0
    @ObservationIgnored private var readHist: [Double] = []
    @ObservationIgnored private var writeHist: [Double] = []
    @ObservationIgnored private var spaceAt = Date.distantPast
    @ObservationIgnored private var spaceBusy = false
    @ObservationIgnored private var heavyAt = Date.distantPast
    @ObservationIgnored private var pageVisible = false
    nonisolated static let histLen = 300          // 10 minutes at one sample every 2 s
    nonisolated static let spaceEvery: TimeInterval = 30
    nonisolated static let cacheFor: TimeInterval = 600
    /// Per folder and in total; a folder that is not done by then shows "too big to measure quickly".
    nonisolated static let perFolderCap: TimeInterval = 25
    nonisolated static let totalCap: TimeInterval = 90

    init() {}

    /// Tests and offscreen shots: puts known values in place of the readers' output.
    func seed(space: StorageSpace?, layout: APFSLayout?, items: [StorageItem], snapshots: LocalSnapshots?, ssd: SSDHealth?, others: [StorageVolumeInfo],
              swapUsedMiB: Double, swapTotalMiB: Double, measuredAt: Date?, measuring: Bool = false) {
        self.space = space; self.layout = layout; self.items = items; self.snapshots = snapshots; self.ssd = ssd; self.ssdChecked = true
        self.others = others; self.swapUsedMiB = swapUsedMiB; self.swapTotalMiB = swapTotalMiB; self.measuredAt = measuredAt; self.measuring = measuring
        live.space.set(space)
        sidebarValue = StorageText.sidebar(space)
    }

    /// Shots only: the rows of the busiest-apps list.
    func seedTop(_ top: [DiskUser]) { topRows = top.map { DiskUser(id: $0.id, name: $0.name, bundlePath: $0.bundlePath, bytesPerSec: 0) }; live.top.set(top) }

    /// Shots only: one synchronous pass of the real readers (the same calls the page makes in the background).
    func seedFromMachine(folderCap: TimeInterval = 20) {
        let sp = StorageReader.space()
        var its: [StorageItem] = []
        for t in StorageCatalog.targets() { its.append(StorageItem(id: t.id, title: t.title, path: t.path, measure: FolderMeasurer.measure(t, timeout: folderCap))) }
        seed(space: sp, layout: APFSLayout.read(dataDevice: StorageReader.dataDevice()), items: its, snapshots: LocalSnapshots.read(), ssd: SSDHealthReader.read(),
             others: StorageReader.otherVolumes(), swapUsedMiB: 0, swapTotalMiB: 0, measuredAt: Date())
    }

    // MARK: every sample

    func ingest(_ s: Snapshot) {
        // whole-disk rates
        if let now = DiskIOReader.read() {
            if let prev = lastCounters, lastNs > 0, s.timestampNs > lastNs,
               let r = DiskIOReader.rates(from: prev, to: now, seconds: Double(s.timestampNs - lastNs) / 1e9) {
                live.rate.set(DiskRate(read: r.read, write: r.write))
                live.busy.set(DiskBusy.between(prev, now, seconds: Double(s.timestampNs - lastNs) / 1e9))
                push(&readHist, r.read); push(&writeHist, r.write)
                live.readHist.set(readHist); live.writeHist.set(writeHist)
            }
            lastCounters = now; lastNs = s.timestampNs
        } else { if live.rate.value != nil { live.rate.set(nil) }; if live.busy.value != nil { live.busy.set(nil) } }

        // busiest apps (reads + writes)
        let top = DiskUsers.top(s.groups, limit: 5)
        live.top.set(top)
        let rows = top.map { DiskUser(id: $0.id, name: $0.name, bundlePath: $0.bundlePath, bytesPerSec: 0) }
        if rows != topRows { topRows = rows }

        // swap (ties to the Memory page)
        if s.memory.total > 0 {
            if swapUsedMiB != s.memory.swapUsedMiB { swapUsedMiB = s.memory.swapUsedMiB }
            if swapTotalMiB != s.memory.swapTotalMiB { swapTotalMiB = s.memory.swapTotalMiB }
        }

        if Date().timeIntervalSince(spaceAt) >= Self.spaceEvery { refreshSpace() }
    }

    private func push(_ h: inout [Double], _ v: Double) { h.append(v); if h.count > Self.histLen { h.removeFirst(h.count - Self.histLen) } }

    // MARK: space (cheap, background)

    func refreshSpace() {
        guard !spaceBusy else { return }
        spaceBusy = true; spaceAt = Date()
        Task.detached(priority: .utility) {
            let s = StorageReader.space()
            await MainActor.run { StorageModel.shared.applySpace(s) }
        }
    }

    private func applySpace(_ s: StorageSpace?) {
        spaceBusy = false
        guard let s else { return }
        if s != space { space = s }
        live.space.set(s)
        let v = StorageText.sidebar(s)
        if v != sidebarValue { sidebarValue = v }
    }

    // MARK: the page is open: heavier reads, cached

    func setPageVisible(_ on: Bool) {
        pageVisible = on
        if on { refreshSpace(); measureIfStale() }
    }

    /// Starts the on-demand reads unless a run is going or the last one is younger than 10 minutes.
    func measureIfStale(force: Bool = false) {
        guard !measuring else { return }
        if !force, Date().timeIntervalSince(heavyAt) < Self.cacheFor { return }
        measuring = true; heavyAt = Date()
        // keep the old numbers on screen while measuring again; a first run starts with empty "measuring" rows
        if items.isEmpty { items = StorageCatalog.targets().map { StorageItem(id: $0.id, title: $0.title, path: $0.path) } }
        let targets = StorageCatalog.targets()
        let dataDevice = StorageReader.dataDevice()
        Task.detached(priority: .utility) {
            let started = Date()
            // quick reads first: layout, snapshots, SSD, other volumes
            let layout = APFSLayout.read(dataDevice: dataDevice)
            let snaps = LocalSnapshots.read()
            let ssd = SSDHealthReader.read()
            let others = StorageReader.otherVolumes()
            await MainActor.run { StorageModel.shared.applyQuick(layout: layout, snapshots: snaps, ssd: ssd, others: others) }
            for t in targets {
                let left = StorageModel.totalCap - Date().timeIntervalSince(started)
                let m: FolderMeasure = left <= 1 ? .timedOut : FolderMeasurer.measure(t, timeout: min(StorageModel.perFolderCap, left))
                await MainActor.run { StorageModel.shared.applyItem(id: t.id, m) }
            }
            await MainActor.run { StorageModel.shared.finishMeasuring() }
        }
    }

    private func applyQuick(layout: APFSLayout?, snapshots: LocalSnapshots?, ssd: SSDHealth?, others: [StorageVolumeInfo]) {
        if layout != self.layout { self.layout = layout }
        if snapshots != self.snapshots { self.snapshots = snapshots }
        if ssd != self.ssd { self.ssd = ssd }
        if !ssdChecked { ssdChecked = true }
        if others != self.others { self.others = others }
    }

    private func applyItem(id: String, _ m: FolderMeasure) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].measure != m else { return }
        items[i].measure = m
    }

    private func finishMeasuring() {
        measuring = false; measuredAt = Date()
    }

    // MARK: derived (pure; tested through StorageSegments)

    var segments: [StorageSegment] { space.map { StorageSegments.make(space: $0, layout: layout, items: items) } ?? [] }

    /// Items to list: measured ones biggest first, then the ones still measuring; folders that do not exist here are left out.
    var listedItems: [StorageItem] {
        let present = items.filter { $0.measure != .missing }
        let sized = present.filter { $0.bytes != nil }.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
        let rest = present.filter { $0.bytes == nil && $0.measure != .denied }
        return sized + rest
    }

    func reveal(_ item: StorageItem) {
        let url = URL(fileURLWithPath: item.path)
        if FileManager.default.fileExists(atPath: item.path) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}
