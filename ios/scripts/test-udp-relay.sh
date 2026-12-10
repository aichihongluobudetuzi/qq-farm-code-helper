#!/usr/bin/env bash
# macOS integration test of the production UDP relay, using loopback sockets only.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
xcrun swiftc -swift-version 5 \
  "$ROOT/FarmHelperTunnel/UdpRelay.swift" \
  "$ROOT/tests/UdpRelay/main.swift" \
  -o "$STAGE/test-udp-relay"
"$STAGE/test-udp-relay"
bash "$ROOT/scripts/test-connection-reader.sh"
