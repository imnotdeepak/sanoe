#!/usr/bin/env bash
# Run the P0.15 app performance baseline (§15): launch, launch until responsive, idle memory on Today
# and tab-switch frame hitches, each repeated 10 times on a Release build, reported as p50/p95.
#
# Usage: ios/scripts/performance.sh
#   Simulator (default): the iPhone chosen by scripts/pick-simulator.sh, or SANOE_SIMULATOR_ID=<udid>.
#                        Checks that the measurements work; the numbers are not budget evidence.
#   Physical iPhone:     SANOE_DEVICE_ID=<udid> SANOE_DEVELOPMENT_TEAM=<team id> ios/scripts/performance.sh
#
# Persistence latency at 1 day to 5 years and 100k entries comes from ios/scripts/benchmark.sh (P0.3),
# and app size from ios/scripts/app-size.sh.
# Results go to ios/build/performance/<UTC timestamp>/: the .xcresult, the raw metrics JSON,
# summary.json and summary.txt.
set -euo pipefail

cd "$(dirname "$0")/.."

if [[ -n "${SANOE_DEVICE_ID:-}" ]]; then
  destination="id=$SANOE_DEVICE_ID"
  signing=(-allowProvisioningUpdates "DEVELOPMENT_TEAM=${SANOE_DEVELOPMENT_TEAM:?set SANOE_DEVELOPMENT_TEAM for device runs}")
  echo "Using device: $SANOE_DEVICE_ID"
else
  if [[ -z "${SANOE_SIMULATOR_ID:-}" ]]; then
    pick="$(scripts/pick-simulator.sh)"
    SANOE_SIMULATOR_ID="${pick%% *}"
    echo "Using simulator: ${pick#* } ($SANOE_SIMULATOR_ID)"
  fi
  destination="id=$SANOE_SIMULATOR_ID"
  signing=()
fi

derived_data="${SANOE_DERIVED_DATA:-build/DerivedData-performance}"
output="build/performance/$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$output"
common=(-project Sanoe.xcodeproj -scheme Sanoe -testPlan SanoePerformance -configuration Release
  -destination "$destination" -derivedDataPath "$derived_data")

echo "Building Release for testing"
xcodebuild build-for-testing "${common[@]}" ${signing[@]+"${signing[@]}"} >"$output/build.log" 2>&1 \
  || { tail -40 "$output/build.log"; exit 1; }

echo "Running LaunchPerformanceUITests (about 8 minutes)"
status=0
xcodebuild test-without-building "${common[@]}" ${signing[@]+"${signing[@]}"} \
  -only-testing:SanoeUITests/LaunchPerformanceUITests -resultBundlePath "$output/performance.xcresult" \
  >"$output/test.log" 2>&1 || { echo "  Some tests FAILED (see ios/$output/test.log)"; status=1; }

xcrun xcresulttool get test-results metrics --path "$output/performance.xcresult" >"$output/metrics.json"
xcrun xcresulttool get test-results summary --path "$output/performance.xcresult" >"$output/test-summary.json"

# Percentiles use the nearest-rank method, as in the P0.3 benchmark reports.
commit="$(git rev-parse --short HEAD)$(git diff --quiet HEAD -- . || echo " (with uncommitted changes)")"
jq --arg commit "$commit" --slurpfile summary "$output/test-summary.json" '
  def rank($sorted; $fraction):
    $sorted[([0, ([($sorted | length) - 1, (($fraction * ($sorted | length)) | ceil) - 1] | min)] | max)];
  {
    device: $summary[0].devicesAndConfigurations[0].device,
    commit: $commit,
    metrics: [.[] | .testIdentifier as $test | .testRuns[] | .metrics[]
      | (.measurements | sort) as $sorted
      | {test: $test, metric: .displayName, unit: .unitOfMeasurement, samples: ($sorted | length),
         min: $sorted[0], p50: rank($sorted; 0.5), p95: rank($sorted; 0.95), max: $sorted[-1],
         mean: (($sorted | add) / ($sorted | length)), raw: .measurements}],
    testsWithoutMetrics: (["testLaunch()", "testLaunchUntilResponsive()", "testIdleMemoryOnToday()",
      "testTabSwitchHitches()"] - [.[] | .testIdentifier | sub("^LaunchPerformanceUITests/"; "")])
  }' "$output/metrics.json" >"$output/summary.json" || { echo "Could not summarize metrics"; exit 1; }

jq -r '
  def r: (. * 1000 | round) / 1000;
  "Device: \(.device.modelName) (\(.device.platform) \(.device.osVersion), \(.device.osBuildNumber))",
  "Commit: \(.commit)",
  "",
  (.metrics[] | "\(.test) | \(.metric): n=\(.samples) p50=\(.p50 | r) p95=\(.p95 | r) min=\(.min | r) max=\(.max | r) \(.unit)"),
  (if (.testsWithoutMetrics | length) > 0
   then "", "No metrics recorded for: \(.testsWithoutMetrics | join(", ")). Hitch data needs a physical device."
   else empty end)' "$output/summary.json" | tee "$output/summary.txt"

echo "Results: ios/$output"
exit "$status"
