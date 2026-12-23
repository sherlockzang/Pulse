#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# Signing fails when a synced folder such as iCloud Drive adds attributes to build products.
# Set PULSE_SCRATCH_PATH to build somewhere else.
swift test --disable-sandbox ${PULSE_SCRATCH_PATH:+--scratch-path "$PULSE_SCRATCH_PATH"} \
  -Xswiftc -load-plugin-library \
  -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib \
  -Xlinker -rpath -Xlinker /Library/Developer/CommandLineTools/Library/Developer/Frameworks \
  -Xlinker -rpath -Xlinker /Library/Developer/CommandLineTools/Library/Developer/usr/lib
