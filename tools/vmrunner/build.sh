#!/bin/bash
# Build vmrunner and ad-hoc sign it with the virtualization entitlement.
set -euo pipefail
cd "$(dirname "$0")"
nice -n 10 swift build -c release
BIN="$(swift build -c release --show-bin-path)/vmrunner"
codesign --force --sign - --entitlements vmrunner.entitlements "$BIN"
echo "Built: $BIN"
codesign -d --entitlements - "$BIN" 2>&1 | grep -A1 virtualization || true
