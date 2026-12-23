# Making Lucid work on every Mac (2026-12-22)

Read-only research. Nothing was built, installed or pushed. Facts from the web carry a URL; "UNVERIFIED" means I could not confirm it.

## 1. What limits compatibility today (measured in the code)
| Limit | Where | Effect |
|---|---|---|
| Deployment target is macOS 26 only | `Package.swift:8` (`.macOS(.v26)`), `Resources/Info.plist:14` (`LSMinimumSystemVersion 26.0`) | macOS 15 and older cannot launch it at all |
| Liquid Glass used with no `#available` anywhere (0 hits in Sources) | `LucidDesign/GlassCard.swift:41-42`, `LucidPanels/InspectorHero.swift:92,143,370`, `LucidApp/Storage/StoragePage.swift:227`, `Overview/OverviewViews.swift:333`, `ShellController.swift:116` (`.glass` bezel), `scrollEdgeEffectStyle` in 6 pages (e.g. `GPUPage.swift:53`) | Each needs a fallback if the target drops below 26 |
| Build is host-arch only (no `--arch`, no `lipo`) | `scripts/build-app.sh:18-20` | Output is arm64 only; an Intel Mac cannot run it |
| Fans: SMC key `FNum` must be 1–10, else no Fans page | `LucidCore/SystemSources.swift:213-218`, `FanProbe` `:231` | Already handles fanless Macs (menu/page hidden). Needs a real Air to prove |
| Hottest temperature: IOHID services whose name contains "tdie" | `SystemSources.swift:249-265` | Returns nil if the name differs on another chip. Apple-Silicon-only naming (UNVERIFIED on M1–M4 and Intel) |
| CPU/GPU/ANE watts: IOReport group "Energy Model", channel names exactly `CPU Energy`, `GPU Energy`, `ANE` | `SystemSources.swift:318-365`, `GPUDetail.swift:98` | Private API via `dlsym`; channel names may differ per chip generation (UNVERIFIED). Missing channel gives nil, not a crash |
| GPU core count from `AGXAccelerator`-style `gpu-core-count` on `IOAccelerator` | `SystemSources.swift:55-59`, `GPUDetail.swift:14` | Apple-Silicon only; nil on Intel |
| CPU topology from `hw.perflevel*` ("Super / Performance / Efficiency" are just names read from sysctl) | `Heroes/CPUHeroMap.swift:62-75` | Good: has a fallback to one "Cores" level. Intel has no perflevels, so the fallback is used |
| Battery: `AppleSmartBattery` absent = nil | `BatterySource.swift:94`, `AppDelegate.swift:239` | Handled for desktops; untested on a real desktop |
| Metal shaders compiled at run time from source | `LucidDesign/GPUContext.swift:36,51` | Works on any Metal GPU, but one failed compile could blank a scene on an untested GPU. Unified-memory check `supportsFamily(.apple1)` already falls back (`CosmosRenderer.swift:86`) |
| Refresh rate read from the screen (60/120) | `GPUHero.swift:66`, `InstrumentsPanelView.swift:464` | Fine; no notch/safe-area assumption found (only `ProcessTableController.swift:74`) |
| Private APIs via `dlopen`: IOReport, IOHID, NetworkStatistics, `CGWindowListCreateImage` | `SystemSources.swift`, `NetReader.swift:96`, `WindowCapture.swift:13` | All return nil if missing: the right pattern. `CGWindowListCreateImage` is obsolete in macOS 26 SDK terms (UNVERIFIED) |

## 2. Facts (web)
- **macOS 26 is the last for Intel.** macOS 27 is Apple Silicon only; Intel Macs keep security updates a few more years. https://www.techradar.com/computing/mac-os/its-official-your-intel-mac-wont-get-macos-27-with-macos-tahoe-26-marking-the-end-of-an-era , https://www.thurrott.com/apple/321965/macos-26-tahoe-will-be-the-last-release-to-support-intel-based-macs
- **Intel Macs that run macOS 26:** MacBook Pro 16" 2019, MacBook Pro 13" 2020 (four-port), iMac 2020, Mac Pro 2019 (Mac mini 2020 listed by one source is the M1 mini, so treat as an error: UNVERIFIED). Intel MacBook Air 2020 is excluded. https://www.macrumors.com/2025/06/09/macos-tahoe-compatible-macs/ , https://tidbits.com/2025/06/12/the-real-system-requirements-for-os-26/ . Check Apple's own page before relying on it.
- **Version share (third-party, disagree):** Tahoe about 64% (BusinessStats) to 86% (TelemetryDeck, week of 2026-07-27); Sequoia 12–20%. StatCounter cannot split versions. https://businesstats.com/worldwide-macos-version-market-share/ , https://telemetrydeck.com/survey/apple/macOS/versions/
- **Back-deploy Glass:** the common pattern is `if #available(macOS 26, *) { glassEffect } else { material }`, or the backport packages SwiftUI-Backports / UniversalGlass. One forum report says an app with an old deployment target crashed at launch on a missing weak symbol even inside an `#available` guard: must be tested on a real macOS 15. https://developer.apple.com/forums/thread/799051 , https://gist.github.com/Netanelshoshan/ede7a2fb4b58181b7de8a657dd7c7c66
- **Fanless:** every M-series MacBook Air is fanless (M1 to M5); the last Air with a fan was the early-2020 Intel one. https://www.notebookcheck.net/Apple-MacBook-Air-15-M5-Review-Very-powerful-fanless-and-without-competition.1244905.0.html
- **VMs on Apple silicon:** GPU Metal about 94% of host (Geekbench 6); guests Monterey and later; at most 2 macOS VMs at once; Rosetta works; nothing found about SMC/sensors (UNVERIFIED, expect none). https://eclecticlight.co/2025/01/21/what-can-you-do-with-virtualised-macos-on-apple-silicon/ , https://developer.apple.com/forums/thread/830147
- **GitHub-hosted macOS runners (option only):** `macos-26` (arm64), `macos-26-intel`, `macos-15` (arm64), `macos-15-intel`; `macos-latest` moves to 26 from 2026-06-15. https://github.blog/changelog/2026-02-26-macos-26-is-now-generally-available-for-github-hosted-runners/ , https://github.blog/changelog/2026-05-14-github-actions-upcoming-image-migrations . Runners are VMs, so no fans/SMC/real sensors.
- **Not found (UNVERIFIED):** SMC key and IOReport channel differences M1–M5 vs Intel T2; universal-binary cost for Swift (expect about 2x binary size and build time; not measured). I would not trust any claim here without a real machine.

