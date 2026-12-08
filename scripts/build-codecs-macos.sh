#!/usr/bin/env bash
# Build LAME and Opus from source as universal (arm64 + x86_64) dylibs for macOS 13+,
# with no Homebrew dependencies and install names of @rpath/<lib>.
# Usage: scripts/build-codecs-macos.sh out-dir
set -euo pipefail
OUT="$1"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
export MACOSX_DEPLOYMENT_TARGET=13.0
LAME_VER=3.100
LAME_SHA=ddfe36cab873794038ae2c1210557ad34857a4b6bdc515785d1da9e175b1da1e
OPUS_VER=1.5.2
OPUS_SHA=65c1d2f78b9f2fb20082c38cbe47c951ad5839345876e46941612ee87f9a7ce1
WORK="$(mktemp -d)"
JOBS="$(sysctl -n hw.ncpu)"

fetch() {
  curl -fsSL --retry 5 --retry-delay 3 -o "$2" "$1"
  echo "$3  $2" | shasum -a 256 -c -
}
fetch "https://downloads.sourceforge.net/project/lame/lame/$LAME_VER/lame-$LAME_VER.tar.gz" "$WORK/lame.tar.gz" "$LAME_SHA"
fetch "https://downloads.xiph.org/releases/opus/opus-$OPUS_VER.tar.gz" "$WORK/opus.tar.gz" "$OPUS_SHA"

for arch in arm64 x86_64; do
  if [ "$arch" = arm64 ]; then host=aarch64-apple-darwin; else host=x86_64-apple-darwin; fi
  prefix="$WORK/prefix-$arch"
  flags="-arch $arch -mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET -O2"

  src="$WORK/lame-$arch"; mkdir -p "$src"
  tar -xzf "$WORK/lame.tar.gz" -C "$src" --strip-components=1
  # lame_init_old is listed for export but not defined; Apple's linker rejects that (same fix as Homebrew).
  sed -i '' '/^lame_init_old$/d' "$src/include/libmp3lame.sym"
  (cd "$src" && ./configure --host="$host" --prefix="$prefix" --disable-dependency-tracking \
      --disable-frontend --disable-static --enable-shared --disable-gtktest \
      CFLAGS="$flags" LDFLAGS="-arch $arch -mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET" > "$WORK/lame-$arch.configure.log" \
    && make -j"$JOBS" > "$WORK/lame-$arch.make.log" && make install > /dev/null) \
    || { tail -50 "$WORK"/lame-"$arch".*.log; exit 1; }

  src="$WORK/opus-$arch"; mkdir -p "$src"
  tar -xzf "$WORK/opus.tar.gz" -C "$src" --strip-components=1
  (cd "$src" && ./configure --host="$host" --prefix="$prefix" --disable-dependency-tracking \
      --disable-doc --disable-extra-programs --disable-static --enable-shared \
      CFLAGS="$flags" LDFLAGS="-arch $arch -mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET" > "$WORK/opus-$arch.configure.log" \
    && make -j"$JOBS" > "$WORK/opus-$arch.make.log" && make install > /dev/null) \
    || { tail -50 "$WORK"/opus-"$arch".*.log; exit 1; }
done

for lib in libmp3lame.0.dylib libopus.0.dylib; do
  lipo -create "$WORK/prefix-arm64/lib/$lib" "$WORK/prefix-x86_64/lib/$lib" -output "$OUT/$lib"
  install_name_tool -id "@rpath/$lib" "$OUT/$lib"
  echo "== $lib: $(lipo -archs "$OUT/$lib")"
  otool -L "$OUT/$lib"
  otool -l "$OUT/$lib" | grep -A3 LC_BUILD_VERSION | grep -E 'minos|platform' | sort -u
done
cp "$WORK/lame-arm64/COPYING" "$OUT/LAME-COPYING.txt"
cp "$WORK/opus-arm64/COPYING" "$OUT/OPUS-COPYING.txt"
