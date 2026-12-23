import Testing
import Foundation
import os
import LucidCore
@testable import LucidInsight

private func input(path: String = "/Users/me/tools/foo", uid: UInt32 = 501, bundle: String? = nil, signer: String? = nil,
                    label: String? = nil, domain: String? = nil, pid: Int32 = 500, name: String = "foo",
                    mtime: Date? = Date(timeIntervalSince1970: 1_000)) -> AIInput {
    AIInput(name: name, bundleID: bundle, path: path, signer: signer, launchdLabel: label, launchdDomain: domain,
            user: "me", uid: uid, pid: pid, binaryMTime: mtime)
}
private func raw(_ safe: Bool, _ text: String = "Probably a helper.", cat: String = "app helper") -> AIRawGuess {
    AIRawGuess(explanation: text, category: cat, safeToQuit: safe)
}

// MARK: prompt

@Test func promptHasOnlyKnownLocalFacts() {
    var i = input(bundle: "com.acme.foo", signer: "Developer ID Acme", label: "com.acme.foo.agent", domain: "user agent")
    i.parentName = "launchd"; i.cpuCores = 0.5; i.footprintBytes = 200 * 1_048_576
    let p = AIPrompt.build(i)
    for s in ["Executable name: foo", "Bundle identifier: com.acme.foo", "Path: /Users/me/tools/foo", "Code signature: Developer ID Acme",
              "Started by: launchd", "launchd job: com.acme.foo.agent (user agent)", "Runs as user: me", "CPU 0.50 cores", "memory 200 MB"] {
        #expect(p.contains(s), "missing: \(s)")
    }
    #expect(!p.contains("Bundle identifier: nil"))
}

@Test func promptLeavesUnknownFactsOutAndMarksRoot() {
    let p = AIPrompt.build(input(uid: 0))
    #expect(!p.contains("Bundle identifier"))
    #expect(!p.contains("Code signature"))
    #expect(!p.contains("launchd job"))
    #expect(!p.contains("Right now"))
    #expect(p.contains("(root)"))
}

// MARK: safety clamp

@Test func rootAndSystemNeverSafeToQuit() {
    let cases: [AIInput] = [
        input(uid: 0), input(path: "/System/Library/CoreServices/foo"), input(path: "/usr/libexec/foo"),
        input(pid: 1, name: "launchd"), input(label: "com.apple.foo"), input(bundle: "com.apple.foo"),
        input(domain: "system daemon"), input(domain: "third-party daemon"), input(signer: "Apple"),
    ]
    for c in cases {
        let g = AISafety.clamp(raw(true), for: c)
        #expect(g.safeToQuit == false, "\(c)")
        #expect(g.clamped == true)
    }
}

@Test func ordinaryUserProcessKeepsTheModelsAnswer() {
    let c = input(path: "/Applications/Foo.app/Contents/MacOS/Foo", bundle: "com.acme.foo", signer: "Developer ID Acme", domain: "user agent")
    #expect(AISafety.clamp(raw(true), for: c).safeToQuit == true)
    #expect(AISafety.clamp(raw(false), for: c).safeToQuit == false)
    #expect(AISafety.clamp(raw(false), for: c).clamped == false)
}

@Test func explanationIsCappedAt220AndCategoryFallsBack() {
    let long = String(repeating: "word ", count: 100)
    let g = AISafety.clamp(raw(false, long, cat: "spaceship"), for: input())
    #expect(g.explanation.count <= 220)
    #expect(g.explanation.hasSuffix("\u{2026}"))
    #expect(g.category == .other)
    #expect(AISafety.clamp(raw(false, "a\nb"), for: input()).explanation == "a b")
}

// MARK: cache

@Test func cacheKeyUsesBundleIDElsePathAndMTime() {
    let a = AICacheKey.make(input(bundle: "com.acme.foo", mtime: Date(timeIntervalSince1970: 5)))
    #expect(a == "bid:com.acme.foo|5")
    #expect(AICacheKey.make(input(path: "/x/y", mtime: Date(timeIntervalSince1970: 5))) == "path:/x/y|5")
    // same bundle, other path: same key; new binary build: new key
    #expect(AICacheKey.make(input(path: "/a", bundle: "b", mtime: Date(timeIntervalSince1970: 5))) == AICacheKey.make(input(path: "/z", bundle: "b", mtime: Date(timeIntervalSince1970: 5))))
    #expect(AICacheKey.make(input(bundle: "b", mtime: Date(timeIntervalSince1970: 6))) != AICacheKey.make(input(bundle: "b", mtime: Date(timeIntervalSince1970: 5))))
}

