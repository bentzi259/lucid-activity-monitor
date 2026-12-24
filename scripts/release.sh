#!/bin/zsh
# Builds the release app and packs builds.noindex/release/Lucid-<version>.dmg (drag-to-Applications window) and
# Lucid-<version>.zip (for scripts/install.sh), each with a .sha256.
#   NODMG=1   skip the disk image
#   OUT=build-x   build folder under builds.noindex/ (default build); other variables go to build-app.sh
set -euo pipefail
cd "${0:A:h}/.."
VER=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
OUT=${OUT:-build}
CONFIG=release ./scripts/build-app.sh
mkdir -p builds.noindex/release
# Nothing that ships may name the builder's home folder (compilers embed build paths).
if LC_ALL=C grep -rlaF "$HOME/" "builds.noindex/$OUT/Lucid.app"; then echo "ERROR: the files above contain $HOME"; exit 1; fi
ZIP=builds.noindex/release/Lucid-$VER.zip
rm -f "$ZIP" "$ZIP.sha256"
ditto -c -k --keepParent "builds.noindex/$OUT/Lucid.app" "$ZIP"
(cd builds.noindex/release && shasum -a 256 "Lucid-$VER.zip" > "Lucid-$VER.zip.sha256")
echo "release: $ZIP"
cat "$ZIP.sha256"

[[ "${NODMG:-0}" == 1 ]] && exit 0
# Disk image: Lucid.app next to an Applications link over a background with an arrow. Finder writes the window
# layout into the image's .DS_Store once (the first run asks to let the terminal control Finder); it is saved as
# Resources/DMG/DS_Store and copied into every later image, so later builds need no Finder.
DMG=builds.noindex/release/Lucid-$VER.dmg
RW=/private/tmp/lucid-release/Lucid.dmg   # a neutral path: the layout records where the image was built
mkdir -p "${RW:h}"
rm -f "$DMG" "$DMG.sha256" "$RW"
hdiutil detach /Volumes/Lucid -quiet 2>/dev/null || true
hdiutil create -quiet -size 80m -fs HFS+ -volname Lucid "$RW"
MNT=$(hdiutil attach -noautoopen "$RW" | awk -F'\t' '/\/Volumes\//{print $NF}')
ditto "builds.noindex/$OUT/Lucid.app" "$MNT/Lucid.app"
ln -s /Applications "$MNT/Applications"
mkdir "$MNT/.background"
tiffutil -cathidpicheck Resources/DMG/background.png Resources/DMG/background@2x.png -out "$MNT/.background/background.tiff" 2>/dev/null
finder_layout() { osascript <<OSA
tell application "Finder"
  tell disk "Lucid"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 840, 548}
    set o to the icon view options of container window
    set arrangement of o to not arranged
    set icon size of o to 112
    set text size of o to 13
    set background picture of o to file ".background:background.tiff"
    set position of item "Lucid.app" of container window to {170, 200}
    set position of item "Applications" of container window to {470, 200}
    close
    open
    update without registering applications
    delay 1
    close
  end tell
end tell
OSA
}
if [[ -f Resources/DMG/DS_Store && "${DMG_LAYOUT:-0}" != 1 ]]; then
  cp Resources/DMG/DS_Store "$MNT/.DS_Store"   # the saved window layout (DMG_LAYOUT=1 asks Finder to make it again)
elif finder_layout; then
  cp "$MNT/.DS_Store" Resources/DMG/DS_Store && echo "saved the window layout to Resources/DMG/DS_Store"
else
  echo "warning: Finder layout not set (the image still works, with a plain window)"
fi
SetFile -a V "$MNT/.background" 2>/dev/null || chflags hidden "$MNT/.background"
sync
hdiutil detach "$MNT" -quiet
hdiutil convert -quiet "$RW" -format UDZO -imagekey zlib-level=9 -o "$DMG"
rm -f "$RW"
(cd builds.noindex/release && shasum -a 256 "Lucid-$VER.dmg" > "Lucid-$VER.dmg.sha256")
echo "release: $DMG"
cat "$DMG.sha256"
