#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export LC_ALL=C TZ=UTC
umask 022
clean() {
  test -z "$(git status --porcelain --untracked-files=all)" || { echo "Commit changes first" >&2; exit 1; }
}
clean
commit=$(git rev-parse HEAD)
version=$(plutil -extract CFBundleShortVersionString raw scripts/Info.plist)
archive=DiskScope-$version-macos-arm64.zip
art=DiskScope-$version.png
echo "$commit • $version build $(plutil -extract CFBundleVersion raw scripts/Info.plist)"
sw_vers
swift --version
xcrun --show-sdk-version
pkgutil --pkg-info com.apple.pkg.CLTools_Executables
uname -m
/usr/bin/zip -v | sed -n '2p'
scripts/package.sh --clean
clean
test "$commit" = "$(git rev-parse HEAD)"
stage=$(mktemp -d "$PWD/.build/archive.XXXXXX")
trap 'rm -rf "$stage"' EXIT
cp -R dist/DiskScope.app "$stage/"
install -m 644 Assets/DiskScope.png "$stage/$art"
(
  cd "$stage"
  cat > expected <<'FILES'
DiskScope.app/Contents/Info.plist
DiskScope.app/Contents/MacOS/DiskScope
DiskScope.app/Contents/Resources/DiskScope.icns
DiskScope.app/Contents/_CodeSignature/CodeResources
FILES
  test -z "$(find DiskScope.app ! -type d ! -type f)"
  find DiskScope.app -type f | sort | diff expected -
  pack() {
    find DiskScope.app -exec touch -t 200001010000 {} +
    /usr/bin/zip -q -X -0 "$1" -@ <expected
  }
  pack "$archive"
  find DiskScope.app -exec touch {} +
  pack repeat.zip
  cmp "$archive" repeat.zip
  unzip -Z1 "$archive" | diff expected -
  unzip -q "$archive" -d extracted
  diff -r DiskScope.app extracted/DiskScope.app
  shasum -a 256 "$archive" "$art" > SHA256SUMS
  shasum -a 256 -c SHA256SUMS
)
scripts/verify.sh "$stage/extracted/DiskScope.app"
mv "$stage/$archive" "$stage/$art" "$stage/SHA256SUMS" dist/
(cd dist && shasum -a 256 -c SHA256SUMS)
