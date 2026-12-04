#!/bin/zsh
# Builds Crate.app into build/dist (leaving a running build/Crate.app alone)
# and zips it for a GitHub release: build/Crate-<version>.zip
set -euo pipefail
cd "$(dirname "$0")/.."
APP=build/dist/Crate.app ./scripts/build-app.sh release
V="$(cat VERSION)"
rm -f "build/Crate-$V.zip"
ditto -c -k --sequesterRsrc --keepParent build/dist/Crate.app "build/Crate-$V.zip"
echo "build/Crate-$V.zip"
