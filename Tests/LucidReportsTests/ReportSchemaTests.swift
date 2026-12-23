import Testing
import Foundation
@testable import LucidReports

/// repo root, from this file: Tests/LucidReportsTests/X.swift
let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

func schemaList(_ name: String, in src: String) -> [String] {
    // export const NAME = [ "a", "b", ... ] as const;   (may span lines)
    guard let r = src.range(of: "\(name) = \\[[^\\]]*\\]", options: .regularExpression) else { return [] }
    return src[r].components(separatedBy: "\"").enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
}

@Suite struct ReportSchemaTests {
    let fixtureURL = repoRoot.appendingPathComponent("relay/test/fixtures/report.valid.json")

    @Test func fixtureRoundTripsExactly() throws {
        let data = try Data(contentsOf: fixtureURL)
        let r = try JSONDecoder().decode(ProblemReport.self, from: data)
        let a = try JSONSerialization.jsonObject(with: data) as! NSDictionary
        let b = try JSONSerialization.jsonObject(with: r.body()) as! NSDictionary
        #expect(a == b)
        #expect(ReportValidator.problem(r, now: r.timestamp) == nil)
    }

    @Test func enumsAndKeysMatchRelaySource() throws {
        let src = try String(contentsOf: repoRoot.appendingPathComponent("relay/src/schema.ts"), encoding: .utf8)
        #expect(Set(schemaList("KINDS", in: src)) == Set(ProblemReport.Kind.allCases.map(\.rawValue)))
        #expect(Set(schemaList("CHIPS", in: src)) == Set(ProblemReport.Chip.allCases.map(\.rawValue)))
        #expect(Set(schemaList("SENSORS", in: src)) == Set(ProblemReport.Sensor.allCases.map(\.rawValue)))
        let keys = Set(schemaList("KEYS", in: src))
        #expect(keys.count == 16)
        let r = try JSONDecoder().decode(ProblemReport.self, from: Data(contentsOf: fixtureURL))
        let sent = Set((try JSONSerialization.jsonObject(with: r.body()) as! [String: Any]).keys)
        #expect(sent == keys)   // no field the relay does not know, none missing
        #expect(src.contains("MAX_BODY_BYTES = 8 * 1024"))
        #expect(ReportValidator.maxBodyBytes == 8 * 1024)
    }

    @Test func validatorRejectsWhatRelayRejects() throws {
        let good = try JSONDecoder().decode(ProblemReport.self, from: Data(contentsOf: fixtureURL))
        let now = good.timestamp
        func bad(_ f: (inout ProblemReport) -> Void) -> String? { var r = good; f(&r); return ReportValidator.problem(r, now: now) }
        #expect(bad { $0.appVersion = "1.0" } == "appVersion")
        #expect(bad { $0.macOS = "Sequoia" } == "macOS")
        #expect(bad { $0.model = "Someones-MacBook,1" } == "model")
        #expect(bad { $0.signature = "XYZ" } == "signature")
        #expect(bad { $0.installId = "not-a-uuid" } == "installId")
        #expect(bad { $0.kind = .sensorFailure } == "frames only for crash/hang")
        #expect(bad { $0.timestamp = now - 3 * 86_400 } == "timestamp out of range")
        #expect(bad { $0.missingSensors = [.fans, .fans] } == "missingSensors")
        #expect(bad { $0.frames = Array(repeating: good.frames[0], count: 33) } == "frames")
        #expect(bad { $0.frames = [.init(imageUUID: "/Users/someone/Lucid", offset: 1)] } == "frames")
    }

    @Test func frameEncodesAsPair() throws {
        let f = ProblemReport.Frame(imageUUID: "6F2C0A1B-7D3E-4C55-9B1A-2E8F4D6A3C70", offset: 5)
        #expect(String(decoding: try JSONEncoder().encode(f), as: UTF8.self) == "[\"6F2C0A1B-7D3E-4C55-9B1A-2E8F4D6A3C70\",5]")
    }
}
