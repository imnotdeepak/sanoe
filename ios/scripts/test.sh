#!/usr/bin/env bash
# Build the app and run its unit and UI tests on an iPhone simulator.
#
# Usage: ios/scripts/test.sh [extra xcodebuild arguments]
# Uses the first available iPhone on the newest installed iOS simulator runtime, skipping
# the foldable iPhone Duo, whose large screen can replace the tab bar with a sidebar.
# Set SANOE_SIMULATOR_ID to a simulator UDID to choose one yourself.
set -euo pipefail

cd "$(dirname "$0")/.."

if [[ -z "${SANOE_SIMULATOR_ID:-}" ]]; then
  pick="$(xcrun simctl list devices available --json | jq -r '
    .devices | to_entries
    | map(select(.key | test("SimRuntime\\.iOS-[0-9]+-[0-9]+$")))
    | map({
        version: (.key | capture("iOS-(?<major>[0-9]+)-(?<minor>[0-9]+)$") | [(.major | tonumber), (.minor | tonumber)]),
        iphones: (.value | map(select((.name | startswith("iPhone")) and (.name | contains("Duo") | not))))
      })
    | map(select(.iphones | length > 0))
    | sort_by(.version) | last // empty
    | .iphones[0] | "\(.udid) \(.name)"')"
  if [[ -z "$pick" ]]; then
    echo "error: no available iPhone simulator. Install an iOS simulator runtime in Xcode > Settings > Components." >&2
    exit 1
  fi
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
