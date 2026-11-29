#!/usr/bin/env bash
# Build the app and run its unit and UI tests on an iPhone simulator.
#
# Usage: ios/scripts/test.sh [extra xcodebuild arguments]
# Runs the default test plan (Sanoe.xctestplan); the 100k benchmarks are skipped here and run
# with scripts/benchmark.sh. Uses the iPhone simulator chosen by scripts/pick-simulator.sh;
# set SANOE_SIMULATOR_ID to a simulator UDID to choose one yourself.
set -euo pipefail

cd "$(dirname "$0")/.."

if [[ -z "${SANOE_SIMULATOR_ID:-}" ]]; then
  pick="$(scripts/pick-simulator.sh)"
  SANOE_SIMULATOR_ID="${pick%% *}"
  echo "Using simulator: ${pick#* } ($SANOE_SIMULATOR_ID)"
fi

derived_data="${SANOE_DERIVED_DATA:-build/DerivedData}"
result_bundle="build/TestResults.xcresult"
rm -rf "$result_bundle"

xcodebuild test \
  -project Sanoe.xcodeproj \
  -scheme Sanoe \
  -destination "id=$SANOE_SIMULATOR_ID" \
  -derivedDataPath "$derived_data" \
  -resultBundlePath "$result_bundle" \
  "$@"
