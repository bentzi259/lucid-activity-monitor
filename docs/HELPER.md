# The optional root helper

Lucid works without it. The helper only fills a gap: a normal app cannot read memory, CPU and energy of processes that
belong to other users (WindowServer, `kernel_task`, other system daemons, about 30% of all processes). `proc_pid_rusage`
returns `EPERM` for them. A root daemon can read them. Without the helper those rows show "unavailable" (never 0) and the
sidebar says so in one card, with an **Enable helper** button.

## What it is

- `Sources/LucidHelper`: a daemon on `NSXPCListener(machServiceName:)` (name in `LucidIDs.helperMachService`).
  Two calls only (`LucidHelperProtocol`): `ping` returns `uid=<n> pid=<n> version=<v>`, and `sampleAll` returns a binary-plist
  `HelperSnapshot`. It is read-only: it uses only `proc_listallpids` and `proc_pid_rusage(RUSAGE_INFO_V6)`, takes no arguments,
  opens no files and controls no process. PID 0 (`kernel_task`) is added explicitly. A PID that cannot be read comes back with
  all fields `nil`. CPU time is `(ri_user_time + ri_system_time)` converted with `mach_timebase_info`.
- It exits 30 s after the last client disconnects and launchd starts it again on the next connection, so an idle helper costs
  nothing (about 10 MB resident, no CPU).
- `Sources/LucidHelperKit`: `HelperInstaller` (SMAppService status, register, unregister) and `HelperClient` (one persistent
  `NSXPCConnection` with the `.privileged` option, async calls with a timeout, back-off after failures).
- `Sources/LucidShared/Shared.swift` (`LucidIDs`) holds every identifier. `Resources/Info.plist` and
  `Resources/io.github.bentzi259.lucid.roothelper.plist` are the files that ship; the build script reads its identifiers from
  them and `IdentifierConsistencyTests` checks that all of it agrees. The helper plist has no `KeepAlive` and no `RunAtLoad`:
  the helper starts on demand, and `KeepAlive` would restart it in a loop after every idle exit.
- `Sources/LucidProbe`: a dev tool with another code identifier. The helper must refuse it; that is the test of the client check. Its exit status is the reverse of the usual convention on purpose: **0 = the helper refused (or did not answer), 1 = data was received**.

## Who may talk to the helper

`shouldAcceptNewConnection` applies two checks, and both must pass:

1. A code requirement set with `setCodeSigningRequirement(LucidIDs.clientRequirement)`, evaluated by the system on the
   connection's audit token before any message is delivered. It is `identifier "<bundle id>"`.
2. The client's executable path must be exactly `/Applications/Lucid.app/Contents/MacOS/Lucid`. The path comes from the
   connection's **audit token** (`ClientCheck`), which names one process incarnation and cannot be reused, so there is no
   pid-reuse race. `NSXPCConnection.auditToken` is not public API: if a macOS version stops exposing it, the check falls
   back to the pid and the small race returns (a test notices when the token is missing).

The helper and the app are signed with the **hardened runtime** (`codesign -o runtime`), and the helper refuses to start when `DYLD_*` or
`LD_LIBRARY_PATH` is in its environment (see [SECURITY.md](../SECURITY.md) for the test of an edited launchd plist).

Neither check replaces the other. With ad-hoc signing there is no certificate to pin, so the identifier is public: any code
that signs itself with it passes check 1. Check 2 narrows it to the installed path, but `/Applications` is writable by admin
users, so malware running as an admin could replace the app. The helper is read-only and returns only process numbers that
`top` shows to any admin, so the exposure is information only: there is no write path and no control over any process.

The app registers the helper only when it runs from `/Applications/Lucid.app`; from anywhere else `register()` refuses with
a clear message, because the helper would never answer a client at another path.

## Approval is tied to the helper file

An ad-hoc signed helper has no Team ID, so macOS records the SHA-256 of the helper executable when you approve it in
System Settings > General > Login Items & Extensions. A different helper file is killed by launchd (`Launch Constraint
Violation`, exit 78) while `SMAppService.status` still says `enabled`; unregister and register does not reset it. The app
detects "enabled but no answer" and shows: turn Lucid's helper off and on in Login Items (button: **Open Login Items**).

So: building from source gives a new helper file each time its code or build changes, and that needs one new approval.
Release builds are meant to reuse the previous release's helper binary unless the helper itself changed.
Signing with a paid Developer ID would remove the file-hash coupling; Lucid is free and ad-hoc signed.

## Install, check, remove

- In the app: sidebar card **Enable helper**, then switch Lucid on in Login Items (macOS asks for Touch ID or password).
- Command line, from the installed app (`A=/Applications/Lucid.app/Contents/MacOS/Lucid`):
  `$A --helper-status` prints `notRegistered`, `requiresApproval`, `enabled` or `notFound`. `$A --unregister-helper` removes the registration.
  Registering, pinging and sampling from the command line are diagnostics options (see below).
- Uninstall everything: `./scripts/uninstall.sh`. It unregisters the helper first and then deletes the app (the other order
  leaves a dangling Login Items entry).
- Fallback when SMAppService does not work: `sudo ./scripts/install-helper-sudo.sh` installs the helper as a classic launch daemon
  (`/Library/PrivilegedHelperTools`, `/Library/LaunchDaemons`), started on demand. Remove it with `sudo ./scripts/uninstall-helper-sudo.sh`.
  Unregister the SMAppService entry first: both daemons claim the same mach service, and the install script refuses to run while the app's registration exists.

## Diagnostics switch

The probe options (`--register-helper`, `--helper-ping`, `--helper-sample`, `--helper-compare`, `--engine-check`, `--dead-sim`,
`--open-login-items`) and every `LUCID_*` environment variable are test tooling. They work only when diagnostics are on:
`LUCID_DIAGNOSTICS=1` in the environment, or `defaults write io.github.bentzi259.lucid diagnostics -bool YES`. Debug builds always have
it on. Without it the app removes every `LUCID_*` variable from its own environment at launch and refuses the probe options.
`--dump-capabilities`, `--helper-status` and `--unregister-helper` always work.

## If it breaks

- Status `enabled` but no answer: turn the switch off and on in Login Items. If that does not help, remove and register again:
  `$A --unregister-helper`, then **Enable helper**.
- `spawn failed` with a "not a bundle" or "fullPath is nil" message from `backgroundtaskmanagementd`: the Background Task Management
  record lost its app container. Look with
  `sudo log show --last 1h --predicate 'process == "launchd" OR process == "backgroundtaskmanagementd"' | grep -i lucid`.
  Changing the launchd label (`LucidIDs.helperLabel` and the plist file name together) creates a fresh record without
  `sfltool resetbtm`, which would reset every app's items.

