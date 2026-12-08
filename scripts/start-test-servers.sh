#!/usr/bin/env bash
# Start a local Icecast and Liquidsoap harbor for integration tests.
# Safe to run twice. Does not touch radio.myrocketradio.com.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p /tmp/butter-icecast
cp "$ROOT/docker/icecast/icecast.xml" /tmp/butter-icecast/icecast.xml
# The dev config binds 0.0.0.0. For tests, localhost is enough; keep the file as shipped.
if ! ss -ltn 2>/dev/null | grep -q '127.0.0.1:8000' && ! netstat -ltn 2>/dev/null | grep -q ':8000'; then
  icecast2 -c /tmp/butter-icecast/icecast.xml -b
  echo "Icecast on :8000 (source/admin password butter)"
else
  echo "Icecast already listening on :8000"
fi
if ! ss -ltn 2>/dev/null | grep -q ':18005' && ! netstat -ltn 2>/dev/null | grep -q ':18005'; then
  liquidsoap "$ROOT/docker/liquidsoap/harbor.liq" > /tmp/butter-harbor.log 2>&1 &
  echo $! > /tmp/butter-harbor.pid
  echo "Liquidsoap harbor starting on :18005 (studio / secret). Log: /tmp/butter-harbor.log"
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    if netstat -ltn 2>/dev/null | grep -q ':18005' || ss -ltn 2>/dev/null | grep -q ':18005'; then
      break
    fi
    sleep 1
  done
else
  echo "Harbor already listening on :18005"
fi
