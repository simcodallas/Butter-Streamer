#!/usr/bin/env bash
# Launch ButterStreamer.app headless for 10 seconds and assert it stays alive
# and produces no macOS crash report (.ips / .crash).
# Usage: scripts/smoke-test-macos.sh path/to/ButterStreamer.app [seconds]
set -euo pipefail
APP="$1"
SECONDS_TO_RUN="${2:-10}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Verify no Swift runtime or concurrency dylibs are embedded in the bundle.
EMBEDDED_SWIFT="$(find "$APP" -name 'libswift*.dylib' -print)"
if [ -n "$EMBEDDED_SWIFT" ]; then
  echo "ERROR: Swift runtime dylibs should not be embedded in the app bundle:" >&2
  echo "$EMBEDDED_SWIFT" >&2
  exit 1
fi

sw_vers
/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Print :DTXcode' "$APP/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c 'Print :DTSDKName' "$APP/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$APP/Contents/Info.plist" 2>/dev/null || true

# Snapshot existing crash reports so we only flag new ones from this launch.
CRASH_DIRS=("$HOME/Library/Logs/DiagnosticReports" "/Library/Logs/DiagnosticReports")
touch "$WORK/marker"

"$APP/Contents/MacOS/ButterStreamer" > "$WORK/launch.log" 2>&1 &
pid=$!
sleep "$SECONDS_TO_RUN"

alive=0
if kill -0 "$pid" 2>/dev/null; then
  alive=1
  echo "Smoke test: app still running after ${SECONDS_TO_RUN}s on $(sw_vers -productVersion)"
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
else
  code=0
  wait "$pid" || code=$?
  echo "ERROR: app exited early with status $code" >&2
  cat "$WORK/launch.log" >&2 || true
fi

# Give ReportCrash a moment to flush if anything crashed.
sleep 2

found_crash=0
for dir in "${CRASH_DIRS[@]}"; do
  if [ -d "$dir" ]; then
    while IFS= read -r -d '' report; do
      echo "ERROR: crash report written: $report" >&2
      head -n 80 "$report" >&2 || true
      found_crash=1
    done < <(find "$dir" -maxdepth 2 -type f -name 'ButterStreamer*' -newer "$WORK/marker" -print0 2>/dev/null || true)
  fi
done

if [ "$alive" != 1 ] || [ "$found_crash" != 0 ]; then
  exit 1
fi
echo "Smoke test passed: no crash reports written."
