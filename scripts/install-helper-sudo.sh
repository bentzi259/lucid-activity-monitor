#!/bin/zsh
# Fallback installer for the root helper when SMAppService does not work.
# Run ONCE by hand:   sudo ./scripts/install-helper-sudo.sh [path-to-LucidHelper]
# Default helper binary: /Applications/Lucid.app/Contents/MacOS/LucidHelper
# Environment: PLIST_ONLY=<file> writes the generated plist there and exits (used for lint tests; no root needed).
set -euo pipefail
LABEL=io.github.bentzi259.lucid.helper
SRC=${1:-/Applications/Lucid.app/Contents/MacOS/LucidHelper}
DEST=/Library/PrivilegedHelperTools/$LABEL
PLIST=/Library/LaunchDaemons/$LABEL.plist

gen_plist() {
cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$LABEL</string>
	<key>Program</key><string>$DEST</string>
	<key>MachServices</key>
	<dict>
		<key>$LABEL</key><true/>
	</dict>
	<!-- No RunAtLoad/KeepAlive: launchd starts the helper when the app connects. The helper exits after 30 s
	     without a client, and KeepAlive would restart it at once, forever. -->
</dict>
</plist>
EOF
}

if [[ -n "${PLIST_ONLY:-}" ]]; then gen_plist > "$PLIST_ONLY"; echo "wrote $PLIST_ONLY"; exit 0; fi

if [[ $EUID -ne 0 ]]; then echo "run with sudo" >&2; exit 1; fi
[[ -f "$SRC" ]] || { echo "helper binary not found: $SRC" >&2; exit 1; }

# The SMAppService daemon (label ...roothelper) claims the same MachService. With both installed launchd refuses one,
# or the old copy answers. Refuse when the app has registered its own.
if launchctl print system/io.github.bentzi259.lucid.roothelper >/dev/null 2>&1; then
  echo "The helper is already registered through the app (Login Items). Remove that first:" >&2
  echo "  /Applications/Lucid.app/Contents/MacOS/Lucid --unregister-helper" >&2
  exit 1
fi

# If a previous copy is loaded, unload it first (ignore errors when it is not loaded).
launchctl bootout system/$LABEL 2>/dev/null || true
mkdir -p /Library/PrivilegedHelperTools
install -m 755 -o root -g wheel "$SRC" "$DEST"
gen_plist > "$PLIST"
chown root:wheel "$PLIST"; chmod 644 "$PLIST"
plutil -lint "$PLIST"
launchctl bootstrap system "$PLIST"
launchctl enable system/$LABEL
echo "installed. Check:  launchctl print system/$LABEL | head -20"
