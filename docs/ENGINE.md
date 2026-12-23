# Engine (LucidCore) and table (LucidApp)

How the numbers are produced and drawn. Measurements below were taken on one Apple silicon MacBook Pro and are examples, not guarantees.

## Sampler (Sources/LucidCore)
- `Sampler` is an actor on its own serial queue. `sample()` returns a `Snapshot` (groups, processes, system memory).
- Per pass: `proc_listallpids`, then for own-uid pids one `proc_pid_rusage(RUSAGE_INFO_V6)`. Static data per pid
  (name, path, ppid, uid, start time from `sysctl KERN_PROC_PID`; responsible pid via dlsym
  `responsibility_get_pid_responsible_for_pid`; coalition id via `PROC_PIDCOALITIONINFO`; bundle name) is read once and
  cached. Other users' pids are re-read every 15 passes to catch pid reuse; own pids detect reuse from
  `ri_proc_start_abstime`.
- Units: mach ticks -> ns with `mach_timebase_info` (checked against `ps -o time=`: `LucidBench cpucheck`).
  CPU cores = cpu ns delta / wall ns delta. Energy W = `ri_energy_nj` delta / wall ns delta. Disk B/s from
  `ri_diskio_bytesread + byteswritten`. A process seen for the first time uses its start as the previous reading
  (its counters were 0 then).
- Other users' processes: footprint, CPU, energy are nil (never 0). `PrivilegedSource.latest()` returns a
  `HelperSnapshot`; for pids the app cannot read, the sampler turns its counters into the same deltas
  (`source == .helper`). No XPC here: the helper client implements the protocol.
- System memory (`SystemMemoryReader`): app = internal - purgeable; wired; compressed =
  compressor pages; cached = external + purgeable; free = total - (app + wired + compressed + cached), floored at 0;
  swap from `vm.swapusage`; pressure from `kern.memorystatus_vm_pressure_level`.
- Grouping: a process belongs to the app of (1) its responsible pid, else (2) the outermost `.app` in its own path, else
  (3) the first `.app` up its parent chain. No app: "System" (uid != own uid) or "Other". App name from the bundle
  (`CFBundleDisplayName` / `CFBundleName`, cached). Group sums skip nil values; a group value is nil only when every
  child is nil, and `unavailableCount` says how many children are missing.

## Table (Sources/LucidApp)
- `ProcessTableController`: view-based NSOutlineView. Each tick updates `Node` values in place and refreshes only the
  visible cells (`rows(in: visibleRect)`, `view(atColumn:row:makeIfNecessary: false)`). `reloadData` happens only when the
  process set changes or the order changes, at most every 2 s, and never while the pointer is over the table (it is
  deferred until the pointer leaves). A header click sorts at once.
- Cells lay out by hand (no Auto Layout), skip identical strings, draw the share bar in `draw(_:)`; icons are loaded
  lazily and cached by bundle path.
- Cadence (`Cadence.swift`): one tick every 2 s (a measured default; with the window visible the Apps page used
  4.5% of one core at 1 s and 2.7% at 2 s). Table cells, the sort and the Overview repaint about every 2 s, the diagnosis
  about every 3-4 s. Sampler sources due "every N s" are read when due within 250 ms, so tick jitter does not skip them.
  History keeps one-second slots; a 2 s tick fills two.
- Test hooks (AppDelegate, environment; they work only with the diagnostics switch, see HELPER.md "Diagnostics switch"; files are written only under the temporary folder, `~/Library/Caches` or `~/Library/Logs`): `LUCID_EXPAND_ALL=1`, `LUCID_SNAPSHOT=/abs/path.png` (PNG of the window content
  after 5 s, prints the row count). Both also make the app sample while macOS reports the window as
  occluded. Otherwise a fully occluded window skips sampling. `LUCID_FRONT=<n>` (implied by LUCID_SNAPSHOT) floats the
  window on the current Space, also over a full-screen app, as an accessory app, never key and click-through, shifted
  n x 60 pt: a window on another Space is not drawn and its capture is blank. The capture hides macOS 26 scroll-edge
  pockets (backdrop/portal layers): drawn with `cacheDisplay` they clear the whole bitmap.