@Test func cacheEvictsLeastRecentlyUsedAtCapacity() {
    var c = AICache(capacity: 3)
    let g = AIGuess(explanation: "x", category: .other, safeToQuit: false)
    let t = Date(timeIntervalSince1970: 100)
    c.put("a", g, now: t); c.put("b", g, now: t + 1); c.put("c", g, now: t + 2)
    _ = c.get("a", now: t + 3)             // a is now the newest
    c.put("d", g, now: t + 4)              // evicts b
    #expect(c.entries.count == 3)
    #expect(c.get("b") == nil)
    #expect(c.get("a") != nil && c.get("c") != nil && c.get("d") != nil)
}

@Test func cacheRoundTripsThroughJSONAndTrimsOnLoad() {
    var c = AICache(capacity: 10)
    let g = AIGuess(explanation: "hi", category: .developerTool, safeToQuit: true)
    for i in 0..<5 { c.put("k\(i)", g, now: Date(timeIntervalSince1970: Double(i))) }
    let d = c.encoded()!
    var back = AICache.decode(d, capacity: 10)
    #expect(back.get("k3") == g)
    #expect(AICache.decode(d, capacity: 2).entries.count == 2)
    #expect(AICache.decode(Data("garbage".utf8)).entries.isEmpty)
}

// MARK: availability -> UI

@Test func uiMapping() {
    let g = AIGuess(explanation: "x", category: .other, safeToQuit: false)
    // KB entry: nothing new, whatever the model state
    #expect(AIUI.state(hasKBEntry: true, availability: .available, cached: g, inFlight: true) == .hidden(tooltip: nil))
    #expect(AIUI.state(hasKBEntry: true, availability: .appleIntelligenceOff, cached: nil, inFlight: false) == .hidden(tooltip: nil))
    // unavailable: hidden, with the recorded reason
    for a in [AIAvailability.deviceNotEligible, .appleIntelligenceOff, .modelNotReady, .unknown] {
        #expect(AIUI.state(hasKBEntry: false, availability: a, cached: nil, inFlight: false) == .hidden(tooltip: a.reason))
        #expect(a.reason != nil)
    }
    #expect(AIAvailability.available.reason == nil)
    // available
    #expect(AIUI.state(hasKBEntry: false, availability: .available, cached: nil, inFlight: true) == .loading)
    #expect(AIUI.state(hasKBEntry: false, availability: .available, cached: nil, inFlight: false) == .hidden(tooltip: nil))
    #expect(AIUI.state(hasKBEntry: false, availability: .available, cached: g, inFlight: true) == .guess(g))
}

// MARK: explainer with a fake model

private final class FakeClient: AIModelClient, @unchecked Sendable {
    let availability: AIAvailability
    private let count = OSAllocatedUnfairLock(initialState: 0)
    var calls: Int { count.withLock { $0 } }
    let answer: AIRawGuess
    init(_ a: AIAvailability = .available, answer: AIRawGuess = raw(true)) { availability = a; self.answer = answer }
    func generate(instructions: String, prompt: String) async throws -> AIRawGuess {
        count.withLock { $0 += 1 }
        return answer
    }
}

@Test func explainerAsksOnceThenServesTheCacheAndClamps() async {
    let fake = FakeClient()
    let e = AIExplainer(client: fake, cacheFile: nil)
    let root = input(uid: 0)
    let r1 = await e.explain(root)
    let r2 = await e.explain(root)
    #expect(fake.calls == 1)
    #expect(r1?.fromCache == false && r2?.fromCache == true)
    #expect(r1?.guess.safeToQuit == false)
}

@Test func explainerDoesNotCallTheModelWhenUnavailable() async {
    let fake = FakeClient(.appleIntelligenceOff)
    let e = AIExplainer(client: fake, cacheFile: nil)
    #expect(await e.explain(input()) == nil)
    #expect(fake.calls == 0)
}

@Test func explainerPersistsToFile() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("lucid-ai-\(UUID().uuidString)/ai-cache.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let fake = FakeClient()
    _ = await AIExplainer(client: fake, cacheFile: url).explain(input())
    let second = AIExplainer(client: fake, cacheFile: url)
    #expect(await second.cached(input()) != nil)
    #expect(fake.calls == 1)
}
