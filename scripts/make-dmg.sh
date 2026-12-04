#!/bin/zsh
# Wraps build/dist/Crate.app in a drag-to-Applications disk image:
#   scripts/make-dmg.sh <out.dmg>
# Finder lays out the window (icons, background), so the first run may ask
# to let Terminal control Finder.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$1"; VOL="Crate"
# Finder saves the background by volume name, so no other "Crate" disk can be open.
if [[ -e "/Volumes/$VOL" ]]; then echo "Eject the Crate disk in Finder first, then run this again." >&2; exit 1; fi
TMP="$(mktemp -d)"; RW="$TMP/rw.dmg"
mkdir -p "$TMP/src/.background"
ditto build/dist/Crate.app "$TMP/src/Crate.app"
ln -s /Applications "$TMP/src/Applications"
cp Resources/dmg-background.tiff "$TMP/src/.background/background.tiff"
hdiutil create -quiet -srcfolder "$TMP/src" -volname "$VOL" -fs HFS+ -format UDRW -ov "$RW"
ATT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW" | grep /Volumes/)"
DEV="$(echo "$ATT" | awk '{print $1}')"
MNT="$(echo "$ATT" | sed -E 's|^.*(/Volumes/.*)$|\1|')"
# Finder only keeps the background on the second pass, so lay it out twice.
LAYOUT=$(cat <<OSA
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
    set icon size of o to 144
    set text size of o to 13
    set background picture of o to (POSIX file "$MNT/.background/background.tiff" as alias)
    set position of item "Crate.app" of w to {170, 190}
    set position of item "Applications" of w to {470, 190}
  end tell
end tell
OSA
)
SAVE='tell application "Finder" to tell disk "'$VOL'"
close
open
update without registering applications
delay 2
close
end tell'
for pass in 1 2; do osascript -e "$LAYOUT" >/dev/null; osascript -e "$SAVE" >/dev/null; sleep 1; done
chflags hidden "$MNT/.background" 2>/dev/null || true
# Wait for Finder to write the layout before detaching.
for i in {1..40}; do LC_ALL=C /usr/bin/grep -qa backgroundImageAlias "$MNT/.DS_Store" 2>/dev/null && break; sleep 0.5; done
LC_ALL=C /usr/bin/grep -qa backgroundImageAlias "$MNT/.DS_Store" || { echo "Finder didn't save the window background" >&2; hdiutil detach -quiet -force "$DEV"; exit 1; }
rm -rf "$MNT/.fseventsd"
sync
hdiutil detach -quiet "$DEV" || hdiutil detach -quiet -force "$DEV"
rm -f "$OUT"
hdiutil convert -quiet "$RW" -format ULFO -o "$OUT"
rm -rf "$TMP"
echo "$OUT"
