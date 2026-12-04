#!/bin/zsh
# Builds Crate.app and zips it for a GitHub release: build/Crate-<version>.zip
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/build-app.sh release
V="$(cat VERSION)"
rm -f "build/Crate-$V.zip"
ditto -c -k --sequesterRsrc --keepParent build/Crate.app "build/Crate-$V.zip"
echo "build/Crate-$V.zip"
