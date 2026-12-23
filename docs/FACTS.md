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

Caveat (from research 03): the man page is matched by file name, so a command with the same name as an unrelated page could
give a wrong page (false-positive risk not audited).

## Example measurements (one 18-core Mac, macOS 26, debug build, test `factsCoverageAndLatency`)

Cold = first `facts(for:)` for that executable path in a fresh `FactsProvider` with the launchd index already built.
Warm = the same call again.

| Process | cold ms | warm ms |
|---|---|---|
| WindowServer | 2.25 | 0.313 |
| kernel_task | 0.52 | 0.525 |
| com.apple.Virtualization.VirtualMachine (Docker VM) | 3.72 | 0.412 |
| node | 5.86 | 0.656 |
| Code Helper (Plugin) | 5.06 | 0.410 |
| Code Helper (Renderer) | 4.41 | 0.539 |
| Google Chrome Helper (Aperitif Renderer) | 5.61 | 0.505 |
| mds_stores | 2.00 | 0.593 |
| Finder | 3.10 | 0.384 |
| Docker Desktop Helper (Renderer) | 3.73 | 0.399 |
| launchd | 1.68 | 0.455 |
| Claude Helper | 4.32 | 0.377 |
| claude | 5.04 | 0.451 |
| zsh | 1.93 | 0.369 |
| SafariLaunchAgent | 1.62 | 0.393 |
| Slack Helper | 3.67 | 0.351 |
| iTerm2 | 3.92 | 0.334 |
| trustd | 2.94 | 0.300 |
| cfprefsd | 2.01 | 0.274 |
| coreaudiod | 2.52 | 0.387 |

20 processes: cold mean 3.29 ms, cold max 5.86 ms, warm max 0.656 ms. The launchd index build (915 program paths) took
82.6 ms; with it included, the very first selection is still about 90 ms, under 300 ms. The research figure of ~128 ms cold
for a code signature (t11) was not reproduced for this call: `SecCodeCopySigningInformation` without validity check cost
about 1-5 ms here. Warm time is dominated by the snapshot walk that builds the parent chain (0.3-0.7 ms for ~750 processes).
**E5 latency: PASS (max 5.9 ms cold, 300 ms limit).** The numbers are from a debug build; the release build is not measured.

Coverage over ALL running processes (same test, same run): **749 of 751 = 99.7%** have at least one fact beyond the path
(signer, launchd job, man page, bundle, or responsible app). Without the responsible-app link it is also 749. The two without:
`kernel_task` and `chrome-native-ho` (path unreadable, so no signature or bundle; kernel_task has no executable at all).
All facts for 751 processes were built in 1065 ms in that run. **E5 coverage: PASS (>= 95%).** The test fails below 95%.
Note that "a fact" here includes a signer for nearly every process (research 03: signature readable for 100%). The stricter
research numbers (a/b/c: man, launchd, bundle only) were 95.9% of executables.

Not measured: facts for processes of other users whose path cannot be read (they count as no-fact), and a release build.
