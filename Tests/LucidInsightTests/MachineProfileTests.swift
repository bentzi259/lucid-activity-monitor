import Testing
import Foundation
@testable import LucidCore

// Fixture replay of the LUCID_MACHINE profiles: the capability and sensor sources answer like each Mac, and every nil path is sane.
// The sources take the profile as a parameter (default: the environment's), so no test touches the process environment.

@Test(arguments: MachineProfile.all)
func profileSysctlsAreSelfConsistent(p: MachineProfile) {
    #expect(MachineProfile.named(p.name) == p)
    #expect(MachineInfo.sysctl("hw.model", profile: p) == p.modelIdentifier)
    #expect(MachineInfo.sysctl("machdep.cpu.brand_string", profile: p) == p.chip)
    #expect(MachineInfo.sysctl("hw.ncpu", profile: p) == String(p.totalCores))
    if p.levels.isEmpty {
        #expect(MachineInfo.sysctl("hw.nperflevels", profile: p) == nil)       // the "Cores" fallback path
        #expect(MachineInfo.sysctl("hw.perflevel0.physicalcpu", profile: p) == nil)  // never the real Mac's value
    } else {
        #expect(MachineInfo.sysctl("hw.nperflevels", profile: p) == String(p.levels.count))
        let sum = (0..<p.levels.count).compactMap { MachineInfo.sysctl("hw.perflevel\($0).physicalcpu", profile: p).flatMap { Int($0) } }.reduce(0, +)
        #expect(sum == p.totalCores)
        #expect(MachineInfo.sysctl("hw.perflevel\(p.levels.count).physicalcpu", profile: p) == nil)
        for l in p.levels { #expect(l.cores % l.cpusPerL2 == 0 && l.l2Bytes > 0) }
    }
}

@Test func profileFacts() {
    #expect(MachineProfile.air.fanCount == 0 && MachineProfile.air.hasBattery && MachineProfile.air.totalCores == 8)
    #expect(MachineProfile.mini.fanCount == 1 && !MachineProfile.mini.hasBattery && MachineProfile.mini.totalCores == 8)
    #expect(MachineProfile.m1.levels.map(\.name) == ["Performance", "Efficiency"] && MachineProfile.m1.hasBattery)
    #expect(MachineProfile.studio.levels.map(\.cores) == [16, 8] && MachineProfile.studio.gpuCores == 76 && !MachineProfile.studio.hasBattery)
    let n = MachineProfile.nosensors
    #expect(!n.hasSMC && !n.hasDieTemperature && !n.hasEnergyModel && !n.hasBattery && n.fanCount == 0 && n.gpuCores == nil)
    #expect(MachineProfile.named("nope") == nil)
}

@Test(arguments: MachineProfile.all)
func sourcesAnswerLikeTheProfile(p: MachineProfile) {
    let realFans = FanReader(profile: nil)?.count ?? 0
    let realBattery = BatterySource(profile: nil) != nil
    #expect((FanReader(profile: p)?.count ?? 0) == min(realFans, p.fanCount))
    #expect((BatterySource(profile: p) != nil) == (realBattery && p.hasBattery))
    #expect((SMCReader(profile: p) != nil) == (p.hasSMC && SMCReader(profile: nil) != nil))
    if !p.hasSMC { #expect(FanReader(profile: p) == nil) }
    if !p.hasDieTemperature { #expect(HIDTempReader(profile: p) == nil) }
    if !p.hasEnergyModel { #expect(PowerReader(profile: p) == nil && GPUClockReader(profile: p) == nil) }
    #expect(GPUReader.cores(profile: p) == p.gpuCores)
}

@Test(arguments: MachineProfile.all)
func capabilitiesDumpMatchesTheProfile(p: MachineProfile) throws {
    let c = Capabilities.current(profile: p)
    #expect(c.profile == p.name && c.modelIdentifier == p.modelIdentifier && c.chip == p.chip)
    #expect(c.logicalCPUs == p.totalCores && c.perfLevels == p.levels && c.gpuCores == p.gpuCores)
    #expect(c.fanCount <= p.fanCount && c.fanCount >= 0)
    if !p.hasBattery { #expect(!c.batteryPresent && c.hiddenPages.contains("battery")) }
    if p.fanCount == 0 { #expect(c.hiddenPages.contains("fans")) }
    if !p.hasDieTemperature { #expect(c.hidTemperatureSensors.isEmpty && c.dieTemperatureSensors.isEmpty) }
    if !p.hasEnergyModel { #expect(c.ioReportEnergyChannels.isEmpty && c.powerChannelsUsed.isEmpty) }
    // the JSON round-trips (it is what --dump-capabilities prints)
    let back = try JSONDecoder().decode(Capabilities.self, from: Data(c.json().utf8))
    #expect(back == c)
}

@Test(arguments: MachineProfile.all)
func perCoreLoadsAreReshapedToTheProfile(p: MachineProfile) {
    #expect(p.reshape(loads: []) == [])
    let real = (0..<18).map { Double($0) / 18 }
    let r = p.reshape(loads: real)
    #expect(r.count == p.totalCores && r.allSatisfy { $0 >= 0 && $0 <= 1 })
}

@Test func realMacDumpIsSane() {
    let c = Capabilities.current(profile: nil)
    #expect(c.profile == nil && !(c.chip ?? "").isEmpty && c.logicalCPUs > 0)
}
