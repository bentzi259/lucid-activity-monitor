# Changelog

All notable changes to Lucid are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.9.1] - 2026-12-24 (beta)

### Added
- Speed test on the Network page: download, upload and responsiveness in plain words, with the previous result. Uses Apple's `networkQuality` and Apple's servers. Runs by itself when you open Network and the last test is over an hour old, and once a day in the background. Never on a hotspot or in Low Data Mode; off switch in Settings › Network.
- Optional anonymous **usage statistics** (Mac family, chip, macOS and Lucid version, pages and features used, performance buckets, error-code counts) next to the problem reports. One first-launch question ("Share anonymously" / "Don't share") covers both; each has its own switch in Settings › Privacy, which also offers **Show what is sent** and **Reset install ID**. Fixed words and numbers only, a stable random install ID, capped at ~100 events a day, nothing sent before you answer. Stored in the EU. See [docs/PRIVACY.md](docs/PRIVACY.md).
- Relay: `POST /v1/events` (D1, EU jurisdiction, 90-day retention), a private token-protected stats endpoint and a Grafana dashboard (`relay/DASHBOARD.md`).
- `LucidLog`: one typed logging wrapper over `os.Logger` (subsystem `io.github.bentzi259.lucid`); failures route through it and only their codes are counted.
- After a crash, Lucid offers once per crash to open a pre-filled GitHub issue.

### Changed
- Settings is a standard tabbed window (General, Network, Helper, Privacy), with **Open Lucid at login**. The smarter-process-name switches moved to Privacy.
- "No analytics" in the README and privacy notes is replaced with the optional, visible statistics described above.

### Fixed
- The stalled-picture watchdog no longer counts deliberate pauses (Calm at rest, Still motion) or a suspended app as stalls.
- Newer MacBooks are recognised by battery and fans in statistics (they showed as "other").
- The build number now changes with each release, so reports can tell builds apart.
- Settings › Helper shows the helper state right away instead of "Checking…".
- Storage: the disc labels no longer sit behind the rim.

## [0.9.0] - 2026-12-23 (beta)

First public beta.

### Added
- Native macOS 26 process and system monitor for Apple silicon: processes with plain-language explanations, CPU, GPU, memory, storage, battery, fans and temperatures.
- Optional read-only privileged helper for sensors that need root. The app works without it.
- Automatic problem reports (fixed numbers and labels only; asked once on first launch; can be turned off in Settings). See [docs/PRIVACY.md](docs/PRIVACY.md).
- `--dump-capabilities` to describe your Mac's sensors for bug reports.

### Known limitations
- The first open needs *Open Anyway* in System Settings › Privacy & Security.
- Sensor names are verified on a limited set of Macs; please report wrong or missing readings.

[Unreleased]: https://github.com/bentzi259/lucid-activity-monitor/compare/v0.9.1...HEAD
[0.9.1]: https://github.com/bentzi259/lucid-activity-monitor/compare/v0.9.0...v0.9.1
[0.9.0]: https://github.com/bentzi259/lucid-activity-monitor/releases/tag/v0.9.0