- Measurement switches: `LUCID_TICK_S=<s>` (tick length), `LUCID_PROFILE=1` (per-part and per-thread CPU every 60 s),
  `LUCID_SKIP=sidebar,table,card,insp,subtitle,spark,cells,strip`, `LUCID_SOURCES_OFF=network,power,gpu,details,smc,hid,
  history,cpuHost`, `LUCID_NO_HELPER=1`, `LUCID_NO_APPLY=1`, `LUCID_ALWAYS_SAMPLE=1`, `LUCID_REFRESH_TICKS=<n>`,
  `LUCID_RELOAD=1` (reload the table on every re-sort, the old way), `LUCID_EXACT_SORT=1` (sort on raw values).

## Table re-sort (CPU cut)

`sample` of the installed build (2 s ticks, window visible) showed the table's 2 s re-sort as the largest part of the
main thread: `reloadData` dropped every visible row view and made new ones (27% of main-thread samples, plus the
layout after it). Three changes, all in `ProcessTableController`:

1. **Edit in place.** A re-sort removes the rows of exited processes, inserts new ones and moves the rest
   (`MovePlan`: the fewest moves, longest increasing subsequence). Visible row views are kept. Reload only on the
   first build, a filter change, a sort the user picks, more than 150 changes, or when the row check after the
   edit fails (`editMismatches`; 0 in every run so far). Checked in a test program: moves inside
   beginUpdates use the list as it stands after the moves before (the target index is the index after the move),
   and a collapsed group reads its children again when it is expanded, so only expanded groups get edits.
2. **Sort on the shown value** (`Fmt.shown*`, ties to even like printf). Sorting by raw CPU moved 140-210 of ~700
   Processes rows on every re-sort (idle processes trading places on noise below the last digit); now rows that
   show the same number stay in name order, about 25-40 changes per re-sort.
