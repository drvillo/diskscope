#!/bin/bash
set -euo pipefail
app=$1
contents=$app/Contents
plist=$contents/Info.plist
exe=$contents/MacOS/DiskScope
plutil -lint "$plist"
expect() {
  test "$(plutil -extract "$1" raw "$plist")" = "$2" || { echo "Invalid $1" >&2; exit 1; }
}
expect CFBundleName DiskScope
expect CFBundleExecutable DiskScope
expect CFBundleIconFile DiskScope.icns
expect CFBundlePackageType APPL
expect CFBundleIdentifier io.github.drvillo.DiskScope
expect CFBundleShortVersionString 0.1.0
expect CFBundleVersion 1
expect LSMinimumSystemVersion 14.0
test "$(stat -f %Lp "$exe")" = 755
for file in "$plist" "$contents/Resources/DiskScope.icns" "$contents/_CodeSignature/CodeResources"; do
  test "$(stat -f %Lp "$file")" = 644
done
test "$(lipo -archs "$exe")" = arm64
otool -l "$exe" | grep -E 'minos 14\.0(\.0)?$'
codesign --verify --strict --verbose=2 "$app"
codesign -dv --verbose=4 "$app" 2>&1 | grep '^Signature=adhoc$'
