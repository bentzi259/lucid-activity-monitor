#!/bin/zsh
# Removes the sudo-installed root helper. Run:  sudo ./scripts/uninstall-helper-sudo.sh
set -euo pipefail
LABEL=io.github.bentzi259.lucid.helper
if [[ $EUID -ne 0 ]]; then echo "run with sudo" >&2; exit 1; fi
launchctl bootout system/$LABEL 2>/dev/null || echo "(was not loaded)"
rm -f "/Library/LaunchDaemons/$LABEL.plist" "/Library/PrivilegedHelperTools/$LABEL"
echo "removed $LABEL"