3. **No animation for the edit.** Inserts and removes change the table height, and AppKit animated that frame change
   on the main thread every display frame (17% of the Processes view's main thread).

A/B, same scratch build (no helper data), window visible, 2 rounds of 60 s, % of one core:

| View | Old (`LUCID_RELOAD=1 LUCID_EXACT_SORT=1`) | Edits, raw sort | New |
|---|---|---|---|
| Apps (Docker selected) | 3.57 | — | 1.67 |
| Processes (WindowServer selected) | 3.72 | 3.55 (refused: >150 changes) | 1.61 |

Then: ports and working folder are read every 60 s for processes the inspector does not show, every 5 s / 10 s for
the selected process or app's processes (`Sampler.setFocus`); the sampler's own cost went from 0.45-0.52% to 0.40-0.41%.
Same A/B after that: Apps 1.46%, Processes 1.57% (old 3.44% / 3.74%).

Where the rest goes (`sample`, Apps view, new build, 30 s): main thread 170 samples (~0.57%: drawing changed numbers,
the re-sort, layout), sampler thread 80 (~0.27%: per-process rusage for ~700 pids is most of it), NetworkStatistics
thread 62 (~0.21%: the framework builds a dictionary per connection snapshot; `NStatSourceQueryDescription` per new
source exists but its signature is undocumented, not tried). Helper not included (scratch builds get no helper data).

Measuring trap: `LUCID_PROFILE` thread labels name a pool thread by the dispatch queue it served last, so the sampler
and NetworkStatistics work shows up as "_NSAsynchronousPreparation queue" (0.4-0.6%). Use `sample <pid> 30` for per-queue cost.
Test hooks added: `LUCID_SELECT=pid:<n>`, `LUCID_SELECT_WAIT=<s>`; the snapshot line prints `selectedPorts=`.

## Energy: what is compared with top
`top`'s POWER is close to %CPU plus a wakeup term. Our primary energy number is watts from
`ri_energy_nj` (the kernel's CPU energy model), which is a different quantity, so we do not force it to match. The
comparable formula for POWER is `100 x cpu cores` (our CPU %), with wakeups/s as the residual term. Activity
Monitor's weights are in /usr/share/pmenergy/default.plist (`kcpu_time 1.0`, `kcpu_wakeups 2.0e-4`, ...); the exact
unit scaling is not published, so no "impact" number is shown.
`LucidBench compare` prints both side by side and the correlations.

## Bench
- `scripts/bench-sampler.sh [--fast]`: 30 passes, wall and CPU ms per pass.
- `scripts/bench-compare.sh`: ticks vs `ps`, footprint vs `top` MEM, energy vs `top` POWER.

## Sampler sources, GPU, network, helper client

- `Sampler(privileged:sources:)`: `SamplerSources` switches each source (gpu, network, details, cpuHost, power, smc, hid,
  history); default `.all`. `Sampler` is also a `SeriesSource` (`series(id:metric:seconds:)`, group id or process id,
  300 s ring buffers, one value per second; dead ids dropped; `GroupRecord.cpuHistory` = last 60 cpu values).
- GPU: IOAccelerator children, `AppUsage.accumulatedGPUTime` summed per pid, delta clamped at 0, percent of the GPU
  (capped 100). Every 2 s, last value kept. Processes without a client show 0 once two readings exist (nil before).
- Network: private NetworkStatistics (NStatManager TCP+UDP), own queue, polled every 3 s without blocking the sampler;
  per-source counter deltas (sources present at the first poll are the baseline). Bytes/s per pid, all users. Last value
  is kept between polls. Check: a `curl --limit-rate 4M` over loopback showed 4.16 MB/s in.
- Own-uid details: threads every 2 s, cwd every 10 s, TCP LISTEN ports every 5 s (staggered per pid); others nil / [].
- SystemStats: cpuCoresUsed (host_processor_info per pass); IOReport Energy Model "CPU Energy", "GPU Energy", "ANE" watts
  and SMC `PSTR` every 4 s; IOHID hottest "tdie" sensor every 5 s (cached client, read on its own queue); GPU utilization from
  PerformanceStatistics; thermalState from ProcessInfo.
- Helper: `HelperClient` is a `PrivilegedSource` + `HelperHealthReporting` + `PrivilegedPrefetching` + `PrivilegedFresh`.
  One persistent connection (reconnect on interruption/invalidation). The sampler calls `prefetch()` at the start of a
  pass (starts one `sampleAll`, 2 s timeout, when the snapshot is older than 0.5 s) and `latest()` later, which returns a
  snapshot younger than 1.5 s at once (so the helper data is about one pass old, rates use the helper's own timestamps).
  With no snapshot, or an older one, it waits at most 0.5 s / 150 ms. A process missing from the snapshot (born in the
  last second) triggers one `fresh()` call (bounded wait) and is patched in. Failures back off 1, 2, 4 .. 15 s.
  Health: status from SMAppService + answers: `.enabled` with 2+ failed calls = `.enabledNotAnswering` (simulated with
  `--engine-check --dead-sim`: unknown on call 1, enabledNotAnswering from call 2). When the snapshot has not advanced
  the last rates are kept (no flicker to nil). `PrivilegedSourceFactory.make()` (LucidHelperKit) returns a client only
  inside the installed app bundle.
- SMC trap: reading the float with `withUnsafeBytes(of:&b){ $0.load(as: Float.self) }` returned 0 in release builds
  (not in debug); the bit pattern of the first word is used instead.
- Hook `--engine-check` (diagnostics switch, installed app only): a 10 s run with the real helper that prints the sampler's cost and accuracy numbers.
- `LucidBench bench [--fast] [--passes=N] [--sources=a,b] [--ablate]`, `dump`, `compare` (now also CPU % per own pid vs top).

## App grouping: temporary copies of an app

Chrome runs its main process from a temporary copy so an update can replace the installed app while it runs.
`proc_pidpath` on macOS 26: `/private/var/folders/…/X/com.google.Chrome.code_sign_clone/code_sign_clone.Ri9fc5/
Google Chrome.app.bundle/Contents/MacOS/Google Chrome`. There is no ".app/" in it, so the process was in
"Other", and the Chrome app showed 32 of its 36 processes (5.7 GB instead of 6.6 GB in one measurement). `AppPaths.appFolder` also
accepts "X.app.bundle/" under /var/folders, and `installedApp(forTemporaryCopy:)` maps the copy to the installed app
with the same name and bundle id (Sampler.canonicalApp, cached). The KB and the inspector find an app's main
executable with `AppPaths.isMainExecutable(_:ofAppLike:)`.

