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

Lucid has no account, no analytics, no advertising and no tracking. Apart from problem reports and the speed test, it makes no network connections of its own.

- **Speed test:** the Network page can measure your line with macOS's own `networkQuality` tool, which contacts Apple's test servers. Lucid sends nothing about you. A test runs by itself when you open the Network page and the last one is over an hour old, and once a day in the background (only on Wi-Fi or Ethernet, on power, off Low Power Mode and when the network is quiet). It never runs on a hotspot or in Low Data Mode, and only while Lucid is open. A test downloads as fast as your line allows for up to 10 seconds. Turn it off in Settings › Speed test, or with `defaults write io.github.bentzi259.lucid SpeedTestAuto -bool false`. The last 10 results stay on your Mac in `~/Library/Application Support/Lucid/speed-results.json`.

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

On first launch a sheet explains this and asks once. **Nothing is sent before you answer.**

- **Send automatically** (the default button): reports are sent in the background from then on.
- **Don't send:** reports stay on your Mac. You can still read them (Settings › Privacy › *View last report*) and post one yourself by hand.
- **See an example** shows a real report before you decide.

Reports waiting on disk are capped at 50 and 30 days, and the app sends at most a few per day.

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
- In the relay: raw reports are deleted after **30 days**; rate-limit hashes after 2 days.
- On GitHub: the public issue stays until the maintainer closes or deletes it.

### How to turn it off

- **Settings › Privacy › Send problem reports automatically**, switch off.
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
