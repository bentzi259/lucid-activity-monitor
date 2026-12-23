import Testing
import Foundation
import LucidCore
import LucidInsight

// Numbers below are from the dev Mac (Mac17,7, 2 TB Apple SSD), read 2026-12-17.
private let TB2: UInt64 = 1_995_165_736_960
private let free: UInt64 = 1_496_363_565_056
private let important: UInt64 = 1_547_287_423_167
private let space = StorageSpace(total: TB2, free: free, freeWithPurgeable: important)

private func layout(data: UInt64 = 441_817_628_672) -> APFSLayout {
    APFSLayout(container: "disk3", capacity: TB2, free: free, volumes: [
        .init(name: "Macintosh HD", roles: ["System"], inUse: 20_529_508_352), .init(name: "Preboot", roles: ["Preboot"], inUse: 19_891_757_056),
        .init(name: "Recovery", roles: ["Recovery"], inUse: 4_050_116_608), .init(name: "Data", roles: ["Data"], inUse: data),
        .init(name: "VM", roles: ["VM"], inUse: 10_737_446_912)])
}

private func item(_ id: String, _ gb: Double, partial: Bool = false) -> StorageItem {
    StorageItem(id: id, title: id, path: "/x/\(id)", measure: .size(UInt64(gb * 1e9), partial: partial))
}

// MARK: sizes in Finder's units

@Test func sizesUseDecimalSteps() {
    #expect(StorageText.size(1_496_363_565_056) == "1.50 TB")
    #expect(StorageText.size(412_000_000_000) == "412 GB")
    #expect(StorageText.size(51_500_000_000) == "51.5 GB")
    #expect(StorageText.size(63_487_076 * 1024) == "65.0 GB")
    #expect(StorageText.size(2_600_000) == "3 MB")
    #expect(StorageText.size(900) == "900 B")
    #expect(StorageText.bigNumber(412_000_000_000).value == "412")
    #expect(StorageText.bigNumber(412_000_000_000).unit == "GB")
    #expect(StorageText.sidebar(space) == "1.50 TB")
    #expect(StorageText.sidebar(nil) == "\u{2014}")
}

@Test func purgeableIsWhatImportantUsageAddsToFree() {
    #expect(space.purgeable == important - free)
    #expect(StorageText.size(space.purgeable) == "50.9 GB")
    #expect(StorageText.purgeableLine(space) == "macOS can free about 50.9 GB on its own if it needs room")
    // nothing to say when it is small, and never negative when the API returns less than free
    #expect(StorageText.purgeableLine(StorageSpace(total: 100, free: 50, freeWithPurgeable: 50)) == nil)
    #expect(StorageSpace(total: 100, free: 50, freeWithPurgeable: 40).purgeable == 0)
    #expect(space.used == TB2 - free)
}

@Test func fullnessWords() {
    func s(_ freeGB: Double, of totalGB: Double) -> StorageSpace { StorageSpace(total: UInt64(totalGB * 1e9), free: UInt64(freeGB * 1e9), freeWithPurgeable: UInt64(freeGB * 1e9)) }
    #expect(StorageStatus.level(space) == .good)
    #expect(StorageStatus.level(s(100, of: 1000)) == .good)        // exactly 10%
    #expect(StorageStatus.level(s(90, of: 1000)) == .caution)
    #expect(StorageStatus.level(s(25, of: 500)) == .caution)       // 5% and < 30 GB: caution (not low yet at >= 10 GB and >= 5%)
    #expect(StorageStatus.level(s(8, of: 500)) == .low)
    #expect(StorageStatus.level(s(20, of: 1000)) == .low)          // 2%
    #expect(StorageStatus.words(.good) == "Plenty of room")
    #expect(StorageStatus.words(.caution) == "Getting low")
    #expect(StorageStatus.words(.low) == "Almost full")
}

// MARK: the bar adds up

@Test func segmentsAlwaysAddUpToTheContainer() {
    let cases: [(StorageSpace, APFSLayout?, [StorageItem])] = [
        (space, layout(), []),
        (space, layout(), [item("docker", 65), item("caches", 12.5), item("downloads", 18.7), item("apps", 19.7), item("npm", 2.8)]),
        (space, nil, [item("docker", 65)]),
        // measured folders bigger than the Data volume (cannot happen on a real disk, must not break the sum)
        (space, layout(), [item("docker", 900), item("apps", 900)]),
        // purgeable larger than what is left after the measured folders: the purgeable part gives way
        (space, layout(), [item("docker", 430)]),
        // container free larger than total minus everything (rounding between diskutil and statfs)
        (StorageSpace(total: 1000, free: 990, freeWithPurgeable: 995), layout(), []),
    ]
    for (sp, lay, items) in cases {
        let segs = StorageSegments.make(space: sp, layout: lay, items: items)
        #expect(segs.reduce(UInt64(0)) { $0 + $1.bytes } == sp.total, "segments of \(items.map(\.id))")
        #expect(segs.first { $0.kind == .free }?.bytes == min(sp.free, sp.total))
    }
}

