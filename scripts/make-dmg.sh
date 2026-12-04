#!/bin/zsh
# Wraps build/dist/Crate.app in a drag-to-Applications disk image:
#   scripts/make-dmg.sh <out.dmg>
# Finder lays out the window (icons, background), so the first run may ask
# to let Terminal control Finder.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$1"; VOL="Crate"
TMP="$(mktemp -d)"; RW="$TMP/rw.dmg"
mkdir -p "$TMP/src/.background"
ditto build/dist/Crate.app "$TMP/src/Crate.app"
ln -s /Applications "$TMP/src/Applications"
cp Resources/dmg-background.tiff "$TMP/src/.background/background.tiff"
hdiutil create -quiet -srcfolder "$TMP/src" -volname "$VOL" -fs APFS -format UDRW -ov "$RW"
DEV="$(hdiutil attach -readwrite -noverify -noautoopen "$RW" | awk '/Apple_APFS|\/Volumes\//{d=$1} END{print d}')"
MNT="/Volumes/$VOL"
osascript <<OSA
tell application "Finder"
  tell disk "$VOL"
    open
    set w to container window
    set current view of w to icon view
    set toolbar visible of w to false
    set statusbar visible of w to false
    set bounds of w to {200, 120, 840, 548}
    set o to icon view options of w
    set arrangement of o to not arranged
    set icon size of o to 128
    set text size of o to 13
    set background picture of o to file ".background:background.tiff"
    set position of item "Crate.app" of w to {170, 190}
    set position of item "Applications" of w to {470, 190}
    update without registering applications
    delay 1
    close
  end tell
end tell
OSA
chflags hidden "$MNT/.background" 2>/dev/null || true
sync
hdiutil detach -quiet "$DEV" || hdiutil detach -quiet -force "$DEV"
rm -f "$OUT"
hdiutil convert -quiet "$RW" -format ULFO -o "$OUT"
rm -rf "$TMP"
echo "$OUT"
