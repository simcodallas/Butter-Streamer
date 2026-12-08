#!/usr/bin/env bash
# Bundle libmp3lame/libopus into the app, ad-hoc sign it, and produce a zip and a DMG.
# Usage: scripts/package-macos.sh path/to/ButterStreamer.app out-dir
set -euo pipefail
SRC_APP="$1"
OUT="$2"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
WORK="$(mktemp -d)"
APP="$OUT/ButterStreamer.app"
rm -rf "$APP"
ditto "$SRC_APP" "$APP"
FW="$APP/Contents/Frameworks"
mkdir -p "$FW"

APP_ARCHS="$(lipo -archs "$APP/Contents/MacOS/ButterStreamer")"
echo "App architectures: $APP_ARCHS"

# Try to get the Intel bottle too so the codecs are universal like the app.
intel_dylib() {
  local formula="$1" lib="$2" tag tarball
  for tag in sequoia sonoma ventura; do
    brew fetch --force-bottle --bottle-tag="$tag" "$formula" >/dev/null 2>&1 || continue
    tarball="$(brew --cache --force-bottle --bottle-tag="$tag" "$formula" 2>/dev/null || true)"
    if [ -n "$tarball" ] && [ -f "$tarball" ]; then
      mkdir -p "$WORK/$formula-x86"
      tar -xzf "$tarball" -C "$WORK/$formula-x86"
      local found
      found="$(find "$WORK/$formula-x86" -name "$lib" -type f | head -1)"
      if [ -n "$found" ] && lipo -archs "$found" | grep -q x86_64; then
        echo "$found"
        return 0
      fi
    fi
  done
  return 1
}

for pair in "lame:libmp3lame.0.dylib" "opus:libopus.0.dylib"; do
  formula="${pair%%:*}"
  lib="${pair##*:}"
  native="$(brew --prefix "$formula")/lib/$lib"
  native="$(python3 -c 'import os,sys;print(os.path.realpath(sys.argv[1]))' "$native")"
  dest="$FW/$lib"
  if [[ "$APP_ARCHS" == *x86_64* ]] && [[ "$(lipo -archs "$native")" != *x86_64* ]] && intel="$(intel_dylib "$formula" "$lib")"; then
    lipo -create "$native" "$intel" -output "$dest"
  else
    cp "$native" "$dest"
  fi
  chmod u+w "$dest"
  install_name_tool -id "@rpath/$lib" "$dest"
  echo "$lib architectures: $(lipo -archs "$dest")"
done

# The app loads codecs with dlopen from Contents/Frameworks; make sure nothing points at Homebrew.
fail=0
while IFS= read -r -d '' f; do
  if file "$f" | grep -q 'Mach-O'; then
    echo "== $f"
    otool -L "$f"
    if otool -L "$f" | tail -n +2 | grep -E '/opt/homebrew|/usr/local'; then
      echo "ERROR: $f still links to a Homebrew path" >&2
      fail=1
    fi
  fi
done < <(find "$APP" -type f -print0)
[ "$fail" = 0 ]

# Ad-hoc sign: libraries first, then the app with its entitlements.
for d in "$FW"/*.dylib; do
  codesign --force --sign - --timestamp=none "$d"
done
codesign --force --sign - --timestamp=none \
  --entitlements "$ROOT/App/macOS/ButterStreamer.entitlements" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -dv "$APP" 2>&1 | grep -E 'Identifier|Signature|flags'

rm -f "$OUT/ButterStreamer-macOS.zip" "$OUT/ButterStreamer-macOS.dmg"
ditto -c -k --keepParent "$APP" "$OUT/ButterStreamer-macOS.zip"

mkdir -p "$WORK/dmg"
ditto "$APP" "$WORK/dmg/ButterStreamer.app"
ln -s /Applications "$WORK/dmg/Applications"
hdiutil create -volname "Butter Streamer" -srcfolder "$WORK/dmg" -ov -format UDZO "$OUT/ButterStreamer-macOS.dmg"

# Re-check what actually ships in the zip.
mkdir -p "$WORK/check"
ditto -x -k "$OUT/ButterStreamer-macOS.zip" "$WORK/check"
codesign --verify --deep --strict "$WORK/check/ButterStreamer.app"
ls -l "$OUT"
