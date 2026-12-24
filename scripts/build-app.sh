#!/bin/zsh
# Builds builds.noindex/build/Lucid.app (app + embedded root helper) and signs it ad-hoc with the hardened runtime.
# Test builds live under builds.noindex/: Spotlight skips folders named *.noindex, so only /Applications shows up.
#   SCRATCH=.build-x   SwiftPM build folder (use one per parallel worker)
#   CONFIG=debug       default release
#   SIGN_ID="name"     signing identity; default "-" (ad-hoc). The app and the helper are always signed with `-o runtime`
#                      (hardened runtime): dyld then ignores DYLD_* variables for the root helper (see SECURITY.md).
#   OUT=build-x        output folder under builds.noindex/ (default build)
#   INSTALL=1          also copy the app to /Applications (replaces an installed Lucid.app)
# The helper is always built from source. macOS ties the Login Items approval to the helper file's checksum
# (an ad-hoc build has no Team ID), so a helper that changed needs to be approved again in
# System Settings > General > Login Items & Extensions.
# Identifiers are read from the two plists that ship, never typed here; IdentifierConsistencyTests checks
# that they agree with Sources/LucidShared/Shared.swift.
set -euo pipefail
cd "${0:A:h}/.."
SCRATCH=${SCRATCH:-.build}
CONFIG=${CONFIG:-release}
SIGN_ID=${SIGN_ID:--}
INFO=Resources/Info.plist
APP_ID=$(plutil -extract CFBundleIdentifier raw "$INFO")
APP_EXE=$(plutil -extract CFBundleExecutable raw "$INFO")
HELPER_PLIST=(Resources/*.roothelper.plist)
[[ ${#HELPER_PLIST} -eq 1 ]] || { echo "ERROR: expected exactly one Resources/*.roothelper.plist"; exit 1; }
HELPER_BIN=$(plutil -extract BundleProgram raw "${HELPER_PLIST[1]}")   # Contents/MacOS/LucidHelper
HELPER_ID=$(plutil -extract MachServices xml1 -o - "${HELPER_PLIST[1]}" | sed -n 's/.*<key>\(.*\)<\/key>.*/\1/p' | head -1)
PROBE_ID=$APP_ID.probe
for p in $APP_EXE LucidHelper LucidProbe; do
  swift build -c "$CONFIG" --scratch-path "$SCRATCH" --product "$p"
done
BIN=$(swift build -c "$CONFIG" --scratch-path "$SCRATCH" --show-bin-path)
OUTDIR=builds.noindex/${OUT:-build}
APP=$OUTDIR/$APP_EXE.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Library/LaunchDaemons" "$APP/Contents/Resources"
cp "$BIN/$APP_EXE" "$APP/Contents/MacOS/"
cp "$BIN/LucidHelper" "$APP/$HELPER_BIN"
# Drop debug-map entries: they hold absolute build paths (the builder's home folder) that must not ship.
strip -S "$APP/Contents/MacOS/$APP_EXE" "$APP/$HELPER_BIN"
codesign -f -o runtime -s "$SIGN_ID" -i "$HELPER_ID" "$APP/$HELPER_BIN"
echo "helper: built $(shasum -a 256 "$APP/$HELPER_BIN" | cut -c1-16) (a changed helper needs approval in Login Items again)"
cp "$INFO" "$APP/Contents/"
cp Resources/AppIcon/AppIcon.icns "$APP/Contents/Resources/"   # made by Resources/AppIcon/make_icon.py
cp "${HELPER_PLIST[1]}" "$APP/Contents/Library/LaunchDaemons/"
# Apple silicon only: refuse to ship anything but a single arm64 slice (never universal).
[[ "$(lipo -archs "$APP/Contents/MacOS/$APP_EXE")" == "arm64" ]] || { echo "ERROR: app binary is not arm64 only"; exit 1; }
codesign -f -o runtime -s "$SIGN_ID" -i "$APP_ID" "$APP"
codesign --verify --deep --strict "$APP"
# The probe is NOT part of the app: it has another identifier on purpose (the helper must refuse it).
cp "$BIN/LucidProbe" "$OUTDIR/LucidProbe"
codesign -f -s "$SIGN_ID" -i "$PROBE_ID" "$OUTDIR/LucidProbe"
echo "built $APP"
if [[ "${INSTALL:-0}" == 1 ]]; then
  # Quit the running app first, as uninstall.sh does: a deleted bundle under a running app breaks it.
  osascript -e 'tell application "Lucid" to quit' 2>/dev/null || true
  sleep 1
  echo "note: if the helper changed, macOS asks for approval again in System Settings > General > Login Items & Extensions"
  rm -rf "/Applications/$APP_EXE.app"
  cp -R "$APP" /Applications/
  echo "installed /Applications/$APP_EXE.app"
fi
