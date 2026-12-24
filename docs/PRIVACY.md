# Privacy

Lucid runs on your Mac and reads your Mac. This page says exactly what it reads, what (if anything) leaves
the machine, where it goes, and how to stop it.

**Short version:** Lucid never sends process names, app names, file paths, user names, window titles, network
addresses or anything you typed. The only thing that can leave your Mac is an anonymous *problem report* made
of fixed numbers and labels, sent **only if you chose "Send automatically"** on first launch. Reports end up
in **public** GitHub issues, so they are designed to be harmless in public.

## What Lucid reads on your Mac

Everything stays on the Mac and is shown only in the app window:

- Running processes: names, CPU, memory, disk and network use, and which app owns them.
- Hardware sensors: temperatures, fans, power, battery, GPU, memory pressure and storage.
- Optionally, through the privileged helper (you approve it in System Settings): the sensor readings that need root.
  The helper is read-only and answers only the Lucid app; see [SECURITY.md](../SECURITY.md).
- Optionally, on-device Apple Intelligence to explain what a process does. That runs on your Mac and nothing is sent.

Lucid has no account and no advertising. Anonymous usage statistics and problem reports are optional: you choose on first launch, can turn each off in Settings › Privacy, and can see exactly what is sent. Apart from those two and the speed test, it makes no network connections of its own.

- **Speed test:** the Network page can measure your line with macOS's own `networkQuality` tool, which contacts Apple's test servers. Lucid sends nothing about you. A test runs by itself when you open the Network page and the last one is over an hour old, and once a day in the background (only on Wi-Fi or Ethernet, on power, off Low Power Mode and when the network is quiet). It never runs on a hotspot or in Low Data Mode, and only while Lucid is open. A test downloads as fast as your line allows for up to 10 seconds. Turn it off in Settings › Network, or with `defaults write io.github.bentzi259.lucid SpeedTestAuto -bool false`. The last 10 results stay on your Mac in `~/Library/Application Support/Lucid/speed-results.json`.

## Usage statistics

So the maintainer knows which Macs, macOS versions and features matter, and what fails in practice. **Off until you say yes. Nothing is sent before you answer.**

### The first-launch choice

One question covers usage statistics and problem reports. **Share anonymously** (the default button) turns both on; **Don't share** turns both off. **See an example** shows real JSON from this Mac. Settings › Privacy has a separate switch for each, a **Show what is sent** viewer (the exact JSON waiting to be sent and the last request sent), and **Reset install ID**.

### Everything that is sent

Every value is a number in a fixed range or one of a fixed list of words; there is no free-text field. The relay rejects anything else.

| Event | Fields | When |
|---|---|---|
| (every request) | `appVersion`, `build`, `macOS` (major.minor only, e.g. `26.1`) | with each batch |
| `daily` | Mac family (`macbookpro`, `macbookair`, `macmini`, `macstudio`, `imac`, `macpro`, `vm`, `other`), chip (`m1`…`m5`, `other`), performance cores, efficiency cores, GPU cores, has battery, helper state (`running`, `notRegistered`, `needsApproval`, `notAnswering`, `unknown`), Motion setting, Overview picture, appearance | once a day |
| `page` | which page was opened: `overview`, `apps`, `processes`, `cpu`, `memory`, `energy`, `gpu`, `disk`, `network`, `battery`, `fans`, `settings` | once per page per day |
| `feature` | which feature was used: `speedTestRun`, `speedTestAuto`, `helperEnabled`, `processQuit`, `processForceQuit`, `settingsOpened`, `reportProblem`, `copyDiagnostics`, `diagnose` | once per feature per day |
| `perf` | `launchTime`, `frameDrop`, `memoryPeak` as a bucket number 0 to 9 (not the measured value) | on about half of the days, once |
| `log` | subsystem, category, error code, level (`warning`, `error`, `fault`) and a count, from a fixed list of codes. **Never the message text.** Covered by the *Problem reports* switch | at most 30 rows a day |

The install ID (see below) travels only with `daily`, `page` and `feature`. `perf` and `log` requests carry no ID at all, so a failure cannot be linked to an install.

### Caps

One daily ping, at most 30 log rows and about 100 events a day, sent in batches about every hour and when you quit. Events wait on disk in `~/Library/Application Support/Lucid/telemetry` for at most 7 days. After a failed send Lucid waits 1, 2, 4 … minutes (at most 6 hours). If the relay ever answers `410 Gone`, Lucid stops sending for good. Development builds, test runs and builds that point at the placeholder relay record and send nothing.

### The install ID

A random UUID made once on your Mac and kept; it is **not** derived from your Mac, name or Apple ID and it **does not rotate**, so the maintainer can tell a returning Mac from a new one (daily and monthly active installs). **Settings › Privacy › Reset install ID** (or `defaults delete io.github.bentzi259.lucid UsageStatsInstallID`) makes a new one; the old one cannot be linked to it.

### Where it goes and how long it is kept

HTTPS to the Lucid relay (a Cloudflare Worker, source in [`relay/`](../relay)). The relay writes each event to a database in Cloudflare **D1 restricted to the EU jurisdiction**, and its state lives in a Durable Object in the EU jurisdiction. Rows are deleted after **90 days** by a daily job. Cloudflare sees your IP address while the request travels; the relay does not store it (a keyed hash of your network prefix is kept for 2 days only to rate-limit abuse). The numbers are read only by the maintainer, through a private, token-protected endpoint; there is no public statistics page.

