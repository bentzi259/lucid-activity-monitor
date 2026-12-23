# Security policy

## Reporting a vulnerability

Please report security problems **privately** with GitHub's private vulnerability reporting:
<https://github.com/bentzi259/lucid-activity-monitor/security/advisories/new>.
Do not open a public issue or pull request for a vulnerability. Include the Lucid version, macOS version, and steps to reproduce.

This is a free project maintained in spare time. We aim to acknowledge a report within **7 days** and to fix confirmed
high-severity issues within **30 days**, and we will credit you in the release notes unless you prefer not to be named.

## Supported versions

Only the latest release receives fixes.

## The privileged helper: what it may and may not do

Lucid can install an optional helper, `LucidHelper`, as a launch daemon (registered with `SMAppService`, approved by the user in
System Settings › Login Items). It runs as **root** only to read sensor data that macOS does not expose to normal apps.

The helper **may**:

- Read hardware sensor values (temperatures, fan speeds, power, GPU/CPU counters) and answer a fixed list of read-only requests.
- Answer only the Lucid app: it checks every XPC caller: the system enforces a code-signing requirement before any message arrives, and the helper also requires that the
  caller runs from the expected path in `/Applications`.

The helper **may not**, and has no code to:

- Run commands, launch programs, or load code or plug-ins.
- Write, delete or move files, or change any system setting (including fan speeds or power limits).
- Open network connections.
- Accept connections from any other process, or accept requests that carry paths, commands or free-form strings. Its whole interface is two read-only calls: `ping` and `sampleAll`.

Auditing this is easy on purpose: the helper is a few hundred lines in `Sources/LucidHelper` and `Sources/LucidHelperKit`, with a read-only test.
Uninstalling the app unregisters it first; to remove it by hand use `scripts/uninstall-helper-sudo.sh`.

## Who can talk to the helper, and what a local attacker can do

The helper accepts a connection only when the system's code-signing requirement `identifier "io.github.bentzi259.lucid"` passes **and**
the client's executable (read through the connection's audit token with `proc_pidpath_audittoken`, so a reused pid cannot lend its path)
is `/Applications/Lucid.app/Contents/MacOS/Lucid`. With ad-hoc signing there is no certificate to pin, and the user who installed the
app owns `/Applications/Lucid.app`. So **malware that already runs as that user can replace the app and talk to the helper**. What it
gets is read-only: the CPU time, memory footprint, energy and disk counters of every process, the same numbers `top` shows to an
administrator. The helper has no call that writes, launches or controls anything. We accept this and document it; with a paid Developer ID the
requirement would also pin the team (`anchor apple generic and certificate leaf[subject.OU] = "<TEAM>"`).

### Hardened runtime and the editable launchd plist (tested)

The launchd plist that starts the helper is a file inside `Lucid.app`, which the user can write to. We tested what that allows on
macOS 26.6.2 in a clean virtual machine (the helper installed and approved in Login Items, then only the embedded plist edited):

| Edit | What macOS did |
|---|---|
| Added `EnvironmentVariables: DYLD_INSERT_LIBRARIES` to the plist (bundle signature then invalid) | While the machine kept running, launchd kept using the job it had loaded: the helper still started and answered, without the new variable (the app's own status check said `notFound` until the app was re-signed ad-hoc; then `enabled` again, **without a new approval**). |
| Same edit, then a reboot | launchd re-read the plist: the variable is in the helper's environment, the helper is **not** asked to be approved again. With the **hardened runtime** (`codesign -o runtime`, which the build script now always uses) dyld ignores it: the injected library did not load. The same helper signed **without** the hardened runtime loaded it as root. |
| Changed `BundleProgram` to another executable inside the app, re-signed, rebooted | launchd re-read the plist but refused to start the new program (exit 78, `EX_CONFIG`). The approved program is pinned, so a plist edit cannot make launchd run other code as root. |

So the hardened runtime is what stops library injection; the plist is *not* protected. As a second layer the helper refuses to start
(exit status 78) when its environment contains any `DYLD_*` or `LD_LIBRARY_PATH` variable (`HelperGuard`), so a tampered plist cannot even try.
**Residual risk:** a user-level attacker can still change other plist keys that launchd honours without a new approval (for example the
helper's arguments or environment values that do not load code, or its mach service list). None of them gives code execution as
root in the tests above, but it is not a guarantee about future macOS versions. If you want a stronger guarantee, build with your own
Developer ID and pin the team in both code requirements.

## What ad-hoc signing means (and does not)

The release zip is **not** signed with an Apple Developer ID and is **not notarised**, because that costs US$99 a year and this project is free.
It is *ad-hoc* signed, which gives it a stable code hash and nothing more. In practice:

- macOS shows an "unidentified developer" warning on first open. You allow it in System Settings › Privacy & Security › *Open Anyway*.
- An ad-hoc signature **does not prove who built the file**. It only detects accidental changes. Do not treat it as authentication.
- To get a trustworthy binary, **build it yourself from source** (`scripts/build-app.sh`), or verify the SHA-256 of the downloaded zip
  against the value published in the GitHub Release and in the CI log of the tagged commit.
- Because there is no Team ID, macOS ties the helper's Login Items approval to the exact helper file. A changed helper needs a new approval,
  and we therefore reuse the same helper binary between releases when the helper code has not changed.

## Problem reports

Automatic problem reports are fixed numbers and labels only and become public GitHub issues through a small relay.
What is sent, how to switch it off and how long it is kept: [docs/PRIVACY.md](docs/PRIVACY.md). The relay's source is in [`relay/`](relay).
