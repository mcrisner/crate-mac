#!/bin/zsh
# Builds Crate.app (release, Apple Silicon) with ad-hoc signing into ./build.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

CONFIG="${1:-release}"
swift build -c "$CONFIG" --arch arm64 --product Crate
BINDIR="$(swift build -c "$CONFIG" --arch arm64 --show-bin-path)"
BIN="$BINDIR/Crate"

APP="${APP:-build/Crate.app}"
mkdir -p "$(dirname "$APP")"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Crate"
# Sparkle (in-app updates). ditto keeps the framework's symlinks.
mkdir -p "$APP/Contents/Frameworks"
ditto "$BINDIR/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Compile the Icon Composer icon into Assets.car (native Liquid Glass icon on macOS 26+;
# actool also writes an AppIcon.icns for older systems, replacing the fallback above).
xcrun actool --compile "$APP/Contents/Resources" --platform macosx --minimum-deployment-target 15.0 \
  --app-icon AppIcon --output-partial-info-plist build/AppIcon-partial.plist \
  --output-format human-readable-text Resources/AppIcon.icon >/dev/null

VERSION="${VERSION_OVERRIDE:-$(cat VERSION)}"
BUILD="${BUILD_OVERRIDE:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Crate</string>
  <key>CFBundleDisplayName</key><string>Crate</string>
  <key>CFBundleIdentifier</key><string>com.mcrisner.crate</string>
  <key>CFBundleExecutable</key><string>Crate</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD}</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>SUFeedURL</key><string>${FEED_URL:-https://github.com/mcrisner/crate-mac/releases/latest/download/appcast.xml}</string>
  <key>SUPublicEDKey</key><string>irUdEgRfCkfK44fsk2fnsvf8lceN3kAy5tKGuivar2w=</string>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUScheduledCheckInterval</key><integer>86400</integer>
</dict>
</plist>
PLIST

# Ad-hoc signing, inside out: Sparkle's helpers, the framework, then the app.
F="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
for x in "$F"/XPCServices/*.xpc "$F/Autoupdate" "$F/Updater.app" "$APP/Contents/Frameworks/Sparkle.framework"; do
  codesign --force --sign - --timestamp=none "$x"
done
codesign --force --sign - --timestamp=none "$APP"
echo "Built $APP"