@Test func segmentsNeverCountMacOSOrMeasuredFoldersTwice() {
    let segs = StorageSegments.make(space: space, layout: layout(), items: [item("docker", 65), item("caches", 12.5), item("npm", 2.5)])
    func b(_ k: SegmentKind) -> UInt64 { segs.first { $0.kind == k }?.bytes ?? 0 }
    #expect(b(.system) == 20_529_508_352 + 19_891_757_056 + 4_050_116_608 + 10_737_446_912)
    #expect(b(.docker) == 65_000_000_000)
    #expect(b(.caches) == 15_000_000_000)                       // caches and npm share one part of the bar
    #expect(b(.purgeable) == space.purgeable)
    // the rest is the Data volume's share of the container minus what was measured and what is purgeable
    #expect(b(.files) == (TB2 - free) - b(.system) - 65_000_000_000 - 15_000_000_000 - space.purgeable)
}

@Test func unmeasuredFoldersAreNotInventedAndTrashDeniedStaysOut() {
    var denied = item("trash", 0); denied.measure = .denied
    let segs = StorageSegments.make(space: space, layout: layout(), items: [denied, StorageItem(id: "docker", title: "d", path: "/d")])
    #expect(segs.first { $0.kind == .docker }?.bytes == 0)
    #expect(segs.first { $0.kind == .clutter }?.bytes == 0)
    #expect(segs.reduce(UInt64(0)) { $0 + $1.bytes } == TB2)
}

// MARK: parsing

@Test func apfsLayoutPicksTheContainerOfTheDataVolume() throws {
    func vol(_ name: String, _ role: String, _ dev: String, _ used: Int) -> [String: Any] { ["Name": name, "Roles": [role], "DeviceIdentifier": dev, "CapacityInUse": used] }
    let plist: [String: Any] = ["Containers": [
        ["ContainerReference": "disk1", "CapacityCeiling": 576_716_800, "CapacityFree": 556_707_840, "Volumes": [vol("iSCPreboot", "Preboot", "disk1s1", 6_135_808)]],
        ["ContainerReference": "disk3", "CapacityCeiling": 1_995_165_736_960, "CapacityFree": 1_496_500_588_544,
         "Volumes": [vol("Macintosh HD", "System", "disk3s1", 20_529_508_352), vol("Data", "Data", "disk3s5", 441_817_628_672), vol("VM", "VM", "disk3s6", 10_737_446_912)]],
        ["ContainerReference": "disk9", "CapacityCeiling": 500_000_000_000, "CapacityFree": 100,
         "Volumes": [vol("Other Data", "Data", "disk9s1", 400_000_000_000)]],
    ]]
    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    let l = try #require(APFSLayout.parse(plist: data, dataDevice: "disk3s5"))
    #expect(l.container == "disk3")
    #expect(l.dataInUse == 441_817_628_672)
    #expect(l.vmInUse == 10_737_446_912)
    #expect(l.systemInUse == 20_529_508_352)
    #expect(l.capacity == 1_995_165_736_960)
    // an unknown device finds nothing instead of the wrong disk; no device given: the first container with a Data volume
    #expect(APFSLayout.parse(plist: data, dataDevice: "disk77s1") == nil)
    #expect(APFSLayout.parse(plist: data)?.container == "disk3")
    #expect(APFSLayout.parse(plist: Data("not a plist".utf8)) == nil)
}

@Test func duOutputBecomesSizeOrReason() {
    #expect(FolderMeasurer.parse(stdout: "18226496\t/Users/x/Downloads\n", stderr: "", path: "/x") == .size(18_226_496 * 1024, partial: false))
    // some sub-folders refused: a size, flagged "at least"
    #expect(FolderMeasurer.parse(stdout: "12186252\t/c\n", stderr: "du: /c/a: Operation not permitted\n", path: "/c") == .size(12_186_252 * 1024, partial: true))
    // the folder itself refused: nothing printed
    #expect(FolderMeasurer.parse(stdout: "", stderr: "du: /Users/x/.Trash: Operation not permitted\n", path: "/t") == .denied)
    #expect(FolderMeasurer.parse(stdout: "", stderr: "du: /nope: No such file or directory\n", path: "/n") == .missing)
    #expect(FolderMeasurer.parse(stdout: "0\t/empty\n", stderr: "", path: "/e") == .size(0, partial: false))
}

