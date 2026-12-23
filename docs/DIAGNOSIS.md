# Diagnosis rules

Code: `Sources/LucidInsight/Diagnosis.swift`. Tests: `Tests/LucidInsightTests/DiagnosisTests.swift` (every rule fires, and
does not fire at its edges; an idle Mac gives no findings) and `LiveDiagnosisTests.swift` (a live run).

`Diagnosis.run(snapshot)` is pure: the same snapshot gives the same findings, with no AI and no network. Every number in a
finding's text is read from the snapshot; nothing is invented. Findings are sorted by severity (critical, warning, info), then by
impact (the share of the resource the finding is about, 0 to 1), then by id.

## Thresholds and why

Values marked "judgement" are design choices, not measurements. They live in `DiagnosisThresholds` so they can be tuned in one
place, and issues with real-world counter-examples are welcome.

| Rule (id) | Fires when | Severity | Why this value |
|---|---|---|---|
| `memory-pressure` | `kern.memorystatus_vm_pressure_level` >= 2 (warning); >= 4 (critical) | warning / critical | The kernel's own verdict, the same signal as Activity Monitor's pressure graph. Swap alone is NOT a trigger: a Mac can hold many GB of swap at pressure level 1 (normal), so a swap rule would cry wolf all day. Text: used / total GB, app / wired / compressed GB, swap GB, top 3 groups by footprint. Impact = used / total. |
| `cpu-saturated` | `cpuCoresUsed / cpuCoresTotal` >= 0.85 (warning); >= 0.95 (critical) | warning / critical | Judgement. Above 85% of all cores little is left for a new task and the UI gets sluggish; above 95% everything queues. Uses the whole-Mac figure, so it is right on any core count. Silent when the core counts are missing (never guesses). Top 3 groups by cores, groups under 0.05 cores skipped. |
| `cpu-runaway:<group>` | last 30 values of `cpuHistory` (1 per second): mean >= 0.9 cores AND >= 90% of them >= 0.5 cores | warning | Judgement. 30 s is long enough that a build or a page load does not count; 0.9 cores is "one core pinned" (the typical stuck process); the 90% share rejects a 15 s burst at 1.9 cores followed by idle, which has the same mean. Needs a full 30 values. For macOS's own rows the advice says it belongs to macOS. |
| `power-high` | `systemPowerW` (SMC `PSTR`) >= 3 W x CPU cores (at least 20 W, at most 120 W; 40 W when the core count is unknown) | warning | Judgement, relative to the machine: 8 cores = 24 W (a fanless Air peaks near 30 W), 16 cores = 48 W, 32 cores = 96 W. One fixed number fired all day on a Max or Ultra and never on an Air. A Mac at idle or light use draws a small fraction of it. Names groups with at least 0.5 W. |
| `thermal` | `thermalState` >= 2 (serious); 3 (critical) | warning / critical | `ProcessInfo.thermalState`: at "serious" macOS already slows the processor. The text adds the hottest sensor when read, and the top 3 CPU groups. |
| `disk-heavy:<group>` | group `diskBytesPerSec` >= 100 MiB/s | warning | Judgement. The rate is read + write together, so the text says "reading and writing". There is no disk history, so "sustained" cannot be tested; 100 MiB/s is high enough that a short burst of small files does not reach it. |
| `gpu-heavy:<group>` | group `gpuPercent` >= 50 | warning | Judgement. Half of the graphics chip for one app is a game, a render or a video export; ordinary UI drawing is a few percent. |
| `helper-approval` | helper switched off in Login Items | info | Without the helper, other users' and macOS processes have no numbers. Advice: turn it on in System Settings > General > Login Items & Extensions. |
| `helper-not-answering` | helper enabled but silent | info | Usually macOS needs a fresh approval after an update. Advice: switch it off and on again. |

A helper that was never installed gives no finding: Lucid works without it and the sidebar card explains the option.
Thresholds are inclusive (`>=`); tests check the value just below and exactly at each one (the runaway rule uses a 1e-6 tolerance because history values are `Float`).

## Not done on purpose

- No "swap is large" rule (see the memory row).
- No per-process rules: the table's rows are groups, a group finding names the group, and the inspector shows the processes.
- No network rule: there is no agreed threshold, and a big download is normal.
- No history for disk and GPU, so "sustained" is not tested for them. With a `diskHistory` / `gpuHistory` those two rules should move to a 30 s mean like the runaway rule.

## Example of a live run

`./scripts/test.sh --filter diagnosisOnLiveSnapshot` samples the real Mac twice, one second apart, and runs the rules. On a
36 GB Mac holding 17 GB of swap at pressure level 1 it prints "0 finding(s)", which is the right answer: the kernel says the Mac is
fine. With the pressure level forced to "warning" on the same snapshot the memory rule fires with the real numbers of that run:

```
Memory pressure is high: 30.3 GB of 36.0 GB in use (apps 12.0 GB, wired 5.0 GB, compressed 13.2 GB) and 16.6 GB swapped
to disk. Biggest: Code 22.8 GB, Google Chrome 10.2 GB, Docker 8.9 GB.
```

The numbers are an example measurement from one Mac, not a promise for yours.
