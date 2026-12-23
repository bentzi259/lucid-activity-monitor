# vmrunner — clean-macOS test VM for Lucid

Tiny CLI on Apple's **Virtualization.framework only** (no UTM/tart/Homebrew). It creates a clean macOS 26 VM so the release gate can test Lucid exactly as a new user would get it. Standalone SwiftPM package: not part of the main Lucid build. VM bundles live in `~/LucidVMs/<name>/` (default name `lucid-test`), never in the repo.

Defaults: 4 CPUs, 8 GB RAM, 64 GB sparse disk, one 1920x1200 display, NAT network.

## Build

```sh
tools/vmrunner/build.sh     # swift build -c release + ad-hoc codesign with com.apple.security.virtualization
alias vmrunner="$PWD/tools/vmrunner/.build/arm64-apple-macosx/release/vmrunner"
```

## One-time setup (fully automatic, no person)

```sh
vmrunner install             # downloads the ~20 GB restore image into the bundle, installs macOS (~1 h)
tools/vmrunner/provision.sh  # drives Setup Assistant with synthesized keys/clicks, creates user tester/tester,
                             # enables SSH (key ~/LucidVMs/ssh/id_ed25519), passwordless sudo, auto-login, no sleep/lock
vmrunner snapshot clean      # after the guest has shut down
```

How it works: `vmrunner run --background` hosts the VM window behind all other windows (no focus steal) and opens a control socket
(`~/LucidVMs/<vm>/control.sock`). `vmrunner screenshot|click|type|key` post NSEvents to the VM view / capture the window; screenshots go to
`~/LucidVMs/shots/`. `provision.sh` was written by walking the real macOS 26.6.2 screens and reading the PNGs; if Apple changes a screen,
take a screenshot, adjust the coordinates, re-run. A `setup-done` snapshot (Setup Assistant finished, nothing else) is also kept.

## Everyday use (all verified end to end)

```sh
V=tools/vmrunner/.build/arm64-apple-macosx/release/vmrunner
$V restore clean                      # always start from the clean snapshot (VM must be stopped)
$V run --headless &                   # boot without a window (4 CPUs / 8 GB). Use `--background` instead to also allow screenshots/clicks
$V wait-ssh                           # waits until sshd answers, prints the guest IP (found via the stable MAC in /var/db/dhcpd_leases)
$V ip                                 # just the IP
$V ssh 'sw_vers; whoami; sudo -n true && echo sudo-ok'    # user tester, key auth, passwordless sudo
$V scp ./Lucid.zip :/Users/tester/Downloads/               # host -> guest   (":" prefix = guest path)
$V scp :/Users/tester/out.log ./                           # guest -> host
$V ssh 'sudo shutdown -h now'         # clean guest shutdown (or `$V stop`: graceful, forced after 30 s)
$V restore clean                      # throw everything away again
```

Plain ssh also works: `ssh -i ~/LucidVMs/ssh/id_ed25519 -o IdentitiesOnly=yes tester@$($V ip)`. GUI actions in the guest (System Settings, Gatekeeper
"Open Anyway") run with `--background` plus `$V click x y` / `$V type ...` / `$V key cmd+shift+g` / `$V screenshot out.png`; read the PNG to find coordinates.

Other: `vmrunner share <folder>` (VirtioFS at `/Volumes/My Shared Files`, applies on next run), `vmrunner list`. Every command takes `--name <vm>`. Run only one VM at a time (the host overheats).

## Release-gate test script (outline, to be automated later)

Start from `vmrunner restore clean && vmrunner run`, then in the guest:

1. Copy `Lucid.zip` from `/Volumes/My Shared Files` to `~/Downloads` and unzip.
2. Simulate a browser download: `xattr -w com.apple.quarantine "0083;$(printf %x $(date +%s));Safari;" Lucid.app`.
3. Open it; Gatekeeper blocks (ad-hoc / not notarized) → System Settings ▸ Privacy & Security ▸ **Open Anyway**.
4. Move to `/Applications`, launch.
5. Approve the helper in System Settings ▸ General ▸ **Login Items & Extensions**.
6. Check the helper answers (app shows live data / helper connection status).
7. Update flow: install the next build over the old one; confirm helper and settings survive.
8. Uninstall: remove app and helper; confirm no leftovers (Login Items entry, launch daemon, app support files).
9. `vmrunner restore clean` so the next run starts clean.

A VM has no SMC, fans or battery, so every run also exercises the **no-sensor path** (the app must degrade gracefully, not crash or show empty/garbage values).

## Notes

- Needs the entitlement; always run the binary produced by `build.sh`.
- The guest's macOS version is the latest restore image supported by the host (`install --ipsw <file>` to pin another).
