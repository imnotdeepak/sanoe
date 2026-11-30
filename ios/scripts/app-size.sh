#!/usr/bin/env bash
# Measure Sanoe's app size for the P0.15 baseline (§15: under 25 MB, measured on the thinned build).
#
# Usage: ios/scripts/app-size.sh
#   Without signing: an unsigned Release build for iPhone. Reports the .app size on disk and as a zip,
#                    an upper bound that is NOT the App Store download size.
#   With signing:    SANOE_DEVELOPMENT_TEAM=<team id> ios/scripts/app-size.sh
#                    Also archives, then exports with App Thinning for all iPhone variants. Xcode's
#                    "App Thinning Size Report.txt" gives each variant's compressed (download) and
#                    uncompressed (installed) size, which is the number to compare with the budget.
# Results go to ios/build/app-size/<UTC timestamp>/; summary.txt has the numbers.
set -euo pipefail

cd "$(dirname "$0")/.."

output="build/app-size/$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$output"
summary="$output/summary.txt"
common=(-project Sanoe.xcodeproj -scheme Sanoe -configuration Release -destination "generic/platform=iOS")

{
  echo "Sanoe app size, $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "Commit: $(git rev-parse --short HEAD)$(git diff --quiet HEAD -- . || echo ' (with uncommitted changes)')"
  echo "Xcode: $(xcodebuild -version | tr '\n' ' ')"
} >"$summary"

echo "Building unsigned Release for iPhone"
xcodebuild build "${common[@]}" -derivedDataPath "$output/DerivedData" CODE_SIGNING_ALLOWED=NO \
  >"$output/build.log" 2>&1 || { tail -40 "$output/build.log"; exit 1; }
app="$output/DerivedData/Build/Products/Release-iphoneos/Sanoe.app"
ditto -c -k --keepParent "$app" "$output/Sanoe.app.zip"
{
  echo
  echo "Unsigned Release build (all architectures and asset variants, not thinned):"
  echo "  Sanoe.app on disk: $(du -sk "$app" | cut -f1) KB"
  echo "  Sanoe.app zipped:  $(($(stat -f %z "$output/Sanoe.app.zip") / 1024)) KB"
  echo "  Largest items:"
  (cd "$app" && du -sk -- * PlugIns/* 2>/dev/null | sort -rn | head -8 | sed 's/^/    /')
} >>"$summary"

if [[ -n "${SANOE_DEVELOPMENT_TEAM:-}" ]]; then
  echo "Archiving and exporting with App Thinning (team $SANOE_DEVELOPMENT_TEAM)"
  signing=(-allowProvisioningUpdates "DEVELOPMENT_TEAM=$SANOE_DEVELOPMENT_TEAM")
  xcodebuild archive "${common[@]}" "${signing[@]}" -archivePath "$output/Sanoe.xcarchive" \
    >"$output/archive.log" 2>&1 || { tail -40 "$output/archive.log"; exit 1; }
  cat >"$output/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>debugging</string>
  <key>teamID</key>
  <string>$SANOE_DEVELOPMENT_TEAM</string>
  <key>thinning</key>
  <string>&lt;thin-for-all-variants&gt;</string>
</dict>
</plist>
EOF
  xcodebuild -exportArchive -archivePath "$output/Sanoe.xcarchive" -exportPath "$output/export" \
    -exportOptionsPlist "$output/ExportOptions.plist" -allowProvisioningUpdates \
    >"$output/export.log" 2>&1 || { tail -40 "$output/export.log"; exit 1; }
  {
    echo
    echo "App Thinning (from the exported App Thinning Size Report.txt; one line per iPhone variant):"
    grep -E "^Variant:|App \+ On Demand Resources size:" "$output/export/App Thinning Size Report.txt" \
      | paste - - | sed 's/^/  /'
  } >>"$summary"
else
  {
    echo
    echo "App Thinning: not measured. Set SANOE_DEVELOPMENT_TEAM to archive and export a thinned build."
  } >>"$summary"
fi

cat "$summary"
echo "Results: ios/$output"
