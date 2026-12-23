#!/bin/zsh
# Removes Lucid from this Mac. Order matters: the helper is unregistered BEFORE the app is deleted,
# otherwise macOS keeps a dangling Login Items entry for a helper that no longer exists.
#   ./scripts/uninstall.sh            app, helper registration, preferences, caches
#   KEEP_DATA=1 ./scripts/uninstall.sh   keep preferences and the battery history
# The sudo-installed helper (scripts/install-helper-sudo.sh), if you used it, is removed with:
#   sudo ./scripts/uninstall-helper-sudo.sh
set -uo pipefail
APP=/Applications/Lucid.app
ID=io.github.bentzi259.lucid
if [[ -x $APP/Contents/MacOS/Lucid ]]; then
  # 1. Unregister the helper through the app (SMAppService needs the bundle). Quit the app first.
  osascript -e 'tell application "Lucid" to quit' 2>/dev/null || true
  "$APP/Contents/MacOS/Lucid" --unregister-helper || echo "warning: could not unregister the helper; remove it in System Settings > General > Login Items & Extensions"
  hstatus=$("$APP/Contents/MacOS/Lucid" --helper-status 2>/dev/null)
  echo "helper status after unregister: $hstatus"
fi
# 2. Only now delete the app.
rm -rf "$APP"
if [[ "${KEEP_DATA:-0}" != 1 ]]; then
  defaults delete $ID 2>/dev/null || true
  rm -f "$HOME/Library/Preferences/$ID.plist"
  rm -rf "$HOME/Library/Application Support/Lucid" "$HOME/Library/Caches/$ID" "$HOME/Library/Caches/Lucid"
fi
echo "Lucid removed."
