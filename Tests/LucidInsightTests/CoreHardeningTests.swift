import Testing
import Foundation
@testable import LucidCore
import LucidInsight

@Test func smcKeyDataIsEightyBytesLikeTheKernelStruct() {
    #expect(MemoryLayout<SMCReader.KeyData>.stride == 80)
}

@Test func batteryHealthFromSystemProfilerJSON() {
    let json = #"{"SPPowerDataType":[{"_name":"spbattery_information","spbattery_information":{"sppower_battery_health_info":{"sppower_battery_cycle_count":177,"sppower_battery_health":"Good","sppower_battery_health_maximum_capacity":"93%"}}}]}"#
    #expect(BatteryHealthReader.parseJSON(json) == 93)
    #expect(BatteryHealthReader.parseJSON("{}") == nil)
    #expect(BatteryHealthReader.parseJSON("not json") == nil)
    #expect(BatteryHealthReader.parseJSON(#"{"SPPowerDataType":[{"spbattery_information":{"sppower_battery_health_info":{"sppower_battery_health_maximum_capacity":"0%"}}}]}"#) == nil)
}

@Test func dockerByteTextNeverTraps() {
    #expect(DockerStats.parseBytes("155.9MiB / 7.668GiB") == UInt64(155.9 * 1_048_576))
    #expect(DockerStats.parseBytes("99999999999999999999999999TiB") == nil, "too big for UInt64")
    #expect(DockerStats.parseBytes("1e5MB") == nil)
}

@Test func vsCodeNameWithoutAnOpeningBracketDoesNotCrash() {
    // "gpu-process]" ends in "]" but has no "[": used to crash on a force-unwrapped lastIndex(of: "[").
    #expect(VSCodeStatus.role("gpu-process]")?.0 == "graphics")
    #expect(VSCodeStatus.role("gpu-process[2]")?.0 == "graphics [2]")
}

@Test func sysctlTextKeysAreNotReadAsNumbers() {
    let build = MachineInfo.sysctl("kern.osversion", profile: nil)       // "25F71": text, not a little-endian number
    #expect(build != nil && Int(build!) == nil && build!.count >= 4)
    #expect(MachineInfo.sysctl("hw.ncpu", profile: nil).flatMap { Int($0) } ?? 0 > 0)
    #expect(MachineInfo.sysctl("kern.osrelease", asText: true).map { $0.contains(".") } == true)
}

@Test func subprocessReturnsOutputOnlyOnSuccess() {
    #expect(Subprocess.run("/bin/echo", ["hi"], timeout: 5) == "hi\n")
    #expect(Subprocess.run("/usr/bin/false", [], timeout: 5) == nil)
    #expect(Subprocess.run("/bin/sleep", ["5"], timeout: 0.3) == nil)
    #expect(Subprocess.run("/nonexistent/tool", [], timeout: 1) == nil)
}

@Test func argumentsOfThisProcess() throws {
    let args = try #require(ProcessArguments.read(pid: getpid()))
    #expect(!args.isEmpty)
}
