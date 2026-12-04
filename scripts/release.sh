#!/bin/zsh
# Builds Crate.app into build/dist (leaving a running build/Crate.app alone),
# makes the drag-to-Applications disk image people download, and the zip +
# Sparkle appcast that installed copies update from:
#   build/release/Crate-<version>.dmg, Crate-<version>.zip, appcast.xml
# Upload all three to the release (gh release create vX.Y.Z build/release/*).
# Signing uses the EdDSA key "crate-mac" in your login Keychain.
set -euo pipefail
cd "$(dirname "$0")/.."
SPARKLE=2.10.1
SHA=1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
TOOLS=build/sparkle-tools/bin
if [[ ! -x $TOOLS/generate_appcast ]]; then
  mkdir -p build/sparkle-tools
  curl -fsSL -o build/sparkle-tools/s.tar.xz "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE/Sparkle-$SPARKLE.tar.xz"
  echo "$SHA  build/sparkle-tools/s.tar.xz" | shasum -a 256 -c -
  tar -xf build/sparkle-tools/s.tar.xz -C build/sparkle-tools ./bin
fi

APP=build/dist/Crate.app ./scripts/build-app.sh release
V="$(cat VERSION)"
rm -rf build/release && mkdir -p build/release
ditto -c -k --sequesterRsrc --keepParent build/dist/Crate.app "build/release/Crate-$V.zip"
$TOOLS/generate_appcast --account crate-mac \
  --download-url-prefix "https://github.com/mcrisner/crate-mac/releases/download/v$V/" \
  --link "https://github.com/mcrisner/crate-mac/releases" build/release
./scripts/make-dmg.sh "build/release/Crate-$V.dmg" >/dev/null
ls build/release
