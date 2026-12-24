<p align="center">
  <img src="docs/images/icon.png" width="128" alt="Lucid app icon">
</p>

<h1 align="center">Lucid</h1>

<p align="center">
  <b>What is this process? Why is my Mac slow?</b><br>
  A free, open-source Activity Monitor for Apple silicon that answers in plain words, and draws your Mac live.
</p>

<p align="center">
  <a href="https://github.com/bentzi259/lucid-activity-monitor/releases/latest"><b>⬇ Download for macOS</b></a>
  &nbsp;·&nbsp; <a href="#install">Install</a>
  &nbsp;·&nbsp; <a href="#faq">FAQ</a>
</p>

<p align="center">
  <img alt="macOS 26+" src="https://img.shields.io/badge/macOS-26%2B-blue">
  <img alt="Apple silicon" src="https://img.shields.io/badge/Apple%20silicon-only-lightgrey">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-orange">
  <img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-green">
  <a href="https://github.com/bentzi259/lucid-activity-monitor/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/bentzi259/lucid-activity-monitor?include_prereleases"></a>
</p>

<p align="center">
  <img src="docs/images/overview.gif" width="760" alt="Lucid Overview, animated: apps drawn as bodies around a glowing centre, sized by how much of the Mac they use">
</p>

The fan is loud. Activity Monitor says `mds_stores` is at 99%, or `kernel_task` is "using a lot". You search the name and get a pile of forum threads. Is it a virus? Is it okay if it runs all the time? What is it actually doing?

**Lucid tells you, in the app.** It groups processes under the app that owns them and explains each one: what it does, why it may be using CPU, memory, energy, disk or network, whether that is normal, and what happens if it stops. Then it draws your Mac (every core, the GPU, memory, disk) so you can see where the load is.

