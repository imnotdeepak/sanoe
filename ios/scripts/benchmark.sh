#!/usr/bin/env bash
# Run the P0.3 persistence benchmarks (SwiftData vs Core Data, 100k entries) in an optimized build.
#
# Usage: ios/scripts/benchmark.sh
#   Simulator (default): the iPhone chosen by scripts/pick-simulator.sh, or SANOE_SIMULATOR_ID=<udid>.
#   Physical iPhone:     SANOE_DEVICE_ID=<udid> SANOE_DEVELOPMENT_TEAM=<team id> ios/scripts/benchmark.sh
#   Subset:              SANOE_BENCHMARKS="CoreDataBenchmark/workload()" ios/scripts/benchmark.sh
#
# Builds once (Release, plus ENABLE_TESTABILITY so the tests can import the app), then runs each
# benchmark test as its own xcodebuild invocation, so every test gets a fresh test-host process and
# its memory peak belongs to one framework. Results go to ios/build/benchmarks/<UTC timestamp>/:
# one JSON report per test (exported from the .xcresult attachments), the .xcresult bundles and logs.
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

read -r -a tests <<<"${SANOE_BENCHMARKS:-CoreDataBenchmark/workload() SwiftDataBenchmark/workload() CoreDataBenchmark/migration() SwiftDataBenchmark/migration()}"
derived_data="${SANOE_DERIVED_DATA:-build/DerivedData-benchmarks}"
output="build/benchmarks/$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$output"
common=(-project Sanoe.xcodeproj -scheme Sanoe -testPlan SanoeBenchmarks -configuration Release
  -destination "$destination" -derivedDataPath "$derived_data" ENABLE_TESTABILITY=YES)

xcodebuild build-for-testing "${common[@]}" ${signing[@]+"${signing[@]}"} >"$output/build.log" 2>&1 \
  || { tail -40 "$output/build.log"; exit 1; }

status=0
for test in "${tests[@]}"; do
  name="$(echo "$test" | tr -cd '[:alnum:]-')"
  echo "Running $test"
  # TEST_RUNNER_ variables reach the test host; the output directory only works on the simulator,
  # where the test process can write to this Mac's file system. Device runs rely on the attachments.
  if TEST_RUNNER_SANOE_BENCHMARK_OUTPUT_DIR="$PWD/$output/json" xcodebuild test-without-building "${common[@]}" \
    ${signing[@]+"${signing[@]}"} -only-testing:"SanoeTests/$test" -resultBundlePath "$output/$name.xcresult" \
    >"$output/$name.log" 2>&1; then
    echo "  passed"
  else
    echo "  FAILED (see $output/$name.log)"
    status=1
  fi
  xcrun xcresulttool export attachments --path "$output/$name.xcresult" --output-path "$output/attachments/$name" \
    >/dev/null 2>&1 || true
  grep -h "\[benchmark\]" "$output/$name.log" | sort -u >"$output/$name.summary.txt" || true
done

echo "Results: ios/$output"
exit "$status"