## 3. Hardware-capability matrix (what Lucid reads, per family)
"Expected" = my inference; only the M5 Max MacBook Pro is measured.
| Family | Fans (SMC FNum) | Battery | Chip watts (IOReport) | Die temp (IOHID tdie) | GPU cores | CPU levels |
|---|---|---|---|---|---|---|
| M5 Max MacBook Pro (tested) | yes, 2 | yes | yes | yes | yes | Super+Performance |
| MacBook Pro M1–M4 | expected yes | yes | expected yes, names UNVERIFIED | UNVERIFIED | expected yes | Perf+Eff |
| MacBook Air M1–M5 | **none** | yes | expected yes | UNVERIFIED | expected yes | Perf+Eff |
| Mac mini / Studio / iMac / Pro (Apple silicon) | yes (fans) | **none** | expected yes | UNVERIFIED | expected yes | varies |
| Intel + T2 (only 4 models run macOS 26) | yes (SMC differs) | laptops yes | **likely no** Apple-Silicon channels | no | no | none (fallback) |

## 4. Recommendation
1. **Minimum macOS: keep 26 for now.** Tahoe is the clear majority (64–86%), every Apple-silicon Mac since 2020 can run it, and the whole UI is built on Glass. Dropping to 15 means writing a fallback for 12 glass/scroll-edge call sites plus testing the weak-symbol crash risk; do it only if real users on 15 appear. If needed later: target macOS 15, wrap in one `GlassCompat` helper with `#available(macOS 26, *)` and `.ultraThinMaterial`.
2. **Apple silicon only, not universal.** Intel can run only 4 models on macOS 26, the last release for Intel; GPU cores, Energy Model watts and tdie sensors are Apple-silicon concepts; universal doubles build and test cost for a tiny audience. Add `LSArchitecturePriority arm64` and an "Apple silicon required" message so Intel gets a clear refusal, not a crash.
3. **Make every sensor optional and say so in the UI** ("this Mac has no fans / no battery / no temperature sensor"). Most of this exists already; the gaps are tdie and IOReport channel names.

## 5. Verification plan (without owning every Mac)
1. **Sensor fixtures (do first, free, local):** add a `SensorSource` protocol with recorded snapshots. Recipe: a `--dump-capabilities` command writes JSON (model id, `hw.perflevel*`, FNum, battery present, IOReport channel names, HID product names, GPU cores). Tests replay fixtures for: Air (no fans), mini (no battery), Intel (no IOReport/tdie), M1 (no Super level). Proves every nil path renders without a crash or blank page.
2. **macOS VM on this Mac (tart or UTM, max 2 at once):** a macOS 26.x guest to test launch, first-run, helper approval, Metal scenes under a different GPU, and (if target ever drops) a macOS 15 guest for the glass fallback. Cannot test SMC, fans, battery, IOReport watts or real temperatures (expected nil: itself a useful test of the empty path).
3. **Beta testers on real Macs:** send an ad-hoc signed build plus the capability dump to 3–5 people covering Air, mini/Studio/iMac, an M1/M2, and an Intel 2019 MBP. Ask them to run `--dump-capabilities` and send the JSON: that fills the matrix with measured values. TestFlight needs a paid Developer ID/App Store account: UNVERIFIED cost, owner decision.
4. **Crash and sensor diagnostics:** local-only log of which sensors came back nil at launch and a "Copy diagnostics" menu item; collect macOS crash reports from testers (`~/Library/Logs/DiagnosticReports`). No network telemetry.
5. **CI (option only, owner has not decided on GitHub):** `macos-26` and `macos-15` runners can run the unit and offscreen-render tests; `macos-26-intel` can confirm the clean refusal. Runners are VMs, so no sensors.

Order of work: 1 → 2 → 3, then decide on CI and macOS 15.
