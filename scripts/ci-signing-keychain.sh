#!/usr/bin/env bash
# Create or remove a temporary keychain for CI code signing.
set -euo pipefail
KEYCHAIN="$RUNNER_TEMP/butter-signing.keychain-db"

case "${1:-}" in
  setup)
    if [ -z "${BUTTER_SIGNING_P12:-}" ] && [ -z "${BUTTER_SIGNING_PASSWORD:-}" ]; then
      echo "No signing certificate available; packaging will use ad-hoc signing."
      exit 0
    fi
    if [ -z "${BUTTER_SIGNING_P12:-}" ] || [ -z "${BUTTER_SIGNING_PASSWORD:-}" ]; then
      echo "ERROR: both signing secrets are required when either is set." >&2
      exit 1
    fi
    umask 077
    P12="$RUNNER_TEMP/butter-signing.p12"
    trap 'rm -f "$P12"' EXIT
    printf '%s' "$BUTTER_SIGNING_P12" | base64 --decode > "$P12"
    KP="$(openssl rand -hex 24)"
    echo "::add-mask::$KP"
    security create-keychain -p "$KP" "$KEYCHAIN"
    security set-keychain-settings -lut 3600 "$KEYCHAIN"
    security unlock-keychain -p "$KP" "$KEYCHAIN"
    security import "$P12" -k "$KEYCHAIN" -P "$BUTTER_SIGNING_PASSWORD" -T /usr/bin/codesign
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KP" "$KEYCHAIN" >/dev/null
    # Add the temporary keychain while preserving the existing search list.
    existing=()
    while IFS= read -r line; do
      line="$(printf '%s' "$line" | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//')"
      [ -n "$line" ] && existing+=("$line")
    done < <(security list-keychains -d user)
    security list-keychains -d user -s "$KEYCHAIN" "${existing[@]}"
    IDENTITY="$(security find-certificate -c "Butter Streamer Self-Signed" -Z "$KEYCHAIN" | awk '/SHA-1 hash:/ {print $3; exit}')"
    if [ -z "$IDENTITY" ]; then
      echo "ERROR: signing certificate not found after import." >&2
      exit 1
    fi
    echo "BUTTER_SIGNING_IDENTITY=$IDENTITY" >> "$GITHUB_ENV"
    echo "BUTTER_SIGNING_KEYCHAIN=$KEYCHAIN" >> "$GITHUB_ENV"
    echo "Imported signing certificate with SHA-1 $IDENTITY"
    ;;
  cleanup)
    if [ -f "$KEYCHAIN" ]; then
      security delete-keychain "$KEYCHAIN" || true
    fi
    rm -f "$RUNNER_TEMP/butter-signing.p12"
    ;;
  *)
    echo "Usage: $0 setup|cleanup" >&2
    exit 2
    ;;
esac