@Test func localSnapshotsAreCountedByKind() {
    let text = """
    Snapshots for volume group containing disk /:
    com.apple.os.update-DEDECEC55622993FB7EF1CB6A97E976433E7F84ECCE5514C9C380AF59534732D
    com.apple.os.update-F8AC437B8DF9DF4FE4BBF7C40E87F757F9E2108B1A15AA3FEE9794BED6A5F0E
    com.apple.os.update-MSUPrepareUpdate
    com.apple.TimeMachine.2026-12-17-120000.local
    """
    let s = LocalSnapshots.parse(text)
    #expect(s == LocalSnapshots(timeMachine: 1, system: 3, other: 0))
    #expect(StorageText.snapshots(s) == "Local snapshots: 3 for macOS updates, 1 Time Machine")
    #expect(LocalSnapshots.parse("Snapshots for volume group containing disk /:\n").total == 0)
}

@Test func ssdLogIsDecodedAtTheNVMeOffsets() throws {
    var log = [UInt8](repeating: 0, count: 512)
    func put(_ at: Int, _ v: UInt64) { for i in 0..<8 { log[at + i] = UInt8((v >> (8 * UInt64(i))) & 0xFF) } }
    log[1] = UInt8(322 & 0xFF); log[2] = UInt8(322 >> 8)       // 322 K
    log[3] = 100; log[4] = 99; log[5] = 0
    put(32, 61_943_576); put(48, 38_593_405); put(128, 513); put(144, 7); put(160, 0)
    let h = try #require(SSDHealth.parse(log: log, model: "APPLE SSD AP2048Z"))
    #expect(h.temperatureC == 49)
    #expect(h.availableSpare == 100 && h.spareThreshold == 99 && h.percentUsed == 0)
    #expect(h.bytesWritten == 38_593_405 * 512_000)
    #expect(StorageText.size(h.bytesWritten) == "19.76 TB")
    #expect(h.bytesRead == 61_943_576 * 512_000)
    #expect(h.powerOnHours == 513 && h.unsafeShutdowns == 7 && h.mediaErrors == 0)
    #expect(StorageText.wear(h) == "0% of its rated life used")
    var worn = h; worn.percentUsed = 12
    #expect(StorageText.wear(worn) == "12% of its rated life used")
    #expect(SSDHealth.parse(log: [1, 2, 3], model: "x") == nil)
}

@Test func diskRatesComeFromCounterDeltas() throws {
    let a = DiskIOCounters(read: 1_000_000, written: 500_000)
    let b = DiskIOCounters(read: 5_000_000, written: 900_000)
    let r = try #require(DiskIOReader.rates(from: a, to: b, seconds: 2))
    #expect(r.read == 2_000_000 && r.write == 200_000)
    // a reboot resets the counters: no negative rate, and no rate without elapsed time
    #expect(DiskIOReader.rates(from: b, to: a, seconds: 2) == nil)
    #expect(DiskIOReader.rates(from: a, to: b, seconds: 0) == nil)
}

// MARK: advice

@Test func adviceNamesTheActionAndStaysQuietWhenSmall() {
    #expect(StorageAdvice.line(id: "docker", bytes: 65_000_000_000)?.contains("docker system prune") == true)
    #expect(StorageAdvice.line(id: "docker", bytes: 65_000_000_000)?.contains("sparse") == true)
    #expect(StorageAdvice.line(id: "docker", bytes: 500_000_000) == nil)
    #expect(StorageAdvice.line(id: "derived", bytes: 12_000_000_000) == "Xcode's build files. Safe to delete: Xcode rebuilds them the next time you build.")
    #expect(StorageAdvice.line(id: "derived", bytes: 100_000_000) == nil)
    #expect(StorageAdvice.line(id: "trash", bytes: 3_000_000_000)?.contains("Empty the Trash") == true)
    #expect(StorageAdvice.line(id: "npm", bytes: 2_740_832 * 1024)?.contains("npm cache clean --force") == true)
    #expect(StorageAdvice.line(id: "caches", bytes: 1_000_000_000) == nil)
    #expect(StorageAdvice.line(id: "apps", bytes: 19_000_000_000) == nil)      // informational only
    // advice is advice: nothing in it tells the app to delete
    for id in ["docker", "derived", "simulators", "archives", "devicesupport", "trash", "downloads", "iosbackups", "caches", "npm", "mail"] {
        let t = StorageAdvice.line(id: id, bytes: 50_000_000_000) ?? ""
        #expect(!t.isEmpty, "advice for \(id)")
    }
}

