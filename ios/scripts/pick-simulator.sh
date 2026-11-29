#!/usr/bin/env bash
# Print "<udid> <name>" for the first available iPhone on the newest installed iOS simulator runtime,
# skipping the foldable iPhone Duo, whose large screen can replace the tab bar with a sidebar.
set -euo pipefail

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
echo "$pick"
