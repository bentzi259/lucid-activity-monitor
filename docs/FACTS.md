# Facts layer

Code: `Sources/LucidInsight/Facts.swift` (`FactsProvider`, an actor). Tests: `Tests/LucidInsightTests/FactsTests.swift`.
Local only: no network, no AI, no shell per call.

## Where each fact comes from

| Fact | Source | Cost |
|---|---|---|
| bundle id / name / version | walk up the path to the innermost `.app .xpc .appex .framework .bundle .plugin .kext .dext .systemextension`, read its Info.plist with `Bundle(url:)` (name = CFBundleDisplayName, else CFBundleName, else folder name) | cached per path |
| signer | `SecStaticCodeCreateWithPath` + `SecCodeCopySigningInformation(kSecCSSigningInformation)`. Platform identifier != 0, or leaf cert "Software Signing" -> `.apple`; leaf "Apple Mac OS Application Signing" or "3rd Party Mac Developer Application" -> `.appStore`; flag `adhoc` or no certificates -> `.adHoc`; otherwise `.developerID(team, name)` with the name from the leaf certificate's common name ("Developer ID Application: Docker Inc (9BNSXJN65R)" -> "Docker Inc"; "Apple Development: ..." certs also land here); no identifier -> `.unsigned` (an unsigned file answers success with only a `main-executable` key; `errSecCSUnsigned` is not returned); path unreadable -> `.unknown`. No validity check (that would cost far more). | cached per path |
| launchd job | index built once from `/System/Library/LaunchDaemons`, `/System/Library/LaunchAgents`, `/Library/LaunchDaemons`, `/Library/LaunchAgents`, `~/Library/LaunchAgents`: `Program` and `ProgramArguments[0]` (also their symlink-resolved form, because `proc_pidpath` returns the resolved path: WindowServer's plist names `.../SkyLight.framework/Resources/WindowServer`, the process runs from `.../Versions/A/Resources/`), `BundleProgram` by path suffix. Domain: system daemon / system agent / third-party daemon / third-party agent / user agent. | index ~50-80 ms once (`prewarm()`); lookup O(1) |
| man page | file existence check in the MANPATH dirs (env `MANPATH`, then the dirs `manpath` prints), `man8/<name>.8` then `man1/<name>.1` (`.gz` too). No `man -w` process. | cached per name |
| parent chain | snapshot: ppid links up to launchd, max 16 | no system call |
| responsible app | snapshot: the group name when it is an app group and differs from the process name; else the responsible pid's group / name | no system call |
| cwd, listening ports | straight from the ProcessRecord (engine fills them) | none |
| arguments | `KERN_PROCARGS2`, only when `process.uid == getuid()` | one sysctl pair |
| summary | built from the above, e.g. "Apple system daemon · launchd job com.apple.WindowServer", "Developer ID app helper · Docker Inc" | none |

Caveat: the man page is matched by file name, so a command with the same name as an unrelated page could
give a wrong page (false-positive risk not audited).

## Cost and coverage

Measured by the test `factsCoverageAndLatency` on one 18-core Mac, macOS 26, debug build.

- **Latency.** A cold `facts(for:)` (first call for an executable path, launchd index already built) took about 0.5 to 6 ms (mean about 3 ms). A warm call took under 1 ms. The test fails above 300 ms.
- **Index build.** The launchd index (about 900 program paths) is built once, in roughly 80 ms. With it included, the very first selection still takes about 90 ms.
- **Code signature.** `SecCodeCopySigningInformation` without a validity check cost about 1 to 5 ms per executable.
- **Warm path.** Dominated by the snapshot walk that builds the parent chain (0.3 to 0.7 ms for about 750 processes).
- **Coverage.** Over all running processes, 99.7% had at least one fact beyond the path (signer, launchd job, man page, bundle or responsible app). The exceptions were `kernel_task` (no executable) and processes whose path is unreadable. The test fails below 95%. Counting only man page, launchd job and bundle, coverage is about 96% of executables.

Not measured: facts for processes of other users whose path cannot be read (they count as no-fact), and a release build.
