# Changelog

All notable changes to Lucid are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- Speed test on the Network page: download, upload and responsiveness in plain words, with the previous result. Uses Apple's `networkQuality` and Apple's servers. Runs by itself when you open Network and the last test is over an hour old, and once a day in the background. Never on a hotspot or in Low Data Mode; off switch in Settings › Speed test.

## [0.9.0] - Unreleased (beta)

First public beta.

### Added
- Native macOS 26 process and system monitor for Apple silicon: processes with plain-language explanations, CPU, GPU, memory, storage, battery, fans and temperatures.
- Optional read-only privileged helper for sensors that need root. The app works without it.
- Automatic problem reports (fixed numbers and labels only; asked once on first launch; can be turned off in Settings). See [docs/PRIVACY.md](docs/PRIVACY.md).
- `--dump-capabilities` to describe your Mac's sensors for bug reports.

### Known limitations
- Not notarised: first open needs *Open Anyway* in System Settings › Privacy & Security.
- Sensor names are verified on a limited set of Macs; please report wrong or missing readings.

[Unreleased]: https://github.com/bentzi259/lucid-activity-monitor/compare/v0.9.0...HEAD
[0.9.0]: https://github.com/bentzi259/lucid-activity-monitor/releases/tag/v0.9.0