@Test func reasonsForMissingNumbers() {
    #expect(StorageAdvice.why(nil) == "measuring\u{2026}")
    #expect(StorageAdvice.why(.denied).contains("Full Disk Access"))
    #expect(StorageAdvice.why(.timedOut) == "too big to measure quickly")
    #expect(StorageAdvice.why(.missing) == "not on this Mac")
    var t = item("trash", 0); t.measure = .denied
    var m = item("mail", 0); m.measure = .denied
    #expect(StorageAdvice.unreadable([t, m, item("caches", 1)]).map(\.id) == ["trash", "mail"])
    #expect(StorageAdvice.atLeast(item("caches", 12, partial: true)))
    #expect(!StorageAdvice.atLeast(item("caches", 12)))
}

@Test func catalogCoversTheKnownFoldersOnly() {
    let t = StorageCatalog.targets(home: "/Users/someone")
    #expect(t.first { $0.id == "docker" }?.path == "/Users/someone/Library/Containers/com.docker.docker/Data/vms")
    #expect(t.first { $0.id == "caches" }?.path == "/Users/someone/Library/Caches")
    #expect(t.first { $0.id == "apps" }?.path == "/Applications")
    #expect(Set(t.map(\.id)).count == t.count)
    // every folder is either one the bar groups or the Trash/Mail/etc. listed on their own
    for x in t where !["mail"].contains(x.id) { #expect(StorageSegments.kind(ofItem: x.id) != nil, "\(x.id) has a colour") }
}

// MARK: busiest apps

@Test func busiestAppsAreRankedAboveTheFloor() {
    func g(_ id: String, _ v: Double?) -> GroupRecord { Syn.group(id, id.capitalized, disk: v) }
    let top = DiskUsers.top([g("a", 2e6), g("b", 9e6), g("c", 5e4), g("d", nil), g("e", 2e6), g("f", 1e5)], limit: 3)
    #expect(top.map(\.id) == ["b", "a", "e"])               // ties by name; below 100 KB/s and unknown are left out
    #expect(DiskUsers.top([g("c", 5e4)], limit: 3).isEmpty)
}

// MARK: the real readers, on whatever Mac runs the tests

@Test func readersWorkOnThisMac() throws {
    let s = try #require(StorageReader.space())
    #expect(s.total > 0 && s.free <= s.total && s.freeWithPurgeable >= s.free)
    // monotonic counters of the internal SSD
    let a = try #require(DiskIOReader.read())
    let b = try #require(DiskIOReader.read())
    #expect(b.read >= a.read && b.written >= a.written)
    #expect(DiskIOReader.rates(from: a, to: b, seconds: 1) != nil)
    // the APFS layout: its pieces never exceed the container
    if let l = APFSLayout.read(dataDevice: StorageReader.dataDevice()) {
        #expect(l.inUse <= l.capacity)
        #expect(l.dataInUse > 0)
    }
    if let h = SSDHealthReader.read() { #expect(h.percentUsed <= 255 && h.temperatureC > 0 && h.temperatureC < 120) }
}

@Test func folderMeasurerUsesBlocksAndHonoursItsTimeLimit() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lucid-storage-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try Data(count: 3_000_000).write(to: dir.appendingPathComponent("a.bin"))
    let r = FolderMeasurer.measure(FolderTarget(id: "t", title: "t", path: dir.path), timeout: 10)
    guard case .size(let b, let partial) = r else { Issue.record("no size: \(r)"); return }
    #expect(b >= 3_000_000 && b < 3_100_000 && !partial)
    #expect(FolderMeasurer.measure(FolderTarget(id: "t", title: "t", path: dir.path + "/nope"), timeout: 10) == .missing)
    // a sparse file counts what it really holds, not its apparent size (Docker.raw is 2 TB apparent)
    let sparse = dir.appendingPathComponent("sparse.raw")
    FileManager.default.createFile(atPath: sparse.path, contents: nil)
    let fh = try FileHandle(forWritingTo: sparse); try fh.truncate(atOffset: 5_000_000_000); try fh.close()
    if case .size(let sb, _) = FolderMeasurer.measure(FolderTarget(id: "s", title: "s", path: sparse.path), timeout: 10) { #expect(sb < 100_000_000) } else { Issue.record("sparse not measured") }
    // the time limit kills a run that is not done
    #expect(FolderMeasurer.measure(FolderTarget(id: "big", title: "big", path: "/System/Volumes/Data"), timeout: 0.05) == .timedOut)
}

/// The 2 s reader (disk counters plus the busiest-apps sort) must cost far less than 0.2% of a core: 0.2% of 2 s is 4 ms.
@Test func twoSecondReaderCostsUnderAMillisecond() throws {
    let groups = (0..<150).map { Syn.group("g\($0)", "App\($0)", disk: Double($0 * 1000)) }
    let n = 500
    let t0 = DispatchTime.now().uptimeNanoseconds
    for _ in 0..<n { _ = DiskIOReader.read(); _ = DiskUsers.top(groups, limit: 5) }
    let perCallMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6 / Double(n)
    print("STORAGE 2s-reader ms per sample:", perCallMs, "= % of a core at 2 s cadence:", perCallMs / 2000 * 100)
    #expect(perCallMs < 1.0)
}

@Suite("Storage in the Overview pictures")
struct StoragePictureTests {
    @Test func mapsFreeTotalAndRates() {
        let p = StoragePicture(space: space, read: 2_202_009, write: 409_600)
        #expect(p != nil)
        #expect(p?.freeText == "1.50 TB free")
        #expect(p?.totalText == "2.00 TB")
        #expect(p?.rateText == "R 2.2 MB/s  W 410 KB/s")
        #expect(p?.line == "Storage 1.50 TB free of 2.00 TB")
        #expect(abs((p?.usedFraction ?? 0) - 0.25) < 0.001)
        #expect(p?.usedPercent == 25)
    }
    @Test func unreadValuesAreLeftOut() {
        #expect(StoragePicture(space: nil, read: 1, write: 1) == nil)
        #expect(StoragePicture(space: StorageSpace(total: 0, free: 0, freeWithPurgeable: 0), read: nil, write: nil) == nil)
        #expect(StoragePicture(space: space, read: nil, write: nil)?.rateText == nil)
        #expect(StoragePicture(total: 100, free: 150).usedFraction == 0)
        #expect(StoragePicture(total: 100, free: 0).usedFraction == 1)
    }
}

@Test func diskBusyMathAndWords() throws {
    let a = DiskIOCounters(read: 0, written: 0, readNs: 1_000, writeNs: 2_000, readOps: 10, writeOps: 10)
    // 0.5 s of read time + 0.3 s of write time in 2 s = 40 %; 0.8 s over 40 commands = 20 ms each
    let b = DiskIOCounters(read: 0, written: 0, readNs: 1_000 + 500_000_000, writeNs: 2_000 + 300_000_000, readOps: 30, writeOps: 30)
    let x = try #require(DiskBusy.between(a, b, seconds: 2))
    #expect(abs(x.percent - 40) < 0.001); #expect(abs(try #require(x.latencyMs) - 20) < 0.001)
    #expect(x.word == "busy")
    // overlapping commands add up past the interval: capped
    let c = DiskIOCounters(read: 0, written: 0, readNs: 5_000_000_000, writeNs: 2_000, readOps: 11, writeOps: 10)
    #expect(try #require(DiskBusy.between(a, c, seconds: 1)).percent == 100)
    // idle: no commands, no latency
    let i = try #require(DiskBusy.between(a, a, seconds: 2)); #expect(i.percent == 0 && i.latencyMs == nil && i.word == "calm")
    // counters went back / no time passed
    #expect(DiskBusy.between(b, a, seconds: 2) == nil); #expect(DiskBusy.between(a, b, seconds: 0) == nil)
    #expect(DiskBusy.word(39.9) == "calm"); #expect(DiskBusy.word(40) == "busy"); #expect(DiskBusy.word(80) == "busy"); #expect(DiskBusy.word(80.1) == "saturated")
    #expect(DiskBusy.rgb(10).g > DiskBusy.rgb(10).r); #expect(DiskBusy.rgb(60).r == 1.0 && DiskBusy.rgb(95).g < 0.4)
}

@Test func storagePictureDiskPerfWords() {
    var p = StoragePicture(total: 1000, free: 400, read: 1_153_434, write: 221_184)
    #expect(p.arrowText == "\u{2193} 1.2 MB/s  \u{2191} 221 KB/s")
    #expect(p.busyText == nil && p.busyWord == nil)
    p.busy = 62.4; p.latencyMs = 0.42
    #expect(p.busyText == "busy 62% \u{00B7} 0.4 ms"); #expect(p.busyWord == "busy")
    p.busy = 93; p.latencyMs = nil
    #expect(p.busyText == "saturated 93%")
    p.read = nil; p.write = nil; #expect(p.arrowText == nil)
}
