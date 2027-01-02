#!/usr/bin/env bash
# Bundle libmp3lame/libopus into the app, sign it, and produce a zip and a DMG.
# Usage: scripts/package-macos.sh path/to/ButterStreamer.app out-dir codecs-dir
set -euo pipefail
SRC_APP="$1"
OUT="$2"
CODECS="$(cd "$3" && pwd)"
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

# Codecs come from scripts/build-codecs-macos.sh: universal, macOS 13+, no Homebrew links.
for lib in libmp3lame.0.dylib libopus.0.dylib; do
  cp "$CODECS/$lib" "$FW/$lib"
  chmod u+w "$FW/$lib"
  install_name_tool -id "@rpath/$lib" "$FW/$lib"
  for arch in $APP_ARCHS; do
    lipo -archs "$FW/$lib" | grep -qw "$arch" || { echo "ERROR: $lib lacks $arch" >&2; exit 1; }
  done
  echo "$lib architectures: $(lipo -archs "$FW/$lib")"
done
mkdir -p "$APP/Contents/Resources/Licenses"
cp "$CODECS"/*-COPYING.txt "$APP/Contents/Resources/Licenses/" 2>/dev/null || true
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$APP/Contents/Resources/Licenses/" 2>/dev/null || true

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

# Sign libraries first, then the app with its entitlements.
# CI sets BUTTER_SIGNING_IDENTITY to the stable self-signed certificate.
# Local builds and forks without that certificate fall back to ad-hoc signing.
SIGN_ID="${BUTTER_SIGNING_IDENTITY:--}"
SIGN_ARGS=(--force --sign "$SIGN_ID" --timestamp=none)
if [ -n "${BUTTER_SIGNING_KEYCHAIN:-}" ] && [ "$SIGN_ID" != "-" ]; then
  SIGN_ARGS+=(--keychain "$BUTTER_SIGNING_KEYCHAIN")
fi
for d in "$FW"/*.dylib; do
  codesign "${SIGN_ARGS[@]}" "$d"
done
APP_ARGS=("${SIGN_ARGS[@]}")
if [ "$SIGN_ID" != "-" ]; then
  BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")"
  APP_ARGS+=("--requirements" "=designated => identifier \"$BUNDLE_ID\" and certificate leaf = H\"$SIGN_ID\"")
fi
codesign "${APP_ARGS[@]}" --entitlements "$ROOT/App/macOS/ButterStreamer.entitlements" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -dv "$APP" 2>&1 | grep -E 'Identifier|Signature|Authority|flags' || true
codesign -d -r- "$APP" 2>&1 | sed -n '/designated/p' > "$OUT/designated-requirement.txt"
cat "$OUT/designated-requirement.txt"

# The signed codecs must load and expose the symbols the app resolves with dlsym.
python3 - "$FW" <<'PY'
import ctypes, sys
fw = sys.argv[1]
lame = ctypes.CDLL(fw + "/libmp3lame.0.dylib")
lame.lame_init.restype = ctypes.c_void_p
lame.get_lame_version.restype = ctypes.c_char_p
assert lame.lame_init(), "lame_init returned NULL"
for name in ["lame_set_in_samplerate", "lame_set_num_channels", "lame_set_brate", "lame_set_quality",
             "lame_set_mode", "lame_set_bWriteVbrTag", "lame_init_params", "lame_encode_buffer_interleaved",
             "lame_encode_buffer", "lame_encode_flush", "lame_close"]:
    getattr(lame, name)
opus = ctypes.CDLL(fw + "/libopus.0.dylib")
opus.opus_get_version_string.restype = ctypes.c_char_p
for name in ["opus_encoder_create", "opus_encode", "opus_encoder_destroy"]:
    getattr(opus, name)
print("LAME", lame.get_lame_version().decode(), "/", opus.opus_get_version_string().decode(), "load OK")
PY
for d in "$FW"/*.dylib; do
  for arch in $APP_ARCHS; do
    nm -arch "$arch" -gU "$d" | grep -qE ' _(lame_init|opus_encoder_create)$' || { echo "ERROR: $d ($arch) missing exports" >&2; exit 1; }
  done
done

# Launch smoke test: the app should still be running after a few seconds.
"$APP/Contents/MacOS/ButterStreamer" > "$WORK/launch.log" 2>&1 &
pid=$!
sleep 8
if kill -0 "$pid" 2>/dev/null; then
  echo "Launch smoke test: app still running after 8 s"
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
else
  code=0; wait "$pid" || code=$?
  echo "Launch smoke test: app exited early with $code" >&2
  cat "$WORK/launch.log" >&2
  exit 1
fi

rm -f "$OUT/ButterStreamer-macOS.zip" "$OUT/ButterStreamer-macOS.dmg"
ditto -c -k --keepParent "$APP" "$OUT/ButterStreamer-macOS.zip"

mkdir -p "$WORK/dmg"
ditto "$APP" "$WORK/dmg/ButterStreamer.app"
ln -s /Applications "$WORK/dmg/Applications"
cp "$ROOT/docs/Read Me - Install.txt" "$WORK/dmg/Read Me - Install.txt"
hdiutil create -volname "Butter Streamer" -srcfolder "$WORK/dmg" -ov -format UDZO "$OUT/ButterStreamer-macOS.dmg"

# Check the mounted disk image contains the installer files.
mkdir -p "$WORK/mount"
hdiutil attach "$OUT/ButterStreamer-macOS.dmg" -mountpoint "$WORK/mount" -nobrowse -readonly -quiet
DMG_OK=1
[ -d "$WORK/mount/ButterStreamer.app" ] || DMG_OK=0
[ "$(readlink "$WORK/mount/Applications")" = "/Applications" ] || DMG_OK=0
[ -f "$WORK/mount/Read Me - Install.txt" ] || DMG_OK=0
ls -l "$WORK/mount"
hdiutil detach "$WORK/mount" -quiet
[ "$DMG_OK" = 1 ] || { echo "ERROR: DMG is missing installer files." >&2; exit 1; }

# Re-check what actually ships in the zip.
mkdir -p "$WORK/check"
ditto -x -k "$OUT/ButterStreamer-macOS.zip" "$WORK/check"
codesign --verify --deep --strict "$WORK/check/ButterStreamer.app"
ls -l "$OUT"
