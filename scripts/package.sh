#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export LC_ALL=C TZ=UTC
umask 022
mkdir -p dist .build
stage=$(mktemp -d "$PWD/.build/package.XXXXXX")
trap 'rm -rf "$stage"' EXIT
flags=(-c release --product DiskScope --arch arm64)
if [[ ${1:-} == --clean ]]; then
  scratch=$PWD/.build/release-arm64
  mkdir "$scratch"
  trap 'rm -rf "$stage" "$scratch"' EXIT
  flags+=(--scratch-path "$scratch")
fi
swift build "${flags[@]}"
bin=$(swift build "${flags[@]}" --show-bin-path)
app=$stage/DiskScope.app
contents=$app/Contents
icons=$stage/DiskScope.iconset
mkdir -p "$contents/MacOS" "$contents/Resources" "$icons"
install -m 755 "$bin/DiskScope" "$contents/MacOS/DiskScope"
install -m 644 scripts/Info.plist "$contents/Info.plist"
for n in 16 32 128 256 512; do
  for scale in 1 2; do
    suffix=
    if [[ $scale == 2 ]]; then suffix=@2x; fi
    size=$((n * scale))
    sips -z "$size" "$size" Assets/DiskScope.png --out "$icons/icon_${n}x$n$suffix.png" >/dev/null
  done
done
icon=$contents/Resources/DiskScope.icns
iconutil -c icns "$icons" -o "$icon"
chmod 644 "$icon"
iconutil -c iconset "$icon" -o "$stage/check.iconset"
for input in "$icons"/*.png; do
  output=$stage/check.iconset/$(basename "$input")
  diff <(sips -g pixelHeight -g pixelWidth "$input" | tail -2) <(sips -g pixelHeight -g pixelWidth "$output" | tail -2)
done
codesign --force --sign - --timestamp=none "$app"
scripts/verify.sh "$app"
if [[ -e dist/DiskScope.app ]]; then mv dist/DiskScope.app "$stage/previous.app"; fi
mv "$app" dist/