**No account. No ads. Anonymous usage statistics and problem reports are optional: you choose on first launch, can turn each off in Settings › Privacy, and can see exactly what is sent. Nothing leaves your Mac unless you say yes** ([privacy](#privacy)). Beta (0.9): run it next to Activity Monitor for now.

## Install

Requires a Mac with Apple silicon on macOS 26 (Tahoe) or later.

1. [**Download `Lucid-<version>.dmg`**](https://github.com/bentzi259/lucid-activity-monitor/releases/latest) and open it.
2. Drag **Lucid** to **Applications**, then open it.

Prefer the Terminal? Download the `.zip` from the same release and, from a clone of this repo, run:

```sh
scripts/install.sh Lucid-<version>.zip --sha256 <hash from the release> --trust
```

It checks the zip, installs it (`/Applications`, or `~/Applications` if that is not writable) and, with `--trust`, removes the download flag so macOS shows no prompt. `--sha256` and `--trust` are optional. You can also pass an `https://` URL instead of the zip path.

> If macOS says it can't verify the developer, open **System Settings › Privacy & Security**, scroll down and click **Open Anyway**.

Or [build it from source](#build-from-source).

## "What is this process?" Lucid answers

A hand-written knowledge base of 555 entries ([docs/KB.md](docs/KB.md)) runs on your Mac, with no AI and no network. A few of the answers:

- **`mds_stores`** is Spotlight's index. High CPU is normal after a macOS update, a restore, or when a folder gets thousands of new files (`node_modules`, build output). Hours of it on an idle Mac is not. Lucid says which, and how to exclude the folder that keeps triggering it.
- **`kernel_task`** is macOS itself, and it cannot be quit. When it is high on a hot Mac, it is holding the CPU back to cool it. The cause is whatever is heating the Mac, and Lucid points you there.
- **`trustd`** decides whether certificates can be trusted. Constant high CPU usually means some app, proxy or VPN is causing endless trust failures.
- **Three `Code Helper` rows** are one editor. Lucid shows them as one app, with the processes inside.

Each explanation cites its source (man page, launchd plist, Apple documentation), and entries state how sure they are. On one Mac running macOS 26, 666 of 677 running processes (98%) matched an entry; another Mac will score lower until more entries are added ([report unknown processes](CONTRIBUTING.md)). Lucid explains what a process is and does. It is not an antivirus and does not scan for malware.

### "Why is my Mac slow?"

One button runs a fixed set of rules on a snapshot of your Mac: memory pressure, CPU saturation, a process stuck on one core for 30 seconds, heat, heavy disk or GPU use. Every number in the answer is read from your Mac, and the thresholds are in the open ([docs/DIAGNOSIS.md](docs/DIAGNOSIS.md)). It does not cry wolf on big swap alone: a Mac can hold many GB of swap and be fine, so the rule listens to the kernel's own pressure signal.

## See where the load is

Pick the *Neural cosmos* (above), *Glass instruments* or *Holographic vitals* in the Overview. Hover or click an app to focus it.

<p align="center">
  <img src="docs/images/instruments.jpg" width="49%" alt="Glass instruments: dials for network, CPU, GPU, memory and swap with a line from each dial to the apps behind it">
  <img src="docs/images/vitals.jpg" width="49%" alt="Holographic vitals: one pulse lane per app and cards for CPU, memory, GPU and network">
</p>

*These two pictures are rendered from demo data (`swift run LucidShots`). The CPU, Memory and Storage images below are crops of the real app.*

**Which core is stuck at 100%?** Every performance and efficiency core is drawn with its load and last minute, with the apps using it next to it.

<p align="center"><img src="docs/images/cpu.png" alt="The CPU page: one cell per core, grouped by cluster, each with its load"></p>

**Is my memory actually full?** App, wired, compressed and cached memory, swap and pressure, and which apps hold the most.

<p align="center"><img src="docs/images/memory.png" alt="The Memory page: a drawing of unified memory and swap, with a table of app, wired, compressed, cached and free"></p>

**Where did my disk space go?** What fills it, what macOS can free by itself, and the folders that take the space.

<p align="center"><img src="docs/images/storage.png" alt="The Storage page: a disk drawn as a ring split into macOS, Docker, your files, purgeable and free"></p>

The sidebar has Overview, Apps, Processes, CPU, Memory, Energy, GPU, Storage, Network, Battery and Fans (Battery and Fans appear only on Macs that have them). Pages switch with ⌘1 to ⌘9 and ⌘0.

## Lucid vs Activity Monitor

| | Activity Monitor | Lucid |
|---|---|---|
| Says what a process is and why it is busy | No | Yes, for most processes |
| "Why is my Mac slow?" diagnosis | No | Yes, local rules |
| Groups processes by app, git project or task | — | Yes |
| Shows your Mac as a live picture | Graphs | CPU cores, GPU, memory, disk, network pages and three Overview pictures |
| Account, ads | None | None (optional anonymous usage statistics and problem reports, asked once) |
| Open source | No | Yes, MIT |
| Runs on | Any Mac | Apple silicon, macOS 26 |

Also: **group by git project** (repo, worktrees, dev servers) so you can tell which of your dev tools is busy; optional **Apple Intelligence** explanations that run on-device; **Motion** you control (Full, Calm or Still; Reduce Motion in System Settings makes it Still).

## Privacy

No account, no ads. Anonymous usage statistics and problem reports are optional: you choose on first launch, can turn each off in Settings › Privacy, and can see exactly what is sent. Apart from those two and the speed test, Lucid makes no network connections of its own.

- **Problem reports** (if Lucid crashes, hangs or a sensor fails) hold fixed numbers and labels only: never process names, app names, paths, user names or anything you typed.
- **Usage statistics** (which Mac model, chip and macOS, which pages and features are used) are fixed labels and counts, tied only to a random install ID you can reset. Full field list and caps: [docs/PRIVACY.md](docs/PRIVACY.md). They are stored in the EU.
- **You are asked once**, on first launch, with one question for both. Nothing is sent before you answer; "Don't share" keeps everything on your Mac.
- **Turn it off:** Settings › Privacy › *Usage statistics* and *Problem reports*, or `defaults write io.github.bentzi259.lucid UsageStatsEnabled -bool false` and `... ReportsEnabled -bool false`.
- **Speed test:** the Network page can test your line. It contacts Apple's own `networkQuality` servers and sends nothing about you. It runs by itself when you open the Network page and the last test is over an hour old, and once a day in the background (on power, when the network is quiet). Never on a hotspot or in Low Data Mode. Turn it off in Settings › Network.
- **Public only as counts:** a public GitHub issue is opened only when at least 3 installs on at least 2 days see the same problem. Development builds never send.

Every field, retention and the relay: [docs/PRIVACY.md](docs/PRIVACY.md).

## Build from source

You need Xcode 26 or the Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/bentzi259/lucid-activity-monitor.git
cd lucid-activity-monitor
scripts/build-app.sh
open builds.noindex/build/Lucid.app
```

It does not touch `/Applications` unless you pass `INSTALL=1`. Other switches are at the top of [`scripts/build-app.sh`](scripts/build-app.sh). Swift 6, SwiftPM, no third-party dependencies; layout and docs: [docs/ENGINE.md](docs/ENGINE.md), [docs/FACTS.md](docs/FACTS.md), [docs/KB.md](docs/KB.md).

<details>
<summary><b>The optional helper (fans, sensors, other users' processes)</b></summary>

Lucid works without it. The helper is a small root daemon that only reads. It adds CPU, memory and energy for processes that belong to other users (such as `WindowServer` and `kernel_task`, about 30% of all processes; without it those rows say "unavailable", never 0) and sensor readings that need root. It answers only the Lucid app, runs no commands, writes no files and changes no system setting. Details: [docs/HELPER.md](docs/HELPER.md) and [SECURITY.md](SECURITY.md).

**Turn it on:** in the sidebar card click **Enable helper**, then switch Lucid on in **System Settings › General › Login Items & Extensions**. The app must be in `/Applications`. macOS asks for approval again after an update that changes the helper.

**Turn it off:** switch Lucid off in Login Items & Extensions, or run:

```sh
/Applications/Lucid.app/Contents/MacOS/Lucid --unregister-helper
/Applications/Lucid.app/Contents/MacOS/Lucid --helper-status    # prints the current state
```

If registering through the system does not work, [`scripts/install-helper-sudo.sh`](scripts/install-helper-sudo.sh) is a manual fallback, removed with `scripts/uninstall-helper-sudo.sh` (both need `sudo`).

</details>

## FAQ

**macOS says it "cannot be opened" or can't verify the developer.**
Open **System Settings › Privacy & Security**, scroll down and click **Open Anyway**, then enter your password. (Since macOS 15 the right-click *Open* shortcut no longer works.) The Terminal install above skips the prompt.

**The sidebar says macOS opened a temporary copy.**
Quit Lucid, make sure it is in `/Applications`, and open it again from there.

**Why does the helper run as root?**
macOS does not let a normal app read other users' processes or some sensors. A root process can. The helper is optional, read-only and talks only to Lucid. See [SECURITY.md](SECURITY.md).

**How much CPU does Lucid use itself?**
It depends on the page and the Motion setting. Still redraws only when numbers change, and Full switches to Calm on battery, in Low Power Mode or when the Mac is hot. Measure it with `swift run LucidBench` and `swift run LucidPictureBench` ([CONTRIBUTING.md](CONTRIBUTING.md)), and file an issue if it uses more than it should.

**Does it run on Intel Macs or older macOS?**
No. Lucid is built for Apple silicon and needs macOS 26.

**A sensor is missing or wrong on my Mac.**
Open a "Sensor wrong or missing" issue with the output of `/Applications/Lucid.app/Contents/MacOS/Lucid --dump-capabilities`. It lists hardware identifiers and which sensors exist, no personal data.

**How do I uninstall it?**
From a clone of the repo run `scripts/uninstall.sh` (app, helper registration, preferences, caches; `KEEP_DATA=1` keeps preferences and battery history). Without the repo: run `/Applications/Lucid.app/Contents/MacOS/Lucid --unregister-helper`, then drag Lucid to the Trash. If you used `install-helper-sudo.sh`, also run `sudo scripts/uninstall-helper-sudo.sh`.

## Contributing

The most useful help is a report from a Mac we do not own. See [CONTRIBUTING.md](CONTRIBUTING.md) for building, tests and the [Code of Conduct](CODE_OF_CONDUCT.md). Report security problems privately, as described in [SECURITY.md](SECURITY.md). Changes are listed in [CHANGELOG.md](CHANGELOG.md).

## License

[MIT](LICENSE).
