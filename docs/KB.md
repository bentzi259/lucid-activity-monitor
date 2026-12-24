# Knowledge base (KB)

Hand-written explanations of what a process is and why it can use CPU, memory, energy, disk or network. API in `LucidInsight` (no UI): `KB.entry(for: ProcessRecord)`, `KB.entry(for: GroupRecord)` (app groups: the entry of the main executable), `KB.entry(for: ProcessFacts)` (also uses launchd label and bundle id). `ProcessFacts.kbEntry` carries the entry; nothing has to show it.

## Files and loading
- Source of truth: `Resources/KB/*.json` (5 files). Edit these.
- `scripts/gen-kb.sh` embeds them into `Sources/LucidInsight/KBData.swift` (raw string literals). Run it after every edit; a test fails when the two differ.
- Embedded in the binary, so it loads the same way in `swift test`, in the .app (build-app.sh copies only binaries) and in the CLI tools. No resource bundle, nothing at the .app root.
- Proof: `LucidProbe --kb-check [path]` (built into `build-kb/LucidProbe` by build-app.sh) prints the entry count and a lookup. The app binary links the same LucidInsight code and contains the data.

## Schema v1 (* marks fields added after the first draft)
File: `schema_version`, `verified_on {macos, date}`, optional `sources` table (id -> title, publisher, url, license), `entries`.
Entry, required: `id` (unique slug), `match`, `kind`*, `display_name`, `category`, `one_liner`, `what_it_does`, `sources`, `evidence_basis`*, `confidence` (high/medium/low).
Optional: `why_high {cpu, ram, energy, disk, network}` (only where a real cause is known), `is_normal`, `if_stopped`*, `what_to_do[]`, `related[]`, `owner_hint`, `confidence_note`.
- *`kind`: `process` (one named program), `family` (one explanation true for every match), `generic` (bundle-type fallback: any XPC service, app extension, DriverKit extension, system extension).
- *`safe_to_quit` is dropped: quit/kill rules live elsewhere. `if_stopped` says what happens when it stops, only where a source says so. A test rejects "safe to quit/kill" wording.
- *`sources` entries: a table id (`S2`), `man:name(8)`, `plist:/path`, `info:/path`, `path:...` (name or path only, no outside source), or an https URL. A test checks that local man/plist/info citations exist on the Mac.
- *`evidence_basis`: man, plist, info_plist, apple_doc, vendor_doc, measured, first_party, path. A `high` entry cannot rest on `path` alone.
- Dropped `typical_range`, `min_os/max_os` (no measured basis yet); `verified_on` is per file.

## How matching works
`match` keys are alternatives: an entry matches when any key does. Keys: `path` (exact, string or list), `path_regex`, `comm` (process name), `comm_regex`, `launchd_label` and `bundle_id` (only used through `KB.entry(for: ProcessFacts)`), `requires_exists` (extra condition for a `path_regex` hit: one of these paths must exist; `{1}` is capture group 1. Used so "X Helper (Renderer)" is called an Electron helper only when `Electron Framework.framework` sits next to it).
Order: exact path, exact name, then patterns by rank (process, family, generic). Exact paths ignore `/Versions/<x>` folders, cryptex prefixes (`/System/Volumes/Preboot/Cryptexes/...`) and `/Library/Apple`, because the kernel reports resolved paths while launchd plists show symlinked ones. System daemons are matched by exact path, never by name, so a copy named `WindowServer` elsewhere gets no entry (tested). Names alone are used only for command-line tools (node, zsh, sleep...). Lookups are cached per (path, name); regexes compile once.
A pattern entry must be true for every process it matches. `kbWidgetPatternIsTrueForEveryWidgetOnDisk` checks the widget pattern against every matching bundle in the system apps (it caught `ScreenTimeWidgetIntentsExtension`, which is not a widget; the regex now excludes Intents).
Limits: paths are not proof of identity (no code-signature check in the lookup); entries are checked on one macOS version (`verified_on`).

## Sources policy
Own words only, never copied. On-device first: man pages, launchd plists, Info.plist, path and framework names. Then public Apple docs and the sources table (Apple Support, eclecticlight.co, TidBITS: link and paraphrase). Developer-doc URLs for the generic/family entries are not re-fetched on every change. If unsure, leave the claim out and set `confidence: low`. `why_high` only with a known cause. Man pages that are only a placeholder are not cited as a description.

## Coverage measured (example: one Mac, macOS 26)
`SCRATCH=.build-kb ./scripts/test.sh --filter kb` prints:
`KB-COVERAGE 666 of 677 processes = 98.4%`, unique executables 460 of 471 = 97.7%; 95.8% without the generic fallbacks. 440 entries: 413 process, 23 family, 4 generic; confidence high 227, medium 121, low 92. Full lookup pass over all processes: about 9-11 ms the first time, about 1 ms repeated.
Honest caveat: the entries were written from the processes running here. The first run, before the second round of additions, scored 88.2% on a list that included processes not seen while writing. Another Mac will score lower until more entries are added.

## Add an entry
1. Find the process in the inspector or from the uncovered list printed by the coverage test.
2. Read `man <name>`, the launchd plist (`/System/Library/Launch*/`), the Info.plist.
3. Add the object to a file in `Resources/KB/` (copy a neighbour). Put only what a source supports; add the man/plist source; choose confidence honestly.
4. `./scripts/gen-kb.sh`, then `SCRATCH=.build-kb ./scripts/test.sh`. Add a match test for it if it is important.
After a macOS update, run the tests: missing local sources and the coverage list are the to-review list.

## Where the app shows it

- Table: the grey second line of a process row is the entry's one_liner, unless the process has a working folder
  other than "/" (for tools such as node or python the folder says more). App rows keep "App · N processes".
- Inspector: the line under the name is the one_liner; then WHAT IT DOES, WHY IT USES THIS MUCH … (only for what the
  process or app uses a lot of when it is selected: memory >= 300 MB, CPU >= 0.25 cores, energy >= 1 W, disk >= 1 MB/s,
  network >= 256 KB/s), IS THIS NORMAL?, WHAT YOU CAN DO, IF IT STOPS, a low-confidence note, SOURCES (published pages,
  manual pages, launchd and Info.plist files; internal "path:" tags are not shown). For an app, the entry of its main
  executable is used, never the one of the process the facts came from.