### Never sent

Process names, app names, file paths, window titles, your user name, your Mac's name, serial numbers, speed-test results, IP or network details, or anything you typed.

### How to turn it off

Settings › Privacy › *Usage statistics*, or `defaults write io.github.bentzi259.lucid UsageStatsEnabled -bool false`. To be asked again: `defaults delete io.github.bentzi259.lucid UsageStatsEnabled`.

## Problem reports

### When one is created

Only when something goes wrong in Lucid itself: a crash, a hang, a sensor that failed to read, the sensor
watchdog having to rebuild, or the helper not answering.

### How crashes are found

On the next launch Lucid reads its own crash file in `~/Library/Logs/DiagnosticReports` (only files named `Lucid-*.ips`) and keeps just the
fields listed below. The raw file is never sent: it contains a per-machine identifier, your user name and the paths of everything loaded.
(Apple's MetricKit was tried first and delivers nothing to an ad-hoc-signed app that is not from the App Store, so Lucid does not use it.)
Reports are only sent from an installed release build in `/Applications`, never from development builds.

### The first-launch choice

On first launch one sheet covers usage statistics and problem reports and asks once. **Nothing is sent before you answer.**

- **Share anonymously** (the default button): reports (and usage statistics, see above) are sent in the background from then on.
- **Don't share:** reports stay on your Mac. You can still read them (Settings › Privacy › *View last report*) and post one yourself by hand.
- **See an example** shows a real report before you decide.

Reports waiting on disk are capped at 50 and 30 days, and the app sends at most a few per day.

### After a crash

If Lucid finds a new crash file of its own on launch, it asks once per crash: "Lucid quit unexpectedly last time. Help fix it?" **Report on GitHub…** opens a pre-filled GitHub issue (version, macOS, Mac model and chip, the crash signature and Lucid's own frames) that you can read and edit before you submit; **Not now** does nothing. Nothing is sent by Lucid itself.

### What a report contains

Only these fields, all fixed numbers or labels (there is no free-text field at all):

```json
{
  "appVersion": "0.9.0",
  "build": 12,
  "macOS": "26.1",
  "model": "Mac15,6",
  "chip": "m3",
  "cpuP": 8,
  "cpuE": 4,
  "gpuCores": 10,
  "hasBattery": true,
  "fanCount": 0,
  "missingSensors": ["fans"],
  "kind": "crash",
  "signature": "3f9a1c0be27d4a6f91c2d8e45b7a0f13",
  "frames": [["6F2C0A1B-7D3E-4C55-9B1A-2E8F4D6A3C70", 184320]],
  "installId": "b1d6e3f2-5c8a-4f0e-9a37-c4d2e8b1a6f5",
  "timestamp": 1797900000
}
```

- `kind` is one of `crash`, `hang`, `sensorFailure`, `watchdog`, `helperDown`.
- `signature` is a hash that groups identical problems together.
- `frames` (crashes and hangs only) are pairs of *the identifier of Lucid's own program file* and *a position inside it*.
  Only Lucid's own code appears; frames from macOS or other apps are dropped on your Mac before sending.
- `installId` is a random number made on first launch. It is not derived from your Mac, name or Apple ID, and
  it lets us count "3 different Macs" instead of "1 Mac, 3 times". Delete it by resetting Lucid's settings.
- `timestamp` is the time the problem happened. The relay uses its own clock for everything else.

### What a report never contains

Process names, app names, file or folder paths, your user name, your Mac's name, window titles, serial
numbers, hardware UUIDs, IP or Wi-Fi details, location, clipboard, screenshots, or any text a person typed.
The relay rejects any report with an unknown field, a value outside the allowed list, or more than 8 KB.

### Where it goes

1. Lucid sends it over HTTPS to the **Lucid relay**, a small Cloudflare Worker (source: [`relay/`](../relay)).
2. The relay stores it, and **only when the same problem has come from at least 3 different installs on at least 2 different days**
   it opens (or updates) a **public GitHub issue** in this repository, labelled `auto-report`. The issue is written by
   the relay from the fields above; it shows counts per macOS version, model and chip, never one person's report.
3. Cloudflare and GitHub necessarily see your IP address while the request travels, like any website. Lucid and the relay do not store it
   (the relay keeps a salted hash for 2 days only to rate-limit abuse).

### How long it is kept

- On your Mac: at most 50 reports or 30 days.
- In the relay (EU jurisdiction): raw reports are deleted after **30 days**; rate-limit hashes after 2 days.
- On GitHub: the public issue stays until the maintainer closes or deletes it.

### How to turn it off

- **Settings › Privacy › Problem reports**, switch off.
- Or in Terminal:
  ```sh
  defaults write io.github.bentzi259.lucid ReportsEnabled -bool false
  ```
  To go back to being asked on next launch: `defaults delete io.github.bentzi259.lucid ReportsEnabled`.
- If the relay is ever switched off by the maintainer, it answers `410 Gone` and Lucid stops sending by itself.
- Development and CI builds never send reports.

Turning it off stops all future reports. A report that is already part of a public issue is only a count in a table; to ask for
something to be removed, open an issue or use the contact below.

## Contact

For privacy or security questions use GitHub's **private vulnerability reporting**:
<https://github.com/bentzi259/lucid-activity-monitor/security/advisories/new>.
For everything else, open an issue.
