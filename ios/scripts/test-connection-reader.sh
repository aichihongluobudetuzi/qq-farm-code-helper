#!/bin/bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
IOS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
TEST_DIR="$(mktemp -d)"
trap 'rm -rf "${TEST_DIR:?}"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library \
  "$IOS_DIR/FarmHelperTunnel/ConnectionReader.swift" \
  "$IOS_DIR/Shared/Capture/TlsHelloParser.swift" \
  "$IOS_DIR/FarmHelperTunnel/NetworkHelpers.swift" \
  "$IOS_DIR/Shared/Util/TunnelError.swift" \
  "$IOS_DIR/tests/ConnectionReader/main.swift" \
  -o "$TEST_DIR/connection-reader-test"
"$TEST_DIR/connection-reader-test"
