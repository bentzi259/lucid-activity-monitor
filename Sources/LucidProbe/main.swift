import Foundation
import LucidHelperKit
import LucidShared
import LucidCore
import LucidInsight

// The knowledge base is embedded in the binary. `LucidProbe --kb-check [path]` prints the entry
// count and a lookup, so a scratch .app build can show the KB loads without any resource folder.
if CommandLine.arguments.contains("--kb-check") {
    let args = CommandLine.arguments.filter { !$0.hasPrefix("--") }.dropFirst()
    let path = args.first ?? "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer"
    print("KB entries: \(KB.entryCount) (load errors: \(KB.index.loadErrors.count))")
    let e = KB.index.entry(path: path, name: (path as NSString).lastPathComponent)
    print("lookup \(path)\n  -> \(e?.id ?? "no entry"): \(e?.oneLiner ?? "")")
    exit(KB.entryCount > 0 && KB.index.loadErrors.isEmpty ? 0 : 1)
}

// This binary has another code identifier, so the helper must refuse it.
// Usage: LucidProbe [ping|sample]   (default: both)
// Exit status: 0 = the helper REFUSED (or did not answer), 1 = data was received. This is the reverse of the usual
// convention on purpose: the probe is a negative test of the client check, and exit 0 is the pass.
let mode = CommandLine.arguments.dropFirst().first ?? "both"
let client = HelperClient(timeout: 5)
var refused = true
if mode == "ping" || mode == "both" {
    do { print("ping: \(try await client.ping())"); refused = false }
    catch { print("ping: REFUSED/FAILED -> \(error)") }
}
if mode == "sample" || mode == "both" {
    do { let s = try await client.sampleAll(); print("sample: GOT DATA, \(s.samples.count) samples uid=\(s.helperUID)"); refused = false }
    catch { print("sample: REFUSED/FAILED -> \(error)") }
}
print(refused ? "RESULT: no data received (client refused or helper unreachable)" : "RESULT: DATA RECEIVED (client was NOT refused)")
exit(refused ? 0 : 1)
