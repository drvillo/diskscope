#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product DiskScope
bin="$(swift build -c release --show-bin-path)"
bundle=dist/DiskScope.app
mkdir -p "$bundle/Contents/MacOS"
install -m 755 "$bin/DiskScope" "$bundle/Contents/MacOS/DiskScope"
install -m 644 scripts/Info.plist "$bundle/Contents/Info.plist"
plutil -lint "$bundle/Contents/Info.plist"
codesign --force --sign - "$bundle"
codesign --verify --strict --verbose=2 "$bundle"
